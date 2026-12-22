#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// One effect in a slide's animation sequence, as PowerPoint's animation
/// pane lists them: a shape, or some of its paragraphs, coming in, drawing
/// attention, going out, or moving along a path.
public struct ShapeAnimation: Identifiable, Equatable, Hashable, Sendable {
    public struct TextDelivery: Equatable, Hashable, Sendable {
        public enum Unit: String, Sendable { case character = "lt", word = "wd" }
        public var unit: Unit
        public var backwards: Bool
        public var interval: Double?

        public init(_ unit: Unit, backwards: Bool = false, interval: Double? = nil) {
            self.unit = unit
            self.backwards = backwards
            self.interval = interval
        }

        func boundaries(_ text: String) -> [Int] {
            var ends: [Int] = []
            var offset = 0
            var inWord = false
            for character in text {
                if unit == .word && !character.isWhitespace && !inWord && offset > 0 && !ends.isEmpty {
                    ends[ends.count - 1] = offset
                }
                offset += character.utf16.count
                if unit == .character || !character.isWhitespace && !inWord { ends.append(offset) }
                inWord = !character.isWhitespace
            }
            if !ends.isEmpty { ends[ends.count - 1] = offset }
            return ends
        }
    }

    public var textDelivery: TextDelivery?

    func textParts(_ body: TextBody) -> [(index: Int, ends: [Int])] {
        guard let delivery = textDelivery else { return [] }
        return body.paragraphs.enumerated().compactMap { index, paragraph in
            guard paragraphs?.contains(index) != false else { return nil }
            return (index, delivery.boundaries(paragraph.plainText))
        }
    }

    func timedText(for shapes: [SlideShape], writing: Bool) -> ShapeAnimation {
        guard let delivery = textDelivery, (delivery.interval == nil) == writing,
              let body = shapes.lazy.flatMap(\.flattened).first(where: { $0.shapeID == shapeID })?.text else { return self }
        let count = textParts(body).reduce(0) { $0 + $1.ends.count }
        guard count > 0 else { return self }
        var result = self
        if writing {
            result.textDelivery?.interval = duration / Double(count)
        } else if let interval = delivery.interval, interval.isFinite, interval > 0 {
            result.duration = min(86_400, duration + interval * Double(duration > 0 ? count - 1 : count))
        }
        return result
    }

    public enum Category: Equatable, Hashable, Sendable {
        case entrance
        case emphasis
        case exit
        case motionPath
        /// Anything else the sequence runs, such as playing a video, by its
        /// `presetClass`.
        case other(String)

        public init(presetClass: String?) {
            self = switch presetClass {
            case "entr": .entrance
            case "emph": .emphasis
            case "exit": .exit
            case "path": .motionPath
            default: .other(presetClass ?? "")
            }
        }

        public var presetClass: String {
            switch self {
            case .entrance: "entr"
            case .emphasis: "emph"
            case .exit: "exit"
            case .motionPath: "path"
            case .other(let name): name
            }
        }
    }

    /// The edge an effect comes in from or goes out to, as `presetSubtype`
    /// numbers them.
    public enum Direction: Int, CaseIterable, Hashable, Sendable {
        case top = 1
        case right = 2
        case bottom = 4
        case left = 8
        case topRight = 3
        case bottomRight = 6
        case bottomLeft = 12
        case topLeft = 9

        public static let edges: [Direction] = [.top, .right, .bottom, .left]

        var horizontal: Direction? { Direction(rawValue: rawValue & 10) }
        var vertical: Direction? { Direction(rawValue: rawValue & 5) }

        public var opposite: Direction {
            switch self {
            case .top: .bottom
            case .right: .left
            case .bottom: .top
            case .left: .right
            case .topRight: .bottomLeft
            case .bottomRight: .topLeft
            case .bottomLeft: .topRight
            case .topLeft: .bottomRight
            }
        }
    }

    public enum Effect: Equatable, Hashable, Sendable {
        case appear
        case fade
        case fly(Direction)
        case wipe(Direction)
        case zoom
        case twirl
        case compress
        case pop
        case flip
        case float
        case pulse
        case blink
        case bounce
        case spin
        case growShrink
        case transparency
        case teeter
        case shake
        case swing
        case path(MotionPath)
        case filter(AnimationFilter, id: Int, subtype: Int)
        /// An effect Dazzle does not make itself: played as near as it can,
        /// and written back as read.
        case preset(id: Int, subtype: Int)

        /// What each kind of animation offers to add.
        public static func choices(for category: Category) -> [Effect] {
            switch category {
            case .entrance, .exit: [.appear, .fade, .fly(.bottom), .wipe(.bottom), .zoom, .float, .bounce, .twirl, .compress, .pop]
            case .emphasis: [.pulse, .spin, .growShrink, .teeter, .shake, .swing, .transparency, .blink, .bounce, .flip]
            case .motionPath: [.path(.line)]
            case .other: []
            }
        }

        /// `presetID`, which tells PowerPoint which effect it is.
        public var presetID: Int {
            switch self {
            case .appear: 1
            case .fly: 2
            case .growShrink: 6
            case .spin: 8
            case .transparency: 9
            case .fade: 10
            case .wipe: 22
            case .pulse, .bounce: 26
            case .teeter: 32
            case .blink: 35
            case .float: 42
            case .twirl: 49
            case .compress: 50
            case .pop, .flip, .shake, .swing: 0
            case .zoom: 53
            case .path: 0
            case .preset(let id, _), .filter(_, let id, _): id
            }
        }

        public var presetSubtype: Int {
            switch self {
            case .fly(let direction), .wipe(let direction): direction.rawValue
            case .zoom: 16
            case .preset(_, let subtype), .filter(_, _, let subtype): subtype
            default: 0
            }
        }

        public var direction: Direction? {
            switch self {
            case .fly(let direction), .wipe(let direction): direction
            default: nil
            }
        }

        /// The same effect from another edge.
        public var directions: [Direction] {
            if case .fly = self { return Direction.allCases }
            return direction == nil ? [] : Direction.edges
        }

        public func with(_ direction: Direction) -> Effect {
            switch self {
            case .fly: .fly(direction)
            case .wipe: .wipe(direction.vertical ?? direction)
            default: self
            }
        }

        /// Whether it is the same effect, whichever edge it uses.
        public func isKind(of other: Effect) -> Bool {
            switch (self, other) {
            case (.fly, .fly), (.wipe, .wipe): true
            default: self == other
            }
        }

        static func popScale(_ t: Double) -> Double {
            let remaining = 1 - t
            return t * (1 + remaining * (1 + 2.8 * remaining))
        }

        static func flipWidth(_ t: Double) -> Double {
            let width = abs(cos(.pi * t))
            return width < 0.00001 ? 0 : width
        }

        /// How long it runs unless changed, in seconds.
        public var defaultDuration: Double {
            switch self {
            case .appear: 0
            case .fade, .fly, .wipe, .zoom, .twirl, .pop, .pulse, .transparency: 0.5
            case .float, .teeter, .shake, .swing, .blink, .bounce, .compress, .flip: 1
            case .spin, .growShrink, .path: 2
            case .preset, .filter: 0.5
            }
        }

        var supportsKeynoteRepeat: Bool {
            switch self {
            case .pulse, .teeter, .blink, .bounce, .flip, .shake, .swing: true
            default: false
            }
        }

        /// Whether Dazzle writes the effect itself, so can change its timing.
        public var isMadeByDazzle: Bool {
            switch self { case .preset, .filter: return false; default: break }
            return true
        }
    }

    public enum Trigger: Hashable, Sendable, CaseIterable {
        case onClick
        case withPrevious
        case afterPrevious
    }

    public let id: UUID
    /// The `cNvPr id` of the shape it animates.
    public var shapeID: Int
    /// For text built a paragraph at a time, which paragraphs, from zero.
    public var paragraphs: ClosedRange<Int>?

    public struct TableBuild: Equatable, Hashable, Sendable {
        public enum Unit: String, Sendable { case row, column, cell }
        public var unit: Unit
        public var index: Int

        public init(_ unit: Unit, index: Int) {
            self.unit = unit
            self.index = index
        }

        var delivery: String {
            switch unit {
            case .row: "By Row"
            case .column: "By Column"
            case .cell: "By Cell"
            }
        }
    }
    public var tableBuild: TableBuild?
    public var category: Category
    public var effect: Effect {
        didSet { if effect != .blink { blinkKeys = [] } }
    }
    public var clickShapeID: Int?
    public enum MediaCommand: String, Sendable, Hashable {
        case play, pause, togglePause, stop

        var preset: Int {
            switch self {
            case .play: 1
            case .pause, .togglePause: 2
            case .stop: 3
            }
        }
    }
    public var mediaCommand: MediaCommand?
    public var mediaPosition: Double = 0
    public struct Sound: Equatable, Hashable, Sendable {
        public let path: String
        public let volume: Double
    }
    public var sound: Sound?
    public var trigger: Trigger
    /// Seconds, from when it starts to when it settles.
    public var duration: Double
    /// Seconds after its trigger before it starts.
    public var delay: Double = 0
    /// The effect's `p:par` as read. Kept while only when it starts changes,
    /// so whatever Dazzle does not model about it survives; dropped once the
    /// effect itself is changed and has to be written anew.
    public var source: String?
    /// The independent axis values of an imported grow/shrink behaviour.
    public var scaling: AnimationScale?
    public var timingCurve: AnimationTimingCurve?
    public var repetition: AnimationRepetition?
    public struct VisibilityKey: Equatable, Hashable, Sendable {
        let time: Int
        let visible: Bool
    }

    public internal(set) var blinkKeys: [VisibilityKey] = []
    static let defaultBlink = [VisibilityKey(time: 0, visible: false), VisibilityKey(time: 50_000, visible: true)]
    public var opacity: AnimationScalar?
    public var rotationBehavior: AnimationScalar?
    public var colorChange: AnimationColorChange?

    public static let defaultOpacity = AnimationScalar(to: 0.5)

    public var actionAmount: Double? {
        get {
            guard category == .emphasis, colorChange == nil else { return nil }
            switch effect {
            case .spin where scaling == nil && opacity == nil:
                guard let rotationBehavior else { return 360 }
                guard let by = rotationBehavior.by, rotationBehavior == AnimationScalar(by: by),
                      (-35_000...35_000).contains(by) else { return nil }
                return by
            case .growShrink where rotationBehavior == nil && opacity == nil:
                let scale = scaling ?? AnimationScale()
                guard scale.from == CGSize(width: 1, height: 1), scale.to.width == scale.to.height,
                      (0...1000).contains(scale.to.width) else { return nil }
                return Double(scale.to.width) * 100
            case .transparency where rotationBehavior == nil && scaling == nil:
                guard let to = opacity?.to, (0...1).contains(to), opacity == AnimationScalar(to: to) else { return nil }
                return to * 100
            default: return nil
            }
        }
        set {
            guard let amount = newValue, let previous = actionAmount, previous != amount,
                  actionRange.contains(amount) else { return }
            switch effect {
            case .spin: rotationBehavior = AnimationScalar(by: amount)
            case .growShrink: scaling = AnimationScale(to: CGSize(width: amount / 100, height: amount / 100))
            case .transparency: opacity = AnimationScalar(to: amount / 100)
            default: break
            }
        }
    }

    public var actionRange: ClosedRange<Double> {
        switch effect {
        case .spin: -35_000...35_000
        case .growShrink: 0...100_000
        default: 0...100
        }
    }

    public static let cycles = [1, 2, 3, 5, 10, 0]
    public var cycleIndex: Int? {
        get {
            guard let repetition else { return 0 }
            guard repetition.repeatDuration == nil,
                  let index = Self.cycles.firstIndex(where: { Double($0) == (repetition.count ?? 0) }) else { return nil }
            return index + (repetition.autoReverses ? Self.cycles.count : 0)
        }
        set {
            guard let index = newValue, (0..<(Self.cycles.count * 2)).contains(index) else { return }
            let count = Self.cycles[index % Self.cycles.count]
            repetition = index == 0 ? nil : AnimationRepetition(count: count == 0 ? nil : Double(count), autoReverses: index >= Self.cycles.count)
        }
    }

    public var curveIndex: Int? {
        get {
            guard let timingCurve else { return 0 }
            return (timingCurve.acceleration > 0 ? 1 : 0) + (timingCurve.deceleration > 0 ? 2 : 0)
        }
        set {
            guard let index = newValue, (0...3).contains(index) else { return }
            timingCurve = index == 0 ? nil : AnimationTimingCurve(acceleration: index & 1 == 1 ? 0.5 : 0, deceleration: index & 2 == 2 ? 0.5 : 0)
        }
    }

    public var activeDuration: Double { repetition?.duration(base: duration) ?? duration }

    public func progress(elapsed: Double, finished: Bool = false) -> Double {
        if let repetition { return repetition.progress(elapsed: elapsed, base: duration, finished: finished) }
        return finished || duration <= 0 ? 1 : min(elapsed / duration, 1)
    }

    public init(
        id: UUID = UUID(), shapeID: Int, paragraphs: ClosedRange<Int>? = nil, category: Category, effect: Effect,
        trigger: Trigger = .onClick, duration: Double? = nil, delay: Double = 0, source: String? = nil,
        scaling: AnimationScale? = nil, timingCurve: AnimationTimingCurve? = nil, repetition: AnimationRepetition? = nil,
        opacity: AnimationScalar? = nil, rotationBehavior: AnimationScalar? = nil, colorChange: AnimationColorChange? = nil
    ) {
        self.id = id
        self.shapeID = shapeID
        self.paragraphs = paragraphs
        self.category = category
        self.effect = effect
        self.trigger = trigger
        self.duration = duration ?? effect.defaultDuration
        self.delay = delay
        self.source = source
        self.scaling = scaling
        self.timingCurve = timingCurve
        self.repetition = repetition
        self.opacity = opacity ?? (effect == .transparency ? Self.defaultOpacity : nil)
        self.rotationBehavior = rotationBehavior
        self.colorChange = colorChange
    }

    /// The same effect, as a new entry, for a copy of its slide.
    public init(copying animation: ShapeAnimation, id: UUID = UUID()) {
        self.init(
            id: id, shapeID: animation.shapeID, paragraphs: animation.paragraphs, category: animation.category,
            effect: animation.effect, trigger: animation.trigger, duration: animation.duration,
            delay: animation.delay, source: animation.source, scaling: animation.scaling, timingCurve: animation.timingCurve, repetition: animation.repetition,
            opacity: animation.opacity, rotationBehavior: animation.rotationBehavior, colorChange: animation.colorChange
        )
        blinkKeys = animation.blinkKeys
        tableBuild = animation.tableBuild
        textDelivery = animation.textDelivery
        clickShapeID = animation.clickShapeID
        mediaCommand = animation.mediaCommand
        mediaPosition = animation.mediaPosition
    }

    /// Whether it starts a video or sound the slide holds: a play command as
    /// read, or one Dazzle made.
    public var playsMedia: Bool {
        category == .other("mediacall") && mediaCommand == .play
    }

    /// Starts the video or sound in the shape, as PowerPoint's play command does.
    public static func playingMedia(shapeID: Int, trigger: Trigger, delay: Double = 0) -> ShapeAnimation {
        controllingMedia(.play, shapeID: shapeID, trigger: trigger, delay: delay)
    }

    public static func controllingMedia(_ command: MediaCommand, shapeID: Int, trigger: Trigger, delay: Double = 0) -> ShapeAnimation {
        var animation = ShapeAnimation(
            shapeID: shapeID, category: .other("mediacall"), effect: .preset(id: command.preset, subtype: 0), trigger: trigger,
            duration: 0.001, delay: delay
        )
        animation.mediaCommand = command
        return animation
    }
}

/// A step in a slide's main sequence that isn't an effect on a shape, such
/// as an ink replay or a sound on its own. It isn’t listed and is
/// written back as read, after the effect it followed.
public struct OpaqueAnimationStep: Equatable, Hashable, Sendable {
    let playbackID = UUID()
    enum Playback: Equatable, Hashable, Sendable {
        case ink(Int, ShapeAnimation.Category, ShapeAnimation.Effect)
        case audio(String, Double)

        init?(_ xml: String) {
            guard let root = XMLLite.fragment(xml, namespaces: OOXML.namespaces) else { return nil }
            if let effect = AnimationXML.firstElement(named: "animEffect", in: root),
               let id = effect.firstDescendant(atPath: "cBhvr/tgtEl/inkTgt")?.attribute("spid").flatMap(Int.init) {
                let reveal: ShapeAnimation.Effect = switch effect.attribute("filter") {
                case "wipe(up)": .wipe(.bottom)
                case "wipe(down)": .wipe(.top)
                case "wipe(left)": .wipe(.right)
                case "wipe(right)": .wipe(.left)
                default: .fade
                }
                self = .ink(id, effect.attribute("transition") == "out" ? .exit : .entrance, reveal)
                return
            }
            guard let audio = AnimationXML.firstElement(named: "audio", in: root)?.firstChild(named: "cMediaNode"),
                  let id = audio.firstDescendant(atPath: "tgtEl/sndTgt")?.attribute("embed") else { return nil }
            let level = Int(audio.attribute("vol") ?? "") ?? 100000
            let muted = ["1", "true"].contains(audio.attribute("mute") ?? "")
            self = .audio(id, muted ? 0 : Double(min(100000, max(0, level))) / 100000)
        }
    }
    private(set) var playback: Playback?
    /// Its `p:par` as read.
    public var source: String { didSet { playback = Playback(source) } }
    /// Where it sat: starting a click, or with or after the step before it.
    public var trigger: ShapeAnimation.Trigger
    public var delay: Double
    public var duration: Double
    /// The effects read before it, the nearest last; it goes after
    /// whichever of them is still there.
    public var follows: [ShapeAnimation.ID]

    public init(source: String, trigger: ShapeAnimation.Trigger, delay: Double = 0, duration: Double = 0,
                follows: [ShapeAnimation.ID] = []) {
        self.source = source
        playback = Playback(source)
        self.trigger = trigger
        self.delay = delay
        self.duration = duration
        self.follows = follows
    }
}

/// OOXML's acceleration/deceleration fractions remap time without changing
/// the duration. Integrating the piecewise linear speed gives the position.
public struct AnimationTimingCurve: Equatable, Hashable, Sendable {
    public var acceleration = 0.0
    public var deceleration = 0.0

    public func value(at progress: Double) -> Double {
        let t = min(max(progress, 0), 1)
        let a = min(max(acceleration, 0), 1)
        let d = min(max(deceleration, 0), 1 - a)
        let rate = 1 / (1 - (a + d) / 2)
        if a > 0, t < a { return rate * t * t / (2 * a) }
        if d > 0, t > 1 - d { return 1 - rate * pow(1 - t, 2) / (2 * d) }
        return rate * (t - a / 2)
    }
}

/// Scale percentages are measured against the original layout, independently
/// on each axis. A later scale replaces the earlier held value.
public struct AnimationScale: Equatable, Hashable, Sendable {
    public var from = CGSize(width: 1, height: 1)
    public var to = CGSize(width: 1.5, height: 1.5)

    public func value(at progress: Double) -> CGSize {
        CGSize(width: from.width + (to.width - from.width) * progress,
               height: from.height + (to.height - from.height) * progress)
    }
}

/// A motion path, as `p:animMotion` writes it: moves and lines and curves
/// in fractions of the slide, from where the shape sits.
public struct MotionPath: Equatable, Hashable, Sendable {
    /// The path as written, such as `M 0 0 L 0.25 0.1 E`.
    public static let line = MotionPath(path: "M 0 0 L 0.2 0 E")

    public func onSlide(frame: CGRect, size: CGSize) -> [CGPoint] {
        guard size.width > 0, size.height > 0 else { return [] }
        let origin = usesSlideOrigin ? CGPoint.zero : CGPoint(x: frame.midX / size.width, y: frame.midY / size.height)
        return points.map { CGPoint(x: $0.x + origin.x, y: $0.y + origin.y) }
    }

    public mutating func setPoints(_ points: [CGPoint]) {
        guard (2...4096).contains(points.count), points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return }
        path = points.enumerated().map { index, point in
            "\(index == 0 ? "M" : "L") \(point.x) \(point.y)"
        }.joined(separator: " ") + " E"
    }

    public var path: String
    /// Layout paths are offsets from the original object center. Parent
    /// paths give centers measured from the slide's upper-left corner.
    public var usesSlideOrigin = false
    public var isAdditive = false
    public var alignsToPath = false

    public struct Node: Sendable, Equatable {
        public var point: CGPoint
        public fileprivate(set) var kind: String
        public fileprivate(set) var closes = false
        public var isControl: Bool { kind == "1" || kind == "2" }

        public init(lineTo point: CGPoint) {
            self.point = point
            kind = "L"
        }

        fileprivate init(_ kind: String, _ point: CGPoint) {
            self.kind = kind
            self.point = point
        }
    }

    public var nodes: [Node] {
        var tokens = path.replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace)[...]
        var result: [Node] = []
        var current = CGPoint.zero
        var start = CGPoint.zero
        var command = "M"
        func number() -> CGFloat? {
            guard let token = tokens.popFirst(), let value = Double(token), value.isFinite else { return nil }
            return CGFloat(value)
        }
        func point(_ relative: Bool) -> CGPoint? {
            guard let x = number(), let y = number() else { return nil }
            let p = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
            return p.x.isFinite && p.y.isFinite ? p : nil
        }
        while let token = tokens.first {
            guard result.count <= 12288 else { return [] }
            if token.first?.isLetter == true {
                command = String(token)
                tokens.removeFirst()
            }
            let relative = command.first?.isLowercase ?? false
            switch command.uppercased() {
            case "M", "L":
                guard let next = point(relative) else { return [] }
                if command.uppercased() == "M" { start = next } else if result.isEmpty { return [] }
                result.append(Node(command.uppercased(), next))
                current = next
                command = relative ? "l" : "L"
            case "C", "Q":
                guard !result.isEmpty, let first = point(relative), let second = point(relative) else { return [] }
                if command.uppercased() == "C" {
                    guard let end = point(relative) else { return [] }
                    result += [Node("1", first), Node("2", second), Node("C", end)]
                    current = end
                } else {
                    func handle(_ p: CGPoint) -> CGPoint {
                        CGPoint(x: p.x / 3 + first.x * (2.0 / 3), y: p.y / 3 + first.y * (2.0 / 3))
                    }
                    result += [Node("1", handle(current)), Node("2", handle(second)), Node("C", second)]
                    current = second
                }
            case "Z":
                guard !result.isEmpty, result.last?.closes != true else { return [] }
                result[result.count - 1].closes = true
                current = start
                command = ""
            case "E": return result
            default: return []
            }
        }
        return result
    }

    public func nodes(frame: CGRect, size: CGSize) -> [Node] {
        guard size.width > 0, size.height > 0 else { return [] }
        var result = nodes
        if !usesSlideOrigin {
            for index in result.indices {
                result[index].point.x += frame.midX / size.width
                result[index].point.y += frame.midY / size.height
            }
        }
        return result
    }

    public static func outline(_ nodes: [Node]) -> CGPath {
        let path = CGMutablePath()
        for (i, node) in nodes.enumerated() {
            switch node.kind {
            case "M": path.move(to: node.point)
            case "L": path.addLine(to: node.point)
            case "C" where i >= 2: path.addCurve(to: node.point, control1: nodes[i - 2].point, control2: nodes[i - 1].point)
            default: continue
            }
            if node.closes { path.closeSubpath() }
        }
        return path
    }

    public mutating func edit(_ nodes: [Node], removing index: Int? = nil, curved: Bool? = nil, slideOrigin: CGPoint? = nil) {
        var edited = nodes
        if let index, edited.indices.contains(index) {
            switch edited[index].kind {
            case "1", "2":
                let first = edited[index].kind == "1" ? index : index - 1
                guard first >= 0, first + 2 < edited.count else { return }
                edited[first + 2].kind = "L"
                edited.removeSubrange(first...first + 1)
            case "M":
                guard index + 1 < edited.count, edited[index + 1].kind != "M" else { return }
                edited.remove(at: index)
                if edited[index].kind == "1" { edited.removeSubrange(index...index + 1) }
                edited[index].kind = "M"
            default:
                let first = edited[index].kind == "C" ? index - 2 : index
                guard first > 0 else { return }
                if edited[index].closes { edited[first - 1].closes = true }
                edited.removeSubrange(first...index)
            }
        }
        if let curved {
            var result: [Node] = []
            var start = CGPoint.zero
            var from = CGPoint.zero
            for var node in edited {
                if node.kind == "M" { start = node.point }
                if !curved && node.isControl { continue }
                if !curved && node.kind == "C" { node.kind = "L" }
                if curved && node.kind == "L" {
                    let dx = node.point.x - from.x, dy = node.point.y - from.y
                    result.append(Node("1", CGPoint(x: from.x + dx / 3 + dy / 4, y: from.y + dy / 3 - dx / 4)))
                    result.append(Node("2", CGPoint(x: node.point.x - dx / 3 + dy / 4, y: node.point.y - dy / 3 - dx / 4)))
                    node.kind = "C"
                }
                result.append(node)
                from = node.closes ? start : node.point
            }
            edited = result
        }
        guard (2...12288).contains(edited.count), edited.first?.kind == "M",
              edited.lazy.filter({ !$0.isControl }).prefix(4097).count <= 4096 else { return }
        if let slideOrigin, !usesSlideOrigin {
            for i in edited.indices {
                edited[i].point.x -= slideOrigin.x
                edited[i].point.y -= slideOrigin.y
            }
        }
        var tokens = [String]()
        for (i, node) in edited.enumerated() {
            guard node.point.x.isFinite, node.point.y.isFinite else { return }
            switch node.kind {
            case "1":
                guard i > 0, i + 2 < edited.count, edited[i + 1].kind == "2", edited[i + 2].kind == "C" else { return }
                tokens.append("C")
            case "2", "C": break
            default: tokens.append(node.kind)
            }
            tokens += [String(Double(node.point.x)), String(Double(node.point.y))]
            if node.closes { tokens.append("Z") }
        }
        path = tokens.joined(separator: " ") + " E"
    }

    struct Track {
        struct Segment {
            let start: CGPoint
            let end: CGPoint
            let distance: CGFloat
            let heading: Double
            let turn: Double
        }

        var first: CGPoint?
        var segments: [Segment] = []

        static func turn(from: Double, to: Double) -> Double {
            let delta = (to - from).truncatingRemainder(dividingBy: 360)
            return delta > 180 ? delta - 360 : delta < -180 ? delta + 360 : delta
        }

        func position(_ progress: Double) -> (point: CGPoint, degrees: Double) {
            guard let length = segments.last?.distance, length.isFinite else { return (first ?? .zero, 0) }
            let target = CGFloat(min(max(progress, 0), 1)) * length
            var low = 0, high = segments.count - 1
            while low < high {
                let mid = (low + high) / 2
                if segments[mid].distance < target { low = mid + 1 } else { high = mid }
            }
            let segment = segments[low]
            let before = low == 0 ? 0 : segments[low - 1].distance
            let t = (target - before) / (segment.distance - before)
            let point = CGPoint(x: segment.start.x + (segment.end.x - segment.start.x) * t,
                                y: segment.start.y + (segment.end.y - segment.start.y) * t)
            return (point, segment.heading + Double(t) * segment.turn)
        }
    }

    func track(size: CGSize) -> Track {
        var result = Track()
        var start = CGPoint.zero, current = CGPoint.zero
        var a = CGPoint.zero, b = CGPoint.zero
        func angle(_ vector: CGPoint) -> Double? {
            guard alignsToPath, vector != .zero else { return nil }
            return Double(atan2(vector.y * size.height, vector.x * size.width)) * 180 / .pi
        }
        func append(_ point: CGPoint, from: CGPoint = .zero, to: CGPoint = .zero) {
            let delta = CGPoint(x: point.x - current.x, y: point.y - current.y)
            let distance = result.segments.last?.distance ?? 0
            let end = distance + hypot(delta.x * size.width, delta.y * size.height)
            if end.isFinite && end > distance {
                let heading = angle(from) ?? angle(delta) ?? 0
                let turn = Track.turn(from: heading, to: angle(to) ?? heading)
                result.segments.append(.init(start: current, end: point, distance: end, heading: heading, turn: turn))
            }
            current = point
        }
        for node in nodes {
            switch node.kind {
            case "M":
                if result.first == nil { result.first = node.point }
                start = node.point
                current = start
            case "1": a = node.point
            case "2": b = node.point
            case "C":
                let from = current
                var tangent = CGPoint(x: a.x - from.x, y: a.y - from.y)
                for step in 1...32 {
                    let t = CGFloat(step) / 32
                    let u = 1 - t
                    func value(_ p: CGFloat, _ q: CGFloat, _ r: CGFloat, _ s: CGFloat) -> CGFloat {
                        u * u * u * p + 3 * u * u * t * q + 3 * u * t * t * r + t * t * t * s
                    }
                    func derivative(_ p: CGFloat, _ q: CGFloat, _ r: CGFloat, _ s: CGFloat) -> CGFloat {
                        u * u * (q - p) + 2 * u * t * (r - q) + t * t * (s - r)
                    }
                    let point = CGPoint(x: value(from.x, a.x, b.x, node.point.x), y: value(from.y, a.y, b.y, node.point.y))
                    let next = CGPoint(x: derivative(from.x, a.x, b.x, node.point.x), y: derivative(from.y, a.y, b.y, node.point.y))
                    append(point, from: tangent, to: next)
                    tangent = next
                }
            default: append(node.point)
            }
            if node.closes { append(start) }
        }
        return result
    }

    public var points: [CGPoint] {
        let track = track(size: CGSize(width: 1, height: 1))
        guard let first = track.first else { return [] }
        var points = [first]
        for segment in track.segments {
            if segment.start != points.last { points.append(segment.start) }
            points.append(segment.end)
        }
        return points
    }

    public func offset(at progress: Double, size: CGSize = CGSize(width: 1, height: 1)) -> CGPoint {
        track(size: size).position(progress).point
    }
}

/// How an animation leaves a shape at one moment, for drawing.
public struct AnimatedAppearance: Equatable, Hashable, Sendable {
    /// The part of a shape a wipe has revealed: a fraction of it, from one edge.
    public struct Reveal: Equatable, Hashable, Sendable {
        public var edge: ShapeAnimation.Direction
        public var fraction: Double
    }

    public struct Mask: Equatable, Hashable, Sendable {
        public var filter: AnimationFilter
        public var progress: Double
    }

    public var colors: [AnimationColorChange.Target: [AnimationColorChange.Value]] = [:]
    public var hiddenText: Range<Int>?
    public var mask: Mask?
    public var opacity = 1.0
    /// Points the shape has moved.
    public var offset = CGSize.zero
    public var scale = 1.0
    public var axisScale = CGSize(width: 1, height: 1)
    /// Degrees clockwise, on top of the shape's own.
    public var rotation = 0.0
    public var reveal: Reveal?

    public static let hidden = AnimatedAppearance(opacity: 0)

    public var isIdentity: Bool { self == AnimatedAppearance() }
}

/// Every animated shape's look at one moment of a slideshow.
public struct AnimationFrame: Equatable, Hashable, Sendable {
    var revealed: Set<Int> = []
    /// By `cNvPr id`.
    public var shapes: [Int: AnimatedAppearance] = [:]
    /// Each built paragraph's appearance, by `cNvPr id` then paragraph.
    public var paragraphs: [Int: [Int: AnimatedAppearance]] = [:]
    public var cells: [Int: [TableCellPosition: AnimatedAppearance]] = [:]
}

/// When a slide's animations run: grouped into steps a tap starts, each
/// effect placed in seconds from the start of its step.
public struct AnimationTimeline: Sendable {
    public struct Entry: Sendable {
        public var animation: ShapeAnimation
        public var start: Double
        public var end: Double { start + animation.activeDuration }
    }

    public private(set) var steps: [[Entry]] = []
    /// Whether the first step runs as the slide appears, rather than on a tap.
    public private(set) var startsAutomatically = false
    private let animations: [ShapeAnimation]

    public init(animations: [ShapeAnimation]) {
        self.animations = animations
        var subgroupStart = 0.0
        for animation in animations {
            if steps.isEmpty || animation.trigger == .onClick {
                if steps.isEmpty { startsAutomatically = animation.trigger != .onClick }
                steps.append([])
                subgroupStart = 0
            }
            if animation.trigger == .afterPrevious, let last = steps.indices.last {
                subgroupStart = steps[last].map(\.end).max() ?? 0
            }
            steps[steps.count - 1].append(Entry(animation: animation, start: subgroupStart + animation.delay))
        }
    }

    /// Taps the slide's animations wait for.
    public var tapCount: Int { steps.count - (startsAutomatically ? 1 : 0) }

    /// Steps that have begun as the slide appears.
    public var initiallyBegun: Int { startsAutomatically ? 1 : 0 }

    public func duration(ofStep index: Int) -> Double {
        guard steps.indices.contains(index) else { return 0 }
        return steps[index].map(\.end).max() ?? 0
    }

    /// The step a tap starts on each animation, from one, or `nil` for those
    /// that start with the slide.
    public func tapNumber(of id: ShapeAnimation.ID) -> Int? {
        guard let step = steps.firstIndex(where: { $0.contains { $0.animation.id == id } }) else { return nil }
        return startsAutomatically ? (step == 0 ? nil : step) : step + 1
    }

    /// The look of every animated shape once `begun` steps have started, the
    /// last of them `elapsed` seconds ago. `shapes` places fly-ins off the slide.
    public func frame(begun: Int, elapsed: Double, shapes: [SlideShape], slideSize: CGSize,
                      triggered: [Int: [ShapeAnimation]] = [:], clicks: [Int: (count: Int, elapsed: Double)] = [:]) -> AnimationFrame {
        let shapes = Slide.animationTargets(in: shapes)
        var effects = animations
        var progress: [ShapeAnimation.ID: Double] = [:]
        var ordered: [ShapeAnimation] = []
        func collect(_ steps: [[Entry]], _ begun: Int, _ elapsed: Double) {
            for (index, step) in steps.enumerated() where index < begun {
                // XML order need not be chronological: effects sharing a trigger
                // can have arbitrary delays. Ties retain the file's order.
                for (_, entry) in step.enumerated().sorted(by: {
                    $0.element.start == $1.element.start ? $0.offset < $1.offset : $0.element.start < $1.element.start
                }) {
                    if index < begun - 1 {
                        progress[entry.animation.id] = entry.animation.progress(elapsed: entry.animation.activeDuration, finished: true)
                    } else if elapsed >= entry.start {
                        progress[entry.animation.id] = entry.animation.progress(elapsed: elapsed - entry.start)
                    }
                    if progress[entry.animation.id] != nil { ordered.append(entry.animation) }
                }
            }
        }
        collect(steps, begun, elapsed)
        for id in triggered.keys.sorted() {
            guard let group = triggered[id], shapes.contains(where: { $0.shapeID == id }) else { continue }
            effects += group
            if let click = clicks[id] {
                collect(AnimationTimeline(animations: group).steps, click.count, click.elapsed)
            }
        }

        var frame = AnimationFrame()
        let frames = Dictionary(shapes.map { ($0.shapeID, $0.frame.points) }) { first, _ in first }
        for shapeID in Set(effects.map(\.shapeID)) {
            guard let shapeFrame = frames[shapeID] else { continue }
            let whole = effects.filter { $0.shapeID == shapeID && $0.paragraphs == nil && $0.tableBuild == nil }
            var appearance = whole.first?.category == .entrance ? AnimatedAppearance.hidden : AnimatedAppearance()
            for animation in ordered where animation.shapeID == shapeID && animation.paragraphs == nil && animation.tableBuild == nil {
                guard let value = progress[animation.id] else { continue }
                Self.apply(animation, at: value, to: &appearance, frame: shapeFrame, slideSize: slideSize)
            }
            if !appearance.isIdentity { frame.shapes[shapeID] = appearance }

            let parts = effects.filter { $0.shapeID == shapeID && $0.tableBuild != nil }
            if !parts.isEmpty, case .table(let table) = shapes.first(where: { $0.shapeID == shapeID })?.kind {
                let first = Dictionary(parts.enumerated().compactMap { index, animation in
                    animation.tableBuild.map { ($0, index) }
                }) { original, _ in original }
                var active: [ShapeAnimation.TableBuild: [Int]] = [:]
                for (index, animation) in ordered.enumerated() where animation.shapeID == shapeID {
                    if let part = animation.tableBuild { active[part, default: []].append(index) }
                }
                var appearances: [TableCellPosition: AnimatedAppearance] = [:]
                var cellIndex = 0
                for (r, row) in table.rows.enumerated() {
                    for (c, cell) in row.cells.enumerated() where !cell.isMerged {
                        let targets: [ShapeAnimation.TableBuild] = [.init(.row, index: r), .init(.column, index: c), .init(.cell, index: cellIndex)]
                        cellIndex += 1
                        guard let initial = targets.compactMap({ first[$0] }).min() else { continue }
                        var look = parts[initial].category == .entrance ? AnimatedAppearance.hidden : AnimatedAppearance()
                        for index in targets.flatMap({ active[$0] ?? [] }).sorted() {
                            let animation = ordered[index]
                            guard let value = progress[animation.id] else { continue }
                            Self.apply(animation, at: value, to: &look, frame: shapeFrame, slideSize: slideSize)
                        }
                        if !look.isIdentity { appearances[.init(row: r, column: c)] = look }
                    }
                }
                if !appearances.isEmpty { frame.cells[shapeID] = appearances }
            }
            let built = effects.filter { $0.shapeID == shapeID && $0.paragraphs != nil }
            for paragraph in Set(built.flatMap { Array($0.paragraphs!) }) {
                let covering = built.filter { $0.paragraphs!.contains(paragraph) }
                var appearance = covering.first?.category == .entrance ? AnimatedAppearance.hidden : AnimatedAppearance()
                for animation in ordered where animation.shapeID == shapeID && animation.paragraphs?.contains(paragraph) == true {
                    guard let value = progress[animation.id] else { continue }
                    Self.apply(animation, at: value, to: &appearance, frame: shapeFrame, slideSize: slideSize)
                }
                if !appearance.isIdentity { frame.paragraphs[shapeID, default: [:]][paragraph] = appearance }
            }
            guard whole.contains(where: { $0.textDelivery != nil }) || built.contains(where: { $0.textDelivery != nil }),
                  let body = shapes.first(where: { $0.shapeID == shapeID })?.text else { continue }
            for animation in ordered where animation.shapeID == shapeID {
                guard let delivery = animation.textDelivery, let value = progress[animation.id], value >= 0, value < 1 else { continue }
                let parts = animation.textParts(body)
                let count = parts.reduce(0) { $0 + $1.ends.count }
                let fraction = animation.timingCurve?.value(at: value) ?? value
                guard count > 0, fraction.isFinite else { continue }
                let played = Int(min(1, max(0, fraction)) * Double(count))
                let cut = delivery.backwards ? count - played : played
                let hidePrefix = (animation.category == .exit) != delivery.backwards
                var offset = 0
                for part in parts {
                    guard let length = part.ends.last else { continue }
                    let n = max(0, min(part.ends.count, cut - offset))
                    offset += part.ends.count
                    let position = n == 0 ? 0 : part.ends[n - 1]
                    let hidden = hidePrefix ? 0..<position : position..<length
                    guard !hidden.isEmpty else { continue }
                    var look = frame.paragraphs[shapeID]?[part.index] ?? AnimatedAppearance()
                    if hidden.count == length { look.opacity = 0 } else { look.hiddenText = hidden }
                    frame.paragraphs[shapeID, default: [:]][part.index] = look
                }
            }
        }
        return frame
    }

    /// The look of every animated shape `elapsed` seconds into playing the
    /// whole slide through, each step starting as the last settles, as the
    /// editor previews it.
    public func playingThrough(at elapsed: Double, shapes: [SlideShape], slideSize: CGSize) -> AnimationFrame {
        var remaining = elapsed
        for index in steps.indices {
            let length = duration(ofStep: index) + Self.pauseBetweenSteps
            if remaining < length || index == steps.count - 1 {
                return frame(begun: index + 1, elapsed: remaining, shapes: shapes, slideSize: slideSize)
            }
            remaining -= length
        }
        return frame(begun: 0, elapsed: 0, shapes: shapes, slideSize: slideSize)
    }

    /// How long playing the slide through takes.
    public var playingThroughDuration: Double {
        steps.indices.map { duration(ofStep: $0) }.reduce(0, +) + Double(max(steps.count - 1, 0)) * Self.pauseBetweenSteps
    }

    public static let pauseBetweenSteps = 0.4

    // MARK: - Effects

    private static func applyBuild(_ animation: ShapeAnimation, visible: Double, frame: CGRect,
                                   slideSize: CGSize, to appearance: inout AnimatedAppearance) {
        switch animation.effect {
        case .twirl:
            if animation.rotationBehavior == nil { appearance.rotation += 360 * (1 - visible) }
            appearance.scale *= visible
            appearance.opacity *= visible
        case .compress:
            if frame.width > 0 { appearance.axisScale.width *= 1 + 0.3 * slideSize.width / frame.width * (1 - visible) }
            appearance.opacity *= visible
        case .pop:
            appearance.scale *= ShapeAnimation.Effect.popScale(visible)
            if visible == 0 { appearance.opacity = 0 }
        default: break
        }
    }

    private static func apply(
        _ animation: ShapeAnimation, at progress: Double, to appearance: inout AnimatedAppearance,
        frame: CGRect, slideSize: CGSize
    ) {
        let progress = animation.timingCurve?.value(at: progress) ?? progress
        let eased = animation.timingCurve == nil ? 1 - pow(1 - progress, 3) : progress
        switch animation.category {
        case .entrance:
            appearance.opacity = 1
            appearance.reveal = nil
            appearance.mask = nil
            if animation.textDelivery != nil { return }
            switch animation.effect {
            case .appear: break
            case .filter(let filter, _, _):
                if progress < 1 { appearance.mask = .init(filter: filter, progress: progress) }
            case .fly(let direction):
                let start = offscreen(direction, frame: frame, slideSize: slideSize)
                appearance.offset.width += start.width * (1 - eased)
                appearance.offset.height += start.height * (1 - eased)
            case .wipe(let direction):
                if progress < 1 { appearance.reveal = .init(edge: direction, fraction: progress) }
            case .twirl, .compress, .pop:
                applyBuild(animation, visible: progress, frame: frame, slideSize: slideSize, to: &appearance)
            case .zoom:
                appearance.scale *= eased
                appearance.opacity = progress
            case .bounce:
                appearance.offset.height -= max(0, frame.maxY) * Bounce.height(progress)
            case .float:
                appearance.offset.height += slideSize.height * 0.1 * (1 - eased)
                appearance.opacity = progress
            default:
                appearance.opacity = progress
            }
        case .exit:
            if progress >= 1 {
                appearance.opacity = 0
                return
            }
            if animation.textDelivery != nil { return }
            switch animation.effect {
            case .appear: break
            case .filter(let filter, _, _):
                appearance.mask = .init(filter: filter, progress: 1 - progress)
            case .fly(let direction):
                let end = offscreen(direction, frame: frame, slideSize: slideSize)
                let accelerated = animation.timingCurve == nil ? pow(progress, 3) : progress
                appearance.offset.width += end.width * accelerated
                appearance.offset.height += end.height * accelerated
            case .wipe(let direction):
                appearance.reveal = .init(edge: direction.opposite, fraction: 1 - progress)
            case .twirl, .compress, .pop:
                applyBuild(animation, visible: 1 - progress, frame: frame, slideSize: slideSize, to: &appearance)
            case .zoom:
                appearance.scale *= 1 - (animation.timingCurve == nil ? pow(progress, 3) : progress)
                appearance.opacity *= 1 - progress
            case .bounce:
                appearance.offset.height -= max(0, frame.maxY) * Bounce.height(1 - progress)
            case .float:
                appearance.offset.height -= slideSize.height * 0.1 * (animation.timingCurve == nil ? pow(progress, 3) : progress)
                appearance.opacity *= 1 - progress
            default:
                appearance.opacity *= 1 - progress
            }
        case .emphasis:
            if let scaling = animation.scaling {
                appearance.axisScale = scaling.value(at: progress)
            } else { switch animation.effect {
            case .flip:
                appearance.axisScale.width *= ShapeAnimation.Effect.flipWidth(progress)
            case .bounce:
                appearance.offset.height -= frame.height * Bounce.height(progress, emphasis: true)
            case .blink:
                let keys = animation.blinkKeys.isEmpty ? ShapeAnimation.defaultBlink : animation.blinkKeys
                if keys.last(where: { Double($0.time) <= progress * 100_000 })?.visible == false { appearance.opacity = 0 }
            case .pulse: appearance.scale *= 1 + 0.05 * sin(.pi * progress)
            case .spin: if animation.rotationBehavior == nil { appearance.rotation += 360 * eased }
            case .growShrink: appearance.axisScale = (animation.scaling ?? AnimationScale()).value(at: progress)
            case .shake:
                appearance.offset.width += frame.width * EmphasisMotion.shake(progress)
            case .swing:
                let pose = EmphasisMotion.swing(progress)
                appearance.rotation += pose.degrees
                appearance.offset.width += frame.height * pose.x
                appearance.offset.height += frame.height * pose.y
            case .teeter: appearance.rotation += Teeter.angle(at: progress)
            default: break
            }
            }
        case .motionPath:
            guard case .path(let path) = animation.effect else { return }
            let position = path.track(size: slideSize).position(progress)
            let point = position.point
            appearance.rotation += position.degrees
            let offset = CGSize(
                width: point.x * slideSize.width - (path.usesSlideOrigin ? frame.midX : 0),
                height: point.y * slideSize.height - (path.usesSlideOrigin ? frame.midY : 0)
            )
            if path.isAdditive {
                appearance.offset.width += offset.width
                appearance.offset.height += offset.height
            } else {
                appearance.offset = offset
            }
        case .other:
            break
        }
        if let opacity = animation.opacity { appearance.opacity = min(max(opacity.value(at: progress, base: appearance.opacity), 0), 1) }
        if let rotation = animation.rotationBehavior { appearance.rotation = rotation.value(at: progress, base: appearance.rotation) }
        if let color = animation.colorChange { appearance.colors[color.target, default: []].append(.init(change: color, progress: progress)) }
    }

    /// How far a shape moves to sit just off the slide past `edge`.
    private static func offscreen(_ edge: ShapeAnimation.Direction, frame: CGRect, slideSize: CGSize) -> CGSize {
        let x = edge.horizontal.map { $0 == .left ? -frame.maxX : slideSize.width - frame.minX }
        let y = edge.vertical.map { $0 == .top ? -frame.maxY : slideSize.height - frame.minY }
        return CGSize(width: x ?? 0, height: y ?? 0)
    }
}

enum EmphasisMotion {
    static func shake(_ progress: Double) -> Double {
        0.12 * (1 - progress) * sin(8 * .pi * progress)
    }

    static func swing(_ progress: Double) -> (degrees: Double, x: Double, y: Double) {
        let angle = 20 * (1 - progress) * sin(4 * .pi * progress)
        let radians = angle * .pi / 180
        return (angle, -sin(radians) / 2, (cos(radians) - 1) / 2)
    }
}

enum Bounce {
    static func height(_ time: Double, emphasis: Bool = false) -> Double {
        let t = min(1, max(0, time))
        if emphasis {
            if t < 0.6 { return 5 * t * (0.6 - t) }
            if t < 0.9 { return 5 * (t - 0.6) * (0.9 - t) }
            return 5 * (t - 0.9) * (1 - t)
        }
        if t < 0.4 { return 1 - 6.25 * t * t }
        if t < 0.72 { return 6.25 * (t - 0.4) * (0.72 - t) }
        if t < 0.9 { return 6.25 * (t - 0.72) * (0.9 - t) }
        return 6.25 * (t - 0.9) * (1 - t)
    }
}

/// The rocking a teeter makes: turns, in degrees, each over a share of the
/// effect's time, ending where it began.
public enum Teeter {
    public static let swings: [(share: Double, degrees: Double)] = [
        (0.1, 4), (0.2, -8), (0.2, 8), (0.2, -8), (0.2, 8), (0.1, -4),
    ]

    public static func angle(at progress: Double) -> Double {
        var angle = 0.0
        var start = 0.0
        for swing in swings {
            let local = (progress - start) / swing.share
            if local <= 0 { break }
            angle += swing.degrees * min(local, 1)
            start += swing.share
        }
        return angle
    }
}
