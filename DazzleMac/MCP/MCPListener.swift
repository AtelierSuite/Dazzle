import Foundation
import MCP
import Network
import os

/// Takes HTTP requests from this Mac alone, one per connection.
final class MCPListener: Sendable {
    typealias Handler = @Sendable (MCPHTTPRequest) async -> HTTPResponse

    private struct State {
        var start: CheckedContinuation<Void, any Error>?
        var stops: [CheckedContinuation<Void, Never>] = []
        var isStopped = false
        var isClosed = false
        var connections: [ObjectIdentifier: NWConnection] = [:]
    }

    /// How long a request may take to arrive.
    private static let patience = Duration.seconds(30)

    private let listener: NWListener
    private let queue = DispatchQueue(label: "com.tsubuzaki.Dazzle.mcp", qos: .userInitiated)
    private let handler: Handler
    private let onFailure: @Sendable (any Error) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(port: UInt16, onFailure: @escaping @Sendable (any Error) -> Void = { _ in }, handler: @escaping Handler) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // The port goes here alone; giving it to the listener too fails with EINVAL.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(integerLiteral: port))
        listener = try NWListener(using: parameters)
        self.handler = handler
        self.onFailure = onFailure
    }

    /// Returns once connections are being taken, or throws, such as when another program has the port.
    func start() async throws {
        listener.stateUpdateHandler = { [weak self] in self?.follow($0) }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            accept(connection)
        }
        try await withCheckedThrowingContinuation { continuation in
            state.withLock { $0.start = continuation }
            listener.start(queue: queue)
        }
    }

    /// Returns once the port is free again.
    func stop() async {
        defer {
            for connection in state.withLock({ Array($0.connections.values) }) { connection.cancel() }
        }
        await withCheckedContinuation { continuation in
            let isClosed = state.withLock { state in
                state.isStopped = true
                if !state.isClosed { state.stops.append(continuation) }
                return state.isClosed
            }
            if isClosed { continuation.resume() } else { listener.cancel() }
        }
    }

    private func follow(_ change: NWListener.State) {
        let result: Result<Void, any Error>
        switch change {
        case .ready: result = .success(())
        case .waiting(let error), .failed(let error): result = .failure(error)
        case .cancelled:
            result = .failure(CancellationError())
            let stops = state.withLock { state in
                defer { state.stops = [] }
                state.isClosed = true
                return state.stops
            }
            for stop in stops { stop.resume() }
        default: return
        }
        var hasFailed = false
        if case .failure = result { hasFailed = true }
        let (start, wasStopped) = state.withLock { [hasFailed] state in
            defer {
                state.start = nil
                if hasFailed { state.isStopped = true }
            }
            return (state.start, state.isStopped)
        }
        if hasFailed, !wasStopped { listener.cancel() }
        if let start {
            start.resume(with: result)
        } else if case .failure(let error) = result, !wasStopped {
            onFailure(error)
        }
    }

    // MARK: - Connections

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        guard state.withLock({ state in
            if !state.isStopped { state.connections[id] = connection }
            return !state.isStopped
        }) else { return connection.cancel() }
        connection.stateUpdateHandler = { [weak self] change in
            switch change {
            case .failed: connection.cancel()
            case .cancelled:
                self?.state.withLock { _ = $0.connections.removeValue(forKey: id) }
                connection.stateUpdateHandler = nil
            default: break
            }
        }
        connection.start(queue: queue)
        Task {
            defer { connection.cancel() }
            do {
                guard let request = try await request(from: connection) else { return }
                await send(handler(request), on: connection)
            } catch let refusal as MCPHTTPReader.Refusal {
                await send(HTTPResponse(statusCode: refusal.status), on: connection)
            } catch {}
        }
    }

    /// The request, or nothing if the connection ends before it's whole.
    private func request(from connection: NWConnection) async throws -> MCPHTTPRequest? {
        let timeout = Task {
            guard (try? await Task.sleep(for: Self.patience)) != nil else { return }
            connection.cancel()
        }
        defer { timeout.cancel() }
        var reader = MCPHTTPReader()
        while let data = try await read(from: connection) {
            if let request = try reader.append(data) { return request }
        }
        return nil
    }

    private func read(from connection: NWConnection) async throws -> Data? {
        try await withCheckedThrowingContinuation { received in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, error in
                if let data, !data.isEmpty { return received.resume(returning: data) }
                if let error { received.resume(throwing: error) } else { received.resume(returning: nil) }
            }
        }
    }

    private func send(_ response: HTTPResponse, on connection: NWConnection) async {
        var headers = response.headers
        headers["Connection"] = "close"
        // A stream has no length: it ends when the connection does.
        if case .stream = response.body {} else { headers["Content-Length"] = String(response.bodyData?.count ?? 0) }
        let reason = response.statusCode == 200 ? "OK" : HTTPURLResponse.localizedString(forStatusCode: response.statusCode).capitalized
        let head = "HTTP/1.1 \(response.statusCode) \(reason)\r\n"
            + headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined() + "\r\n"
        do {
            try await write(Data(head.utf8) + (response.bodyData ?? Data()), to: connection)
            guard case .stream(let events) = response.body else { return }
            for try await event in events { try await write(event, to: connection) }
        } catch {}
    }

    private func write(_ data: Data, to connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (sent: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { sent.resume(throwing: error) } else { sent.resume() }
            })
        }
    }
}
