import Foundation

public final class VBAPowerPointHost: VBAHost {
    public var presentation: Presentation
    public let name: String
    public var currentSlideIndex: Int
    fileprivate var hiddenFills: [UUID: Fill] = [:]
    fileprivate var hiddenLines: [UUID: Fill] = [:]
    public private(set) var didModifyPresentation = false
    public private(set) var navigation: Hyperlink?
    public private(set) var visibilityChanges: [Int: [Int: Bool]] = [:]
    public private(set) var prompt: MacroPrompt?
    public private(set) var output: [String] = []
    private var answers: [MacroAnswer]

    public init(
        presentation: Presentation,
        name: String = "Presentation",
        slideIndex: Int = 0,
        answers: [MacroAnswer] = []
    ) {
        self.presentation = presentation
        self.name = name
        self.currentSlideIndex = presentation.slides.isEmpty ? 0 : min(max(slideIndex, 0), presentation.slides.count - 1)
        self.answers = answers.reversed()
    }

    var onAnswer: (MacroAnswer) -> Void = { _ in }

    private func ask(_ prompt: MacroPrompt) throws -> MacroAnswer {
        guard let answer = answers.popLast() else {
            self.prompt = prompt
            throw VBAControl.cancelled
        }
        onAnswer(answer)
        return answer
    }

    func clickedShape(_ shapeID: Int, slideIndex: Int) -> any VBAObject {
        VBAShapeObject(host: self, slideIndex: slideIndex, shapeID: shapeID)
    }

    fileprivate func shape(_ shapeID: Int, on slideIndex: Int) -> SlideShape? {
        guard presentation.slides.indices.contains(slideIndex) else { return nil }
        let shapes = presentation.slides[slideIndex].shapes
        return shapes.first { $0.shapeID == shapeID } ?? shapes.lazy.flatMap(\.flattened).first { $0.shapeID == shapeID }
    }

    fileprivate func updateShape(_ shapeID: Int, on slideIndex: Int, _ change: (inout SlideShape) -> Void) throws {
        func update(_ shapes: inout [SlideShape]) -> Bool {
            if let index = shapes.firstIndex(where: { $0.shapeID == shapeID }) {
                change(&shapes[index])
                return true
            }
            for index in shapes.indices {
                guard case .group(var group) = shapes[index].kind, update(&group.children) else { continue }
                shapes[index].kind = .group(group)
                return true
            }
            return false
        }
        guard presentation.slides.indices.contains(slideIndex), update(&presentation.slides[slideIndex].shapes) else {
            throw VBAError.objectRequired
        }
        markModified(slideIndex: slideIndex)
    }

    /// Hides or shows shapes without counting it as a change, returning how they were.
    func setHidden(_ hidden: [Int: Bool], on slideIndex: Int) -> [Int: Bool] {
        var before: [Int: Bool] = [:]
        guard presentation.slides.indices.contains(slideIndex) else { return before }
        for index in presentation.slides[slideIndex].shapes.indices {
            let id = presentation.slides[slideIndex].shapes[index].shapeID
            guard let isHidden = hidden[id] else { continue }
            before[id] = presentation.slides[slideIndex].shapes[index].isHidden
            presentation.slides[slideIndex].shapes[index].isHidden = isHidden
        }
        return before
    }

    fileprivate func nextShapeID(on slideIndex: Int) -> Int {
        (presentation.slides[slideIndex].shapes.lazy.flatMap(\.flattened).map(\.shapeID).max() ?? 1) + 1
    }

    fileprivate static func length(_ value: VBAValue) throws -> Double {
        let length = try value.asDouble()
        guard abs(length) <= 100_000 else { throw VBAError.invalidCall }
        return length
    }

    fileprivate func markModified(slideIndex: Int? = nil) {
        didModifyPresentation = true
        if let slideIndex, presentation.slides.indices.contains(slideIndex) {
            presentation.slides[slideIndex].isModified = true
        }
    }

    fileprivate func recordVisibility(slideIndex: Int, shapeID: Int, visible: Bool) {
        visibilityChanges[slideIndex, default: [:]][shapeID] = visible
    }

    fileprivate func navigate(to link: Hyperlink) {
        navigation = link
        switch link {
        case .slide(let id):
            if let index = presentation.index(of: id) { currentSlideIndex = index }
        case .nextSlide:
            if currentSlideIndex + 1 < presentation.slides.count { currentSlideIndex += 1 }
        case .previousSlide:
            if currentSlideIndex > 0 { currentSlideIndex -= 1 }
        case .firstSlide:
            currentSlideIndex = 0
        case .lastSlide:
            currentSlideIndex = max(0, presentation.slides.count - 1)
        default:
            break
        }
    }

    // MARK: - VBAHost

    public func globalMember(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue? {
        switch name.lowercased() {
        case "application":
            return .object(VBAApplicationObject(host: self))
        case "activepresentation":
            return .object(VBAPresentationObject(host: self))
        case "presentations":
            let collection = VBAPresentationsObject(host: self)
            return arguments.isEmpty ? .object(collection) : try collection.member("item", arguments, in: interpreter)
        case "slideshowwindows":
            let collection = VBASlideShowWindowsObject(host: self)
            return arguments.isEmpty ? .object(collection) : try collection.member("item", arguments, in: interpreter)
        case "activewindow":
            return .object(VBASlideShowWindowObject(host: self))
        default:
            return nil
        }
    }

    public func setGlobalMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws -> Bool {
        false
    }

    public func documentObject(codeName: String, in interpreter: VBAInterpreter) -> (any VBAObject)? {
        codeName.caseInsensitiveCompare("ThisPresentation") == .orderedSame
            ? VBAPresentationObject(host: self)
            : nil
    }

    public func constant(named name: String) -> VBAValue? {
        switch name.lowercased() {
        case "msotrue": return .integer(-1)
        case "msofalse": return .integer(0)
        case "msobringtofront": return .integer(0)
        case "msosendtoback": return .integer(1)
        case "msobringforward": return .integer(2)
        case "msosendbackward": return .integer(3)
        case "msoshaperectangle": return .integer(1)
        case "msoshaperoundedrectangle": return .integer(5)
        case "msoshapeoval": return .integer(9)
        case "msotextorientationhorizontal": return .integer(1)
        case "ppshowtypespeaker": return .integer(1)
        case "ppshowtypewindow": return .integer(2)
        case "ppshowtypekiosk": return .integer(3)
        case "ppslideshowrunning": return .integer(1)
        default: return nil
        }
    }

    public func createObject(_ className: String, in interpreter: VBAInterpreter) -> (any VBAObject)? {
        nil
    }

    public func messageBox(prompt: String, buttons: Int, title: String?) throws -> Int {
        let choices = MacroPrompt.Button.choices(for: buttons)
        let answer = try ask(.message(text: prompt, title: title, buttons: choices))
        return answer.button ?? (choices.contains(.cancel) ? .cancel : choices.last ?? .ok).rawValue
    }

    public func inputBox(prompt: String, title: String?, defaultText: String) throws -> String? {
        try ask(.input(text: prompt, title: title, defaultText: defaultText)).text
    }

    public func debugPrint(_ text: String) {
        output.append(text)
    }

    public func openURL(_ url: URL) throws -> Bool {
        try ask(.openLink(url)).button == MacroPrompt.Button.ok.rawValue
    }

    public func showSendKeys(_ keys: String) throws {
        _ = try ask(.keys(keys))
    }

    fileprivate static func rgbFromVBA(_ value: Int) -> UInt32 {
        let clamped = UInt32(bitPattern: Int32(truncatingIfNeeded: value))
        let r = clamped & 0xFF
        let g = (clamped >> 8) & 0xFF
        let b = (clamped >> 16) & 0xFF
        return (r << 16) | (g << 8) | b
    }

    fileprivate static func vbaFromRGB(_ rgb: UInt32) -> Int {
        let r = (rgb >> 16) & 0xFF
        let g = (rgb >> 8) & 0xFF
        let b = rgb & 0xFF
        return Int(r | (g << 8) | (b << 16))
    }
}

// MARK: - PowerPoint Object Model

private final class VBAApplicationObject: VBAObject {
    let host: VBAPowerPointHost
    var typeName: String { "Application" }
    init(host: VBAPowerPointHost) { self.host = host }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "name": return .string("Dazzle")
        case "version": return .string("2.0")
        case "activepresentation": return .object(VBAPresentationObject(host: host))
        case "presentations":
            let collection = VBAPresentationsObject(host: host)
            return arguments.isEmpty ? .object(collection) : try collection.member("item", arguments, in: interpreter)
        case "slideshowwindows":
            let collection = VBASlideShowWindowsObject(host: host)
            return arguments.isEmpty ? .object(collection) : try collection.member("item", arguments, in: interpreter)
        case "activewindow": return .object(VBASlideShowWindowObject(host: host))
        case "quit", "filedialog", "run":
            throw VBAError(number: 445, "Object doesn't support this action")
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBAPresentationsObject: VBAObject {
    let host: VBAPowerPointHost
    var typeName: String { "Presentations" }
    init(host: VBAPowerPointHost) { self.host = host }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "count": return .integer(1)
        case "", "item":
            let key = try interpreter.letValue(arguments.required(0, "Index"))
            if case .string(let text) = key {
                guard text.caseInsensitiveCompare(host.name) == .orderedSame else { throw VBAError.subscriptOutOfRange }
                return .object(VBAPresentationObject(host: host))
            }
            guard try key.asInteger() == 1 else { throw VBAError.subscriptOutOfRange }
            return .object(VBAPresentationObject(host: host))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    func elements(in _: VBAInterpreter) throws -> [VBAValue] {
        [.object(VBAPresentationObject(host: host))]
    }
}

private final class VBAPresentationObject: VBAObject {
    let host: VBAPowerPointHost
    var typeName: String { "Presentation" }
    init(host: VBAPowerPointHost) { self.host = host }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "name": return .string(host.name)
        case "slides":
            let slides = VBASlidesObject(host: host)
            return arguments.isEmpty ? .object(slides) : try slides.member("item", arguments, in: interpreter)
        case "slideshowwindow": return .object(VBASlideShowWindowObject(host: host))
        case "slideshowsettings": return .object(VBASlideShowSettingsObject(host: host))
        case "followhyperlink":
            let address = try interpreter.letValue(arguments.required(0, "Address")).asString()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = VBALibrary.openableURL(address) else {
                throw VBAError(number: 445, String(localized: "Macro.Unavailable.Shell", bundle: .engine))
            }
            guard try host.openURL(url) else { throw VBAFileSystem.permissionDenied }
            return .empty
        case "save", "saveas", "savecopyas", "close", "printout":
            throw VBAError(number: 445, "Object doesn't support this action")
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBASlideShowSettingsObject: VBAObject {
    let host: VBAPowerPointHost
    var typeName: String { "SlideShowSettings" }
    init(host: VBAPowerPointHost) { self.host = host }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "loopuntilstopped":
            return .integer(host.presentation.showSettings.loops ? -1 : 0)
        case "showtype":
            return .integer(host.presentation.showSettings.isKiosk ? 3 : 1)
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    func setMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws {
        switch name.lowercased() {
        case "loopuntilstopped":
            host.presentation.showSettings.loops = try interpreter.letValue(value).asBoolean()
            host.presentation.isShowSettingsModified = true
            host.markModified()
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBASlideShowWindowsObject: VBAObject {
    let host: VBAPowerPointHost
    var typeName: String { "SlideShowWindows" }
    init(host: VBAPowerPointHost) { self.host = host }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "count": return .integer(1)
        case "", "item":
            let index = try interpreter.letValue(arguments.required(0, "Index")).asInteger()
            guard index == 1 else { throw VBAError.subscriptOutOfRange }
            return .object(VBASlideShowWindowObject(host: host))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    func elements(in _: VBAInterpreter) throws -> [VBAValue] {
        [.object(VBASlideShowWindowObject(host: host))]
    }
}

private final class VBASlideShowWindowObject: VBAObject {
    let host: VBAPowerPointHost
    var typeName: String { "SlideShowWindow" }
    init(host: VBAPowerPointHost) { self.host = host }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "view": return .object(VBASlideShowViewObject(host: host))
        case "presentation": return .object(VBAPresentationObject(host: host))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBASlideShowViewObject: VBAObject {
    let host: VBAPowerPointHost
    var typeName: String { "SlideShowView" }
    init(host: VBAPowerPointHost) { self.host = host }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "currentshowposition":
            return .integer(host.currentSlideIndex + 1)
        case "slide":
            guard host.presentation.slides.indices.contains(host.currentSlideIndex) else {
                throw VBAError.subscriptOutOfRange
            }
            return .object(VBASlideObject(host: host, slideIndex: host.currentSlideIndex))
        case "next":
            host.navigate(to: .nextSlide)
            return .empty
        case "previous":
            host.navigate(to: .previousSlide)
            return .empty
        case "first":
            host.navigate(to: .firstSlide)
            return .empty
        case "last":
            host.navigate(to: .lastSlide)
            return .empty
        case "exit":
            host.navigate(to: .endShow)
            return .empty
        case "gotoslide":
            let index = try interpreter.letValue(arguments.required(0, "Index")).asInteger()
            guard index >= 1, index <= host.presentation.slides.count else { throw VBAError.subscriptOutOfRange }
            host.navigate(to: .slide(host.presentation.slides[index - 1].id))
            return .empty
        case "gotonamedshow":
            let showName = try interpreter.letValue(arguments.required(0, "SlideShowName")).asString()
            guard let show = host.presentation.customShows.first(where: { $0.name.caseInsensitiveCompare(showName) == .orderedSame }) else {
                throw VBAError.invalidCall
            }
            host.navigate(to: .customShow(show.id, returns: false))
            return .empty
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBASlidesObject: VBAObject {
    let host: VBAPowerPointHost
    var typeName: String { "Slides" }
    init(host: VBAPowerPointHost) { self.host = host }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "count":
            return .integer(host.presentation.slides.count)
        case "", "item":
            let key = try interpreter.letValue(arguments.required(0, "Index"))
            let index = try key.asInteger()
            guard index >= 1, index <= host.presentation.slides.count else { throw VBAError.subscriptOutOfRange }
            return .object(VBASlideObject(host: host, slideIndex: index - 1))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    func elements(in _: VBAInterpreter) throws -> [VBAValue] {
        host.presentation.slides.indices.map { .object(VBASlideObject(host: host, slideIndex: $0)) }
    }
}

private final class VBASlideObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    var typeName: String { "Slide" }
    init(host: VBAPowerPointHost, slideIndex: Int) {
        self.host = host
        self.slideIndex = slideIndex
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        guard host.presentation.slides.indices.contains(slideIndex) else { throw VBAError.subscriptOutOfRange }
        switch name.lowercased() {
        case "slideindex", "slidenumber":
            return .integer(slideIndex + 1)
        case "name":
            return .string(host.presentation.slides[slideIndex].title ?? "Slide\(slideIndex + 1)")
        case "shapes":
            let shapes = VBAShapesObject(host: host, slideIndex: slideIndex)
            return arguments.isEmpty ? .object(shapes) : try shapes.member("item", arguments, in: interpreter)
        case "slideshowtransition":
            return .object(VBASlideTransitionObject(host: host, slideIndex: slideIndex))
        case "notespage":
            return .object(VBANotesPageObject(host: host, slideIndex: slideIndex))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBASlideTransitionObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    var typeName: String { "SlideShowTransition" }
    init(host: VBAPowerPointHost, slideIndex: Int) {
        self.host = host
        self.slideIndex = slideIndex
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        guard host.presentation.slides.indices.contains(slideIndex) else { throw VBAError.subscriptOutOfRange }
        switch name.lowercased() {
        case "hidden":
            return .integer(host.presentation.slides[slideIndex].isHidden ? -1 : 0)
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    func setMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws {
        guard host.presentation.slides.indices.contains(slideIndex) else { throw VBAError.subscriptOutOfRange }
        switch name.lowercased() {
        case "hidden":
            host.presentation.slides[slideIndex].isHidden = try interpreter.letValue(value).asBoolean()
            host.markModified(slideIndex: slideIndex)
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBANotesPageObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    var typeName: String { "SlideRange" }
    init(host: VBAPowerPointHost, slideIndex: Int) {
        self.host = host
        self.slideIndex = slideIndex
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "shapes":
            let shapes = VBANotesShapesObject(host: host, slideIndex: slideIndex)
            return arguments.isEmpty ? .object(shapes) : try shapes.member("item", arguments, in: interpreter)
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBANotesShapesObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    var typeName: String { "Shapes" }
    init(host: VBAPowerPointHost, slideIndex: Int) {
        self.host = host
        self.slideIndex = slideIndex
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "count": return .integer(2)
        case "", "item", "placeholders":
            return .object(VBANotesShapeObject(host: host, slideIndex: slideIndex))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBANotesShapeObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    var typeName: String { "Shape" }
    init(host: VBAPowerPointHost, slideIndex: Int) {
        self.host = host
        self.slideIndex = slideIndex
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "textframe", "textframe2":
            return .object(VBANotesTextFrameObject(host: host, slideIndex: slideIndex))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBANotesTextFrameObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    var typeName: String { "TextFrame" }
    init(host: VBAPowerPointHost, slideIndex: Int) {
        self.host = host
        self.slideIndex = slideIndex
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        switch name.lowercased() {
        case "textrange": return .object(VBANotesTextRangeObject(host: host, slideIndex: slideIndex))
        case "hastext":
            guard host.presentation.slides.indices.contains(slideIndex) else { return .integer(0) }
            return .integer(host.presentation.slides[slideIndex].notes.isEmpty ? 0 : -1)
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBANotesTextRangeObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    var typeName: String { "TextRange" }
    init(host: VBAPowerPointHost, slideIndex: Int) {
        self.host = host
        self.slideIndex = slideIndex
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        guard host.presentation.slides.indices.contains(slideIndex) else { throw VBAError.subscriptOutOfRange }
        switch name.lowercased() {
        case "", "text": return .string(host.presentation.slides[slideIndex].notes)
        default: throw VBAError.unsupportedMember(name)
        }
    }

    func setMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws {
        guard host.presentation.slides.indices.contains(slideIndex) else { throw VBAError.subscriptOutOfRange }
        switch name.lowercased() {
        case "", "text":
            host.presentation.slides[slideIndex].notes = try interpreter.letValue(value).asString()
            host.presentation.slides[slideIndex].areNotesModified = true
            host.markModified(slideIndex: slideIndex)
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBAShapesObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    var typeName: String { "Shapes" }
    init(host: VBAPowerPointHost, slideIndex: Int) {
        self.host = host
        self.slideIndex = slideIndex
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        guard host.presentation.slides.indices.contains(slideIndex) else { throw VBAError.subscriptOutOfRange }
        let shapes = host.presentation.slides[slideIndex].shapes
        switch name.lowercased() {
        case "count":
            return .integer(shapes.count)
        case "", "item":
            let selector = try interpreter.letValue(arguments.required(0, "Index"))
            if case .string(let targetName) = selector {
                guard let shape = shapes.first(where: { $0.name.caseInsensitiveCompare(targetName) == .orderedSame }) else {
                    throw VBAError.invalidCall
                }
                return .object(VBAShapeObject(host: host, slideIndex: slideIndex, shapeID: shape.shapeID))
            }
            let position = try selector.asInteger()
            guard position >= 1, position <= shapes.count else { throw VBAError.subscriptOutOfRange }
            return .object(VBAShapeObject(host: host, slideIndex: slideIndex, shapeID: shapes[position - 1].shapeID))
        case "addshape":
            let shapeType = try interpreter.letValue(arguments.required(0, "Type")).asInteger()
            let left = try VBAPowerPointHost.length(interpreter.letValue(arguments.required(1, "Left")))
            let top = try VBAPowerPointHost.length(interpreter.letValue(arguments.required(2, "Top")))
            let width = try VBAPowerPointHost.length(interpreter.letValue(arguments.required(3, "Width")))
            let height = try VBAPowerPointHost.length(interpreter.letValue(arguments.required(4, "Height")))
            let nextID = host.nextShapeID(on: slideIndex)
            let preset: String = switch shapeType {
            case 5: "roundRect"
            case 9: "ellipse"
            default: "rect"
            }
            var shape = SlideShape(
                shapeID: nextID,
                name: "Shape \(nextID)",
                kind: .shape,
                frame: EMURect(points: CGRect(x: left, y: top, width: max(width, 1), height: max(height, 1)))
            )
            shape.geometry = .preset(preset, adjustments: [:])
            shape.edits = [.identity, .transform, .geometry]
            host.presentation.slides[slideIndex].shapes.append(shape)
            host.markModified(slideIndex: slideIndex)
            return .object(VBAShapeObject(host: host, slideIndex: slideIndex, shapeID: shape.shapeID))
        case "addtextbox":
            let left = try VBAPowerPointHost.length(interpreter.letValue(arguments.required(1, "Left")))
            let top = try VBAPowerPointHost.length(interpreter.letValue(arguments.required(2, "Top")))
            let width = try VBAPowerPointHost.length(interpreter.letValue(arguments.required(3, "Width")))
            let height = try VBAPowerPointHost.length(interpreter.letValue(arguments.required(4, "Height")))
            let nextID = host.nextShapeID(on: slideIndex)
            var shape = SlideShape(
                shapeID: nextID,
                name: "TextBox \(nextID)",
                kind: .shape,
                frame: EMURect(points: CGRect(x: left, y: top, width: max(width, 1), height: max(height, 1)))
            )
            shape.isTextBox = true
            shape.text = TextBody(paragraphs: [Paragraph(properties: ParagraphProperties(), runs: [])])
            shape.edits = [.identity, .transform, .text]
            host.presentation.slides[slideIndex].shapes.append(shape)
            host.markModified(slideIndex: slideIndex)
            return .object(VBAShapeObject(host: host, slideIndex: slideIndex, shapeID: shape.shapeID))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    func elements(in _: VBAInterpreter) throws -> [VBAValue] {
        guard host.presentation.slides.indices.contains(slideIndex) else { return [] }
        return host.presentation.slides[slideIndex].shapes.map {
            .object(VBAShapeObject(host: host, slideIndex: slideIndex, shapeID: $0.shapeID))
        }
    }
}

private final class VBAShapeObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    let shapeID: Int
    var typeName: String { "Shape" }

    init(host: VBAPowerPointHost, slideIndex: Int, shapeID: Int) {
        self.host = host
        self.slideIndex = slideIndex
        self.shapeID = shapeID
    }

    private func currentShape() throws -> SlideShape {
        guard let shape = host.shape(shapeID, on: slideIndex) else { throw VBAError.objectRequired }
        return shape
    }

    private func topLevelIndex() throws -> Int {
        guard host.presentation.slides.indices.contains(slideIndex),
              let index = host.presentation.slides[slideIndex].shapes.firstIndex(where: { $0.shapeID == shapeID }) else {
            throw VBAError.invalidCall
        }
        return index
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        let shape = try currentShape()
        switch name.lowercased() {
        case "id": return .integer(shape.shapeID)
        case "name": return .string(shape.name)
        case "visible": return .integer(shape.isHidden ? 0 : -1)
        case "left": return .double(shape.frame.points.minX)
        case "top": return .double(shape.frame.points.minY)
        case "width": return .double(shape.frame.points.width)
        case "height": return .double(shape.frame.points.height)
        case "rotation": return .double(shape.rotation)
        case "alternativetext": return .string(shape.altText ?? "")
        case "textframe", "textframe2":
            return .object(VBATextFrameObject(host: host, slideIndex: slideIndex, shapeID: shapeID))
        case "fill":
            return .object(VBAFillObject(host: host, slideIndex: slideIndex, shapeID: shapeID))
        case "line":
            return .object(VBALineObject(host: host, slideIndex: slideIndex, shapeID: shapeID))
        case "delete":
            let idx = try topLevelIndex()
            host.presentation.slides[slideIndex].shapes.remove(at: idx)
            host.presentation.slides[slideIndex].hasRemovedShapes = true
            host.markModified(slideIndex: slideIndex)
            return .empty
        case "zorder":
            let idx = try topLevelIndex()
            let cmd = try interpreter.letValue(arguments.required(0, "ZOrderCmd")).asInteger()
            var list = host.presentation.slides[slideIndex].shapes
            let moved = list.remove(at: idx)
            switch cmd {
            case 0: list.append(moved)
            case 1: list.insert(moved, at: 0)
            case 2: list.insert(moved, at: min(idx + 1, list.count))
            case 3: list.insert(moved, at: max(idx - 1, 0))
            default: list.insert(moved, at: idx)
            }
            host.presentation.slides[slideIndex].shapes = list
            host.markModified(slideIndex: slideIndex)
            return .empty
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    private func setFrame(_ change: (inout CGRect) -> Void) throws {
        try host.updateShape(shapeID, on: slideIndex) {
            var frame = $0.frame.points
            change(&frame)
            $0.frame = EMURect(points: frame)
            $0.hasOwnFrame = true
            $0.edits.insert(.transform)
        }
    }

    func setMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws {
        let value = try interpreter.letValue(value)
        switch name.lowercased() {
        case "name":
            let name = try value.asString()
            try host.updateShape(shapeID, on: slideIndex) { $0.name = name; $0.edits.insert(.identity) }
        case "visible":
            let visible = try value.asBoolean()
            try host.updateShape(shapeID, on: slideIndex) { $0.isHidden = !visible }
            host.recordVisibility(slideIndex: slideIndex, shapeID: shapeID, visible: visible)
        case "left":
            let left = try VBAPowerPointHost.length(value)
            try setFrame { $0.origin.x = left }
        case "top":
            let top = try VBAPowerPointHost.length(value)
            try setFrame { $0.origin.y = top }
        case "width":
            let width = max(try VBAPowerPointHost.length(value), 1)
            try setFrame { $0.size.width = width }
        case "height":
            let height = max(try VBAPowerPointHost.length(value), 1)
            try setFrame { $0.size.height = height }
        case "rotation":
            let rotation = SlideShape.normalized(try VBAPowerPointHost.length(value))
            try host.updateShape(shapeID, on: slideIndex) { $0.rotation = rotation; $0.edits.insert(.transform) }
        case "alternativetext":
            let text = try value.asString()
            try host.updateShape(shapeID, on: slideIndex) { $0.altText = text; $0.edits.insert(.altText) }
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBATextFrameObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    let shapeID: Int
    var typeName: String { "TextFrame" }
    init(host: VBAPowerPointHost, slideIndex: Int, shapeID: Int) {
        self.host = host
        self.slideIndex = slideIndex
        self.shapeID = shapeID
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        guard let shape = host.shape(shapeID, on: slideIndex) else { throw VBAError.objectRequired }
        switch name.lowercased() {
        case "hastext":
            return .integer((shape.text?.isEmpty == false) ? -1 : 0)
        case "textrange":
            return .object(VBATextRangeObject(host: host, slideIndex: slideIndex, shapeID: shapeID))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBATextRangeObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    let shapeID: Int
    var typeName: String { "TextRange" }
    init(host: VBAPowerPointHost, slideIndex: Int, shapeID: Int) {
        self.host = host
        self.slideIndex = slideIndex
        self.shapeID = shapeID
    }

    private func currentShape() throws -> SlideShape {
        guard let shape = host.shape(shapeID, on: slideIndex) else { throw VBAError.objectRequired }
        return shape
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        let shape = try currentShape()
        switch name.lowercased() {
        case "", "text":
            return .string(shape.text?.plainText ?? "")
        case "font":
            return .object(VBAFontObject(host: host, slideIndex: slideIndex, shapeID: shapeID))
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    func setMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws {
        let shape = try currentShape()
        switch name.lowercased() {
        case "", "text":
            let text = try interpreter.letValue(value).asString()
            let existing = shape.text
            let runProps = existing?.paragraphs.first?.runs.first?.properties
                ?? existing?.paragraphs.first?.properties.defaultRun
                ?? RunProperties()
            let paraProps = existing?.paragraphs.first?.properties ?? ParagraphProperties()
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
            let paragraphs = lines.map { line in
                Paragraph(properties: paraProps, runs: line.isEmpty ? [] : [TextRun(text: String(line), properties: runProps)])
            }
            var body = existing ?? TextBody(paragraphs: paragraphs)
            body.paragraphs = paragraphs
            try host.updateShape(shapeID, on: slideIndex) { $0.text = body; $0.edits.insert(.text) }
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBAFontObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    let shapeID: Int
    var typeName: String { "Font" }
    init(host: VBAPowerPointHost, slideIndex: Int, shapeID: Int) {
        self.host = host
        self.slideIndex = slideIndex
        self.shapeID = shapeID
    }

    private func currentShape() throws -> SlideShape {
        guard let shape = host.shape(shapeID, on: slideIndex) else { throw VBAError.objectRequired }
        return shape
    }

    private func mutateRuns(_ update: (inout RunProperties) -> Void) throws {
        var body = try currentShape().text
            ?? TextBody(paragraphs: [Paragraph(properties: ParagraphProperties(), runs: [])])
        for p in body.paragraphs.indices {
            update(&body.paragraphs[p].properties.defaultRun)
            for r in body.paragraphs[p].runs.indices {
                update(&body.paragraphs[p].runs[r].properties)
            }
        }
        try host.updateShape(shapeID, on: slideIndex) { $0.text = body; $0.edits.insert(.text) }
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        let shape = try currentShape()
        let run = shape.text?.paragraphs.first?.runs.first?.properties
        switch name.lowercased() {
        case "bold": return .integer(run?.isBold == true ? -1 : 0)
        case "italic": return .integer(run?.isItalic == true ? -1 : 0)
        case "size": return .double(Double(run?.size ?? 1800) / 100.0)
        case "name": return .string(run?.latinFont ?? "")
        case "color": return .object(VBAColorFormatObject(host: host, slideIndex: slideIndex, shapeID: shapeID, target: .font))
        default: throw VBAError.unsupportedMember(name)
        }
    }

    func setMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws {
        let v = try interpreter.letValue(value)
        switch name.lowercased() {
        case "bold":
            let flag = try v.asBoolean()
            try mutateRuns { $0.isBold = flag }
        case "italic":
            let flag = try v.asBoolean()
            try mutateRuns { $0.isItalic = flag }
        case "size":
            let pts = try v.asDouble()
            guard (1...4000).contains(pts) else { throw VBAError.invalidCall }
            try mutateRuns { $0.size = Int((pts * 100).rounded()) }
        case "name":
            let fontName = try v.asString()
            try mutateRuns { $0.latinFont = fontName }
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBAFillObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    let shapeID: Int
    var typeName: String { "FillFormat" }
    init(host: VBAPowerPointHost, slideIndex: Int, shapeID: Int) {
        self.host = host
        self.slideIndex = slideIndex
        self.shapeID = shapeID
    }

    private func currentShape() throws -> SlideShape {
        guard let shape = host.shape(shapeID, on: slideIndex) else { throw VBAError.objectRequired }
        return shape
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        let shape = try currentShape()
        switch name.lowercased() {
        case "forecolor":
            return .object(VBAColorFormatObject(host: host, slideIndex: slideIndex, shapeID: shapeID, target: .fill))
        case "visible":
            let visible = shape.fill != Fill.none
            return .integer(visible ? -1 : 0)
        case "solid":
            return .empty
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    func setMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws {
        _ = try currentShape()
        switch name.lowercased() {
        case "visible":
            let shape = try currentShape()
            let visible = try interpreter.letValue(value).asBoolean()
            if !visible, shape.fill != Fill.none { host.hiddenFills[shape.id] = shape.fill }
            let fill = visible ? host.hiddenFills[shape.id] ?? shape.fill.flatMap { $0 == .none ? nil : $0 } ?? .solid(.scheme("accent1")) : Fill.none
            try host.updateShape(shapeID, on: slideIndex) { $0.fill = fill; $0.edits.insert(.fill) }
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBALineObject: VBAObject {
    let host: VBAPowerPointHost
    let slideIndex: Int
    let shapeID: Int
    var typeName: String { "LineFormat" }
    init(host: VBAPowerPointHost, slideIndex: Int, shapeID: Int) {
        self.host = host
        self.slideIndex = slideIndex
        self.shapeID = shapeID
    }

    private func currentShape() throws -> SlideShape {
        guard let shape = host.shape(shapeID, on: slideIndex) else { throw VBAError.objectRequired }
        return shape
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        let shape = try currentShape()
        switch name.lowercased() {
        case "forecolor":
            return .object(VBAColorFormatObject(host: host, slideIndex: slideIndex, shapeID: shapeID, target: .line))
        case "visible":
            let visible = shape.line?.fill != Fill.none
            return .integer(visible ? -1 : 0)
        default:
            throw VBAError.unsupportedMember(name)
        }
    }

    func setMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws {
        let shape = try currentShape()
        switch name.lowercased() {
        case "visible":
            let visible = try interpreter.letValue(value).asBoolean()
            var line = shape.line ?? LineStyle()
            if !visible, line.fill != Fill.none { host.hiddenLines[shape.id] = line.fill }
            line.fill = visible ? host.hiddenLines[shape.id] ?? line.fill.flatMap { $0 == .none ? nil : $0 } ?? .solid(.scheme("tx1")) : Fill.none
            try host.updateShape(shapeID, on: slideIndex) { $0.line = line; $0.edits.insert(.line) }
        default:
            throw VBAError.unsupportedMember(name)
        }
    }
}

private final class VBAColorFormatObject: VBAObject {
    enum Target { case fill, line, font }
    let host: VBAPowerPointHost
    let slideIndex: Int
    let shapeID: Int
    let target: Target
    var typeName: String { "ColorFormat" }

    init(host: VBAPowerPointHost, slideIndex: Int, shapeID: Int, target: Target) {
        self.host = host
        self.slideIndex = slideIndex
        self.shapeID = shapeID
        self.target = target
    }

    private func currentShape() throws -> SlideShape {
        guard let shape = host.shape(shapeID, on: slideIndex) else { throw VBAError.objectRequired }
        return shape
    }

    func member(_ name: String, _ arguments: VBAArguments, in interpreter: VBAInterpreter) throws -> VBAValue {
        let shape = try currentShape()
        guard name.lowercased() == "rgb" else { throw VBAError.unsupportedMember(name) }
        let fill: Fill? = switch target {
        case .fill: shape.fill
        case .line: shape.line?.fill
        case .font: shape.text?.paragraphs.first?.runs.first?.properties.fill
        }
        if case .solid(let color) = fill, case .rgb(let rgb) = color.base {
            return .integer(VBAPowerPointHost.vbaFromRGB(rgb))
        }
        return .integer(0)
    }

    func setMember(_ name: String, _ arguments: VBAArguments, to value: VBAValue, in interpreter: VBAInterpreter) throws {
        let shape = try currentShape()
        guard name.lowercased() == "rgb" else { throw VBAError.unsupportedMember(name) }
        let rgb = VBAPowerPointHost.rgbFromVBA(try interpreter.letValue(value).asInteger())
        let fill = Fill.solid(.rgb(rgb))
        switch target {
        case .fill:
            try host.updateShape(shapeID, on: slideIndex) { $0.fill = fill; $0.edits.insert(.fill) }
        case .line:
            var line = shape.line ?? LineStyle()
            line.fill = fill
            try host.updateShape(shapeID, on: slideIndex) { $0.line = line; $0.edits.insert(.line) }
        case .font:
            var body = try currentShape().text
                ?? TextBody(paragraphs: [Paragraph(properties: ParagraphProperties(), runs: [])])
            for p in body.paragraphs.indices {
                body.paragraphs[p].properties.defaultRun.fill = fill
                for r in body.paragraphs[p].runs.indices {
                    body.paragraphs[p].runs[r].properties.fill = fill
                }
            }
            try host.updateShape(shapeID, on: slideIndex) { $0.text = body; $0.edits.insert(.text) }
        }
    }
}

// MARK: - Presentation macro execution

extension Presentation {
    public var vbaProjectData: Data? {
        if let direct = data(at: "ppt/vbaProject.bin") { return direct }
        for path in partNames where path.lowercased().hasSuffix("vbaproject.bin") {
            if let bytes = data(at: path) { return bytes }
        }
        return nil
    }

    public var hasMacros: Bool { vbaProjectData != nil }

    public var vbaProject: VBAProject? {
        guard let bytes = vbaProjectData else { return nil }
        return try? VBAProject(data: bytes)
    }

    public var runnableMacros: [VBAProject.Entry] {
        vbaProject?.runnableMacros ?? []
    }

    public static func macroButtonName(for shape: SlideShape) -> String? {
        let prefix = "ppaction://macro?name="
        guard let source = shape.source,
              let root = XMLLite.fragment(source, namespaces: OOXML.namespaces),
              let action = root.children.first?.firstDescendant(atPath: "cNvPr/hlinkClick")?.attribute("action"),
              action.lowercased().hasPrefix(prefix) else { return nil }
        let raw = String(action.dropFirst(prefix.count))
        return raw.removingPercentEncoding ?? raw
    }
}
