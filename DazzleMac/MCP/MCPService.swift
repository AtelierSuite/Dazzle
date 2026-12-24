import Foundation
import MCP

/// Dazzle's tools behind the MCP SDK, which speaks the protocol and checks each request.
struct MCPService {
    static let path = "/mcp"

    private let server: Server
    private let transport: StatelessHTTPServerTransport

    init(
        port: UInt16, workspace: any MCPWorkspace,
        token: @escaping @Sendable () async -> String, isReadOnly: @escaping @Sendable () async -> Bool
    ) async throws {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        server = Server(
            info: Implementation(name: "Dazzle", version: version, title: "Dazzle"),
            instructions: MCPTool.instructions, capabilities: .init(tools: .init())
        )
        transport = StatelessHTTPServerTransport(validators: [
            OriginValidator.localhost(port: Int(port)), TokenValidator(token: token),
            AcceptHeaderValidator(mode: .requiresJSON), ContentTypeValidator(), ProtocolVersionValidator(),
        ])
        await server.setHandler(for: ListTools.self) { _, _ in
            ListTools.Result(tools: MCPTool.available(isReadOnly: await isReadOnly()).map(\.definition))
        }
        await server.setHandler(for: CallTool.self) { parameters, _ in
            let arguments = JSONValue.object((parameters.arguments ?? [:]).mapValues(JSONValue.init))
            let result = await MCPTool.call(parameters.name, arguments, isReadOnly: isReadOnly(), in: workspace)
            return CallTool.Result(content: result.content.map(\.block), isError: result.isError)
        }
        try await server.start(transport: transport)
    }

    func respond(to request: MCPHTTPRequest) async -> HTTPResponse {
        guard request.path == Self.path else { return .error(statusCode: 404, .invalidRequest("Not Found")) }
        return await transport.handleRequest(HTTPRequest(
            method: request.method, headerFields: request.headers.map { ($0.name, $0.value) }, body: request.body, path: request.path
        ))
    }

    func stop() async { await server.stop() }
}

/// The SDK's own check is for OAuth, which needs a sign-in server.
private struct TokenValidator: HTTPRequestValidator {
    let token: @Sendable () async -> String

    func validate(_ request: HTTPRequest, context: HTTPValidationContext) async -> HTTPResponse? {
        let parts = (request.value(forHeader: HTTPHeaderName.authorization) ?? "").split(separator: " ", maxSplits: 1)
        let expected = Array(await token().utf8)
        let given = parts.count == 2 && parts[0].lowercased() == "bearer" ? Array(parts[1].utf8) : []
        guard !expected.isEmpty, given.count == expected.count, zip(given, expected).reduce(0, { $0 | ($1.0 ^ $1.1) }) == 0 else {
            return .error(statusCode: 401, .invalidRequest("Unauthorized"), headers: ["WWW-Authenticate": "Bearer"])
        }
        return nil
    }
}

private extension MCPTool {
    var definition: Tool {
        Tool(
            name: name, description: description, inputSchema: Value(schema), title: title,
            annotations: [.title(title), .readOnly(isReadOnly), .destructive(effect == .changes), .closedWorld]
        )
    }
}

private extension MCPContent {
    var block: ContentBlock {
        switch self {
        case .text(let text): .text(text)
        case .image(let data, let type): .image(data, mimeType: type)
        }
    }
}

private extension JSONValue {
    init(_ value: MCP.Value) {
        self = switch value {
        case .null: .null
        case .bool(let value): .bool(value)
        case .int(let value): .integer(value)
        case .double(let value): .number(value)
        case .string(let value): .string(value)
        case .array(let items): .array(items.map(JSONValue.init))
        case .object(let members): .object(members.mapValues(JSONValue.init))
        }
    }
}

private extension Value {
    init(_ value: JSONValue) {
        self = switch value {
        case .null: .null
        case .bool(let value): .bool(value)
        case .integer(let value): .int(value)
        case .number(let value): .double(value)
        case .string(let value): .string(value)
        case .array(let items): .array(items.map(Value.init))
        case .object(let members): .object(members.mapValues(Value.init))
        }
    }
}
