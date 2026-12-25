import DazzleEngine
import Foundation

struct MCPPresentation: Equatable, Sendable {
    var id: String
    var name: String
    var isOpen = false
    var isFrontmost = false
    var currentSlide: Int?
    var hasUnsavedChanges = false

    var json: JSONValue {
        var members: [String: JSONValue] = ["id": .string(id), "name": .string(name), "open": .bool(isOpen)]
        if isOpen {
            members["frontmost"] = .bool(isFrontmost)
            members["unsaved_changes"] = .bool(hasUnsavedChanges)
            members["current_slide"] = currentSlide.map(JSONValue.integer)
        }
        return .object(members)
    }
}

/// The presentations and files the tools may reach. A nil id stands for the presentation in front.
/// `change` and `save` throw `DeckHistory.StepUnfinished`, having done nothing, while one of the person's undo steps is open.
protocol MCPWorkspace: Sendable {
    func folders() async -> [String]
    func presentations() async -> [MCPPresentation]
    func read(_ id: String?) async throws -> (MCPPresentation, Presentation)
    func change<T: Sendable>(
        _ id: String?, _ change: @escaping @MainActor @Sendable (inout Presentation) throws -> T
    ) async throws -> (MCPPresentation, T)
    func create(_ presentation: Presentation, named name: String, folder: String?, opens: Bool) async throws -> MCPPresentation
    func open(_ id: String) async throws -> MCPPresentation
    func save(_ id: String?) async throws -> MCPPresentation
    /// Gives an open undo step a moment to finish.
    func letStepFinish() async throws
    func contents(ofFile path: String) async throws -> Data
    func write(_ data: Data, toFile path: String, replacing: Bool) async throws
}

struct MCPToolError: Error, LocalizedError, Equatable {
    var errorDescription: String?

    init(_ description: String) { errorDescription = description }
}
