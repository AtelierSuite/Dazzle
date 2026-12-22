import Foundation

/// Something a macro asks before it can go on.
public enum MacroPrompt: Sendable, Equatable {
    public enum Button: Int, Sendable {
        case ok = 1, cancel, abort, retry, ignore, yes, no

        static func choices(for style: Int) -> [Button] {
            switch style & 0xF {
            case 1: [.ok, .cancel]
            case 2: [.abort, .retry, .ignore]
            case 3: [.yes, .no, .cancel]
            case 4: [.yes, .no]
            case 5: [.retry, .cancel]
            default: [.ok]
            }
        }

        public var title: String {
            switch self {
            case .ok: String(localized: "Macro.Button.OK", bundle: .engine)
            case .cancel: String(localized: "Macro.Button.Cancel", bundle: .engine)
            case .abort: String(localized: "Macro.Button.Abort", bundle: .engine)
            case .retry: String(localized: "Macro.Button.Retry", bundle: .engine)
            case .ignore: String(localized: "Macro.Button.Ignore", bundle: .engine)
            case .yes: String(localized: "Macro.Button.Yes", bundle: .engine)
            case .no: String(localized: "Macro.Button.No", bundle: .engine)
            }
        }
    }

    case message(text: String, title: String?, buttons: [Button])
    case input(text: String, title: String?, defaultText: String)
    case openLink(URL)
    case keys(String)

    public var title: String {
        switch self {
        case .message(_, let title, _), .input(_, let title, _): title ?? ""
        case .openLink: String(localized: "Macro.OpenLink", bundle: .engine)
        case .keys: String(localized: "Macro.SendKeys", bundle: .engine)
        }
    }

    public var text: String {
        switch self {
        case .message(let text, _, _), .input(let text, _, _), .keys(let text): text
        case .openLink(let url): url.absoluteString
        }
    }

    public var buttons: [Button] {
        switch self {
        case .message(_, _, let buttons): buttons
        case .input, .openLink: [.ok, .cancel]
        case .keys: [.ok]
        }
    }

    public var defaultText: String? {
        if case .input(_, _, let text) = self { text } else { nil }
    }

    public var link: URL? {
        if case .openLink(let url) = self { url } else { nil }
    }
}

public struct MacroAnswer: Sendable {
    public var button: Int?
    public var text: String?
    var date = Date()

    public init(button: Int? = nil, text: String? = nil) {
        self.button = button
        self.text = text
    }
}

public struct MacroExecutionResult: Sendable {
    public var presentation: Presentation
    public var didModifyPresentation = false
    public var navigation: Hyperlink?
    public var visibilityChanges: [Int: [Int: Bool]] = [:]
    public var output: [String] = []
    /// What the macro is waiting on. Nothing it did counts until it is answered.
    public var prompt: MacroPrompt?
    public var failure: String?

    public static var failureTitle: String { String(localized: "Macro.Failed", bundle: .engine) }
}

/// One run of a macro against a copy of the presentation. A prompt stops the run;
/// answering it replays the macro from the start, with the same clock and random numbers.
public struct MacroRun: Sendable {
    public var statementLimit = 250_000
    public var timeLimit: TimeInterval = 3

    private let reference: String
    private let presentation: Presentation
    private let project: VBAProject?
    private let slideIndex: Int
    private let clickedShapeID: Int?
    private let visibility: [Int: Bool]
    private let name: String
    private let startedAt = Date()
    private let seed = UInt64.random(in: 0...UInt64.max)
    private var answers: [MacroAnswer] = []

    private static let maximumPrompts = 50

    /// `visibility` is what the slideshow shows or hides for now, which the macro sees but doesn't keep.
    public init(
        _ reference: String, in presentation: Presentation, project: VBAProject? = nil, slideIndex: Int = 0,
        clickedShapeID: Int? = nil, visibility: [Int: Bool] = [:], name: String = "Presentation"
    ) {
        self.reference = reference
        self.presentation = presentation
        self.project = project
        self.slideIndex = slideIndex
        self.clickedShapeID = clickedShapeID
        self.visibility = visibility
        self.name = name
    }

    public mutating func answer(_ answer: MacroAnswer) { answers.append(answer) }

    public func execute() -> MacroExecutionResult {
        #if canImport(Darwin)
        nonisolated(unsafe) var result = MacroExecutionResult(presentation: presentation)
        let finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = run(stackLimit: 24 << 20)
            finished.signal()
        }
        thread.stackSize = 32 << 20
        thread.name = "Macro"
        thread.qualityOfService = .userInitiated
        thread.start()
        finished.wait()
        return result
        #elseif os(WASI)
        return run(stackLimit: 512 << 10)
        #else
        // The Windows app calls the engine on a thread with a large stack.
        return run(stackLimit: 24 << 20)
        #endif
    }

    private func run(stackLimit: Int) -> MacroExecutionResult {
        var result = MacroExecutionResult(presentation: presentation)
        let host = VBAPowerPointHost(presentation: presentation, name: name, slideIndex: slideIndex, answers: answers)
        let hiddenBefore = host.setHidden(visibility.mapValues(!), on: slideIndex)
        do {
            guard let project = project ?? presentation.vbaProject else {
                result.failure = String(localized: "Macro.NoProject", bundle: .engine)
                return result
            }
            let interpreter = try VBAInterpreter(project: project, host: host)
            limit(interpreter, host: host)
            interpreter.stackLimit = stackLimit
            let (procedure, module) = try locate(in: interpreter)
            var arguments: [VBAValue] = []
            if let clickedShapeID, procedure.parameters.contains(where: { !$0.isOptional }) {
                arguments = [.object(host.clickedShape(clickedShapeID, slideIndex: slideIndex))]
            }
            _ = try interpreter.run(procedure.name, in: module, arguments: arguments)
        } catch let error as VBAError {
            result.failure = error.number == 0 ? error.description : "\(error.description) (\(error.number))"
        } catch VBAControl.cancelled {
            if let prompt = host.prompt, answers.count < Self.maximumPrompts {
                result.prompt = prompt
                return result
            }
            result.failure = String(localized: "Macro.Stopped", bundle: .engine)
        } catch {
            result.failure = error.localizedDescription
        }
        result.output = host.output
        guard result.failure == nil else { return result }
        _ = host.setHidden(hiddenBefore.filter { host.visibilityChanges[slideIndex]?[$0.key] == nil }, on: slideIndex)
        result.presentation = host.presentation
        result.didModifyPresentation = host.didModifyPresentation
        result.navigation = host.navigation
        result.visibilityChanges = host.visibilityChanges
        return result
    }

    private func limit(_ interpreter: VBAInterpreter, host: VBAPowerPointHost) {
        let began = Date()
        let timeLimit = timeLimit
        var remaining = max(1, statementLimit / 32)
        interpreter.isCancelled = {
            remaining -= 1
            return remaining <= 0 || Date().timeIntervalSince(began) > timeLimit
        }
        var generator = SeededGenerator(state: seed)
        interpreter.random = { .random(in: 0..<1, using: &generator) }
        // Time passes from when the latest answer came, not from this replay.
        var clock = (shown: startedAt, actual: began)
        host.onAnswer = { clock = ($0.date, Date()) }
        interpreter.now = { clock.shown.addingTimeInterval(Date().timeIntervalSince(clock.actual)) }
    }

    /// Finds `Proc`, `Module.Proc`, `Project.Module.Proc` or any of them after `Deck.pptm!`.
    private func locate(in interpreter: VBAInterpreter) throws -> (VBAProcedure, module: String) {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = trimmed.split(separator: "!").last.map { $0.split(separator: ".").map(String.init) } ?? []
        guard let name = path.last else { throw VBAError.notDefined(trimmed) }
        let wanted = path.dropLast().last
        for module in interpreter.modules where module.kind == .standard || module.kind == .document {
            if let wanted, module.name.caseInsensitiveCompare(wanted) != .orderedSame { continue }
            if let procedure = module.procedure(name, kinds: [.sub, .function]) { return (procedure, module.name) }
        }
        throw VBAError.notDefined(trimmed)
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
