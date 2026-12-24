import Foundation

enum MCPContent: Sendable {
    case text(String)
    case image(Data, type: String)

    static func json(_ value: JSONValue) -> MCPContent { .text(value.text) }
}

struct MCPParameter: Sendable {
    var name: String
    var schema: JSONValue
    var isRequired: Bool

    static func string(_ name: String, _ description: String, required: Bool = false) -> MCPParameter {
        MCPParameter(name: name, schema: ["type": "string", "description": .string(description)], isRequired: required)
    }

    static func integer(_ name: String, _ description: String, minimum: Int = 1, maximum: Int = 1_000_000,
                        required: Bool = false) -> MCPParameter {
        MCPParameter(name: name, schema: [
            "type": "integer", "minimum": .integer(minimum), "maximum": .integer(maximum), "description": .string(description),
        ], isRequired: required)
    }

    static func number(_ name: String, _ description: String) -> MCPParameter {
        MCPParameter(name: name, schema: ["type": "number", "description": .string(description)], isRequired: false)
    }

    static func bool(_ name: String, _ description: String, required: Bool = false) -> MCPParameter {
        MCPParameter(name: name, schema: ["type": "boolean", "description": .string(description)], isRequired: required)
    }

    static func choice(_ name: String, _ description: String, of values: [String], required: Bool = false) -> MCPParameter {
        MCPParameter(name: name, schema: [
            "type": "string", "enum": .array(values.map(JSONValue.string)), "description": .string(description),
        ], isRequired: required)
    }

    static func array(_ name: String, _ description: String, of items: JSONValue, required: Bool = false) -> MCPParameter {
        MCPParameter(name: name, schema: ["type": "array", "items": items, "description": .string(description)], isRequired: required)
    }

    static func object(_ parameters: [MCPParameter]) -> JSONValue {
        [
            "type": "object", "additionalProperties": false,
            "properties": .object(Dictionary(uniqueKeysWithValues: parameters.map { ($0.name, $0.schema) })),
            "required": .array(parameters.filter(\.isRequired).map { .string($0.name) }),
        ]
    }
}

struct MCPTool: Sendable {
    typealias Run = @Sendable (MCPArguments, any MCPWorkspace) async throws -> [MCPContent]

    enum Effect: Sendable {
        case reads
        case adds
        case changes
    }

    var name: String
    var title: String
    var description: String
    var effect: Effect
    var parameters: [MCPParameter]
    var run: Run

    init(_ name: String, _ title: String, _ description: String, _ effect: Effect, _ parameters: [MCPParameter], run: @escaping Run) {
        self.name = name
        self.title = title
        self.description = description
        self.effect = effect
        self.parameters = parameters
        self.run = run
    }

    var isReadOnly: Bool { effect == .reads }

    var schema: JSONValue { MCPParameter.object(parameters) }
}

struct MCPArguments: Sendable {
    private var values: [String: JSONValue] = [:]

    init(_ value: JSONValue) {
        if case .object(let members) = value { values = members.filter { $0.value != .null } }
    }

    func check(against parameters: [MCPParameter]) throws {
        if let unknown = values.keys.sorted().first(where: { key in !parameters.contains { $0.name == key } }) {
            throw MCPToolError("There's no “\(unknown)” parameter. Use: \(parameters.map(\.name).joined(separator: ", ")).")
        }
        if let missing = parameters.first(where: { $0.isRequired && values[$0.name] == nil }) {
            throw MCPToolError("“\(missing.name)” is required.")
        }
        for parameter in parameters {
            if let minimum = parameter.schema["minimum"]?.integer, let maximum = parameter.schema["maximum"]?.integer,
               let value = values[parameter.name]?.number, !(Double(minimum)...Double(maximum)).contains(value) {
                throw MCPToolError("“\(parameter.name)” must be from \(minimum) to \(maximum).")
            }
            guard let choices = parameter.schema["enum"]?.array, let value = values[parameter.name], !choices.contains(value) else { continue }
            throw MCPToolError("“\(parameter.name)” must be one of: \(choices.compactMap(\.string).joined(separator: ", ")).")
        }
    }

    private func value<T>(_ name: String, _ kind: String, _ read: (JSONValue) -> T?) throws -> T? {
        guard let value = values[name] else { return nil }
        guard let result = read(value) else { throw MCPToolError("“\(name)” must be \(kind).") }
        return result
    }

    private func required<T>(_ name: String, _ value: T?) throws -> T {
        guard let value else { throw MCPToolError("“\(name)” is required.") }
        return value
    }

    func string(_ name: String) throws -> String? { try value(name, "text", \.string) }
    func integer(_ name: String) throws -> Int? { try value(name, "a whole number", \.integer) }
    func number(_ name: String) throws -> Double? { try value(name, "a number", \.number) }
    func bool(_ name: String) throws -> Bool? { try value(name, "true or false", \.bool) }
    func requiredString(_ name: String) throws -> String { try required(name, string(name)) }
    func requiredInteger(_ name: String) throws -> Int { try required(name, integer(name)) }
    func requiredBool(_ name: String) throws -> Bool { try required(name, bool(name)) }

    func array<T>(_ name: String, _ kind: String, _ read: (JSONValue) -> T?) throws -> [T]? {
        try value(name, kind) { value in
            guard let items = value.array else { return nil }
            let read = items.compactMap(read)
            return read.count == items.count ? read : nil
        }
    }

    func requiredArray<T>(_ name: String, _ kind: String, _ read: (JSONValue) -> T?) throws -> [T] {
        try required(name, array(name, kind, read))
    }

    func objects(_ name: String, _ parameters: [MCPParameter]) throws -> [MCPArguments]? {
        let items = try array(name, "a list of objects") { item -> MCPArguments? in
            guard case .object = item else { return nil }
            return MCPArguments(item)
        }
        try items?.forEach { try $0.check(against: parameters) }
        return items
    }
}
