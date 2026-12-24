import Foundation
import MCP
import Network
import Observation

/// Runs the MCP server AI agents on this Mac connect to, as set in Settings.
@MainActor
@Observable
final class MCPServerManager {
    static let shared = MCPServerManager()

    private static let port: UInt16 = 48130
    private static let enabledKey = "MCPServerEnabled"
    private static let readOnlyKey = "MCPServerReadOnly"

    var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            update()
        }
    }

    var isReadOnly: Bool {
        didSet { UserDefaults.standard.set(isReadOnly, forKey: Self.readOnlyKey) }
    }

    let folders = MCPFolders()
    @ObservationIgnored private let typing = TypingMonitor()
    private(set) var isRunning = false
    private(set) var lastError: String?
    private var token = ""

    @ObservationIgnored private var service: MCPService?
    @ObservationIgnored private var listener: MCPListener?
    /// Tells one run of the server from the next, so a late failure of an old one is ignored.
    @ObservationIgnored private var run: UUID?
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var activity: NSObjectProtocol?

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        isReadOnly = UserDefaults.standard.bool(forKey: Self.readOnlyKey)
    }

    var endpoint: String { "http://127.0.0.1:\(Self.port)\(MCPService.path)" }

    /// The entry clients such as Claude Code and Cursor take in their list of servers.
    var clientConfiguration: String {
        let server: [String: Any] = ["type": "http", "url": endpoint, "headers": ["Authorization": "Bearer \(token)"]]
        let data = try? JSONSerialization.data(
            withJSONObject: ["mcpServers": ["dazzle": server]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        return String(decoding: data ?? Data(), as: UTF8.self)
    }

    // MARK: - Running

    func startIfEnabled() {
        if isEnabled { update() }
    }

    /// Starts or stops the server to match the setting, one change after another, so turning it off and on again finds the port free.
    private func update() {
        enqueue { [self] in
            if isEnabled { await start() } else { await stop() }
        }
    }

    private func enqueue(_ change: @escaping @MainActor () async -> Void) {
        let previous = transition
        transition = Task {
            await previous?.value
            await change()
        }
    }

    private func start() async {
        guard run == nil else { return }
        lastError = nil
        let run = UUID()
        self.run = run
        folders.startAccess()
        do {
            if token.isEmpty { token = try MCPTokenKeychain.load() ?? "" }
            if token.isEmpty { token = try Self.makeToken() }
            let service = try await MCPService(
                port: Self.port, workspace: MacWorkspace(folders: folders, typing: typing),
                token: { [weak self] in await self?.token ?? "" }, isReadOnly: { [weak self] in await self?.isReadOnly ?? true }
            )
            self.service = service
            let listener = try MCPListener(port: Self.port, onFailure: { [weak self] error in
                Task { @MainActor in self?.enqueue { await self?.fail(error, in: run) } }
            }, handler: { request in
                // Kept from napping while it works, as it's usually behind the agent's own app.
                let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "MCP")
                defer { ProcessInfo.processInfo.endActivity(activity) }
                return await service.respond(to: request)
            })
            try await listener.start()
            self.listener = listener
            isRunning = true
            // Without a window, the app would otherwise be quit for being idle.
            activity = ProcessInfo.processInfo.beginActivity(options: .automaticTerminationDisabled, reason: "MCP")
        } catch {
            await fail(error, in: run)
        }
    }

    private func fail(_ error: any Error, in run: UUID) async {
        guard self.run == run else { return }
        await tearDown()
        show(error)
    }

    private func stop() async {
        lastError = nil
        await tearDown()
    }

    private func tearDown() async {
        isRunning = false
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        folders.stopAccess()
        let (listener, service) = (listener, service)
        (self.listener, self.service, run) = (nil, nil, nil)
        await listener?.stop()
        await service?.stop()
    }

    private func show(_ error: any Error) {
        if let error = error as? NWError, case .posix(.EADDRINUSE) = error {
            lastError = String(format: String(localized: "Settings.MCP.PortInUse"), String(Self.port))
        } else {
            lastError = error.localizedDescription
        }
    }

    // MARK: - Token

    func regenerateToken() {
        do {
            token = try Self.makeToken()
            lastError = nil
        } catch {
            show(error)
        }
    }

    private static func makeToken() throws -> String {
        let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
        try MCPTokenKeychain.save(token)
        return token
    }

    // MARK: - Folders

    func addFolder(_ url: URL) {
        do {
            try folders.add(url)
            lastError = nil
        } catch {
            show(error)
        }
    }
}
