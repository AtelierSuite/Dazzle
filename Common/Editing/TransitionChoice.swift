import DazzleEngine
import Foundation

/// A transition as the pickers offer it: an effect by name, on its usual settings.
struct TransitionChoice: Hashable, Identifiable, Sendable {
    let id: String

    private static let basic = [
        "fade", "fadeBlack", "push", "wipe", "cover", "uncover", "split", "zoom", "dissolve", "blinds", "checkerboard",
        "revealBlack", "flythroughOut", "flythroughBounce", "flythroughOutBounce", "warpOut",
        "circle", "diamond", "plus", "bars", "wedge", "wheel", "comb", "flash", "morph", "morphWord", "morphCharacter", "random", "prismInverted",
    ]
    private static let patterns = [
        "dissolve": "dissolve", "blinds": "blinds(horizontal)", "checkerboard": "checkerboard(across)",
        "circle": "circle(out)", "diamond": "diamond(out)", "plus": "plus(out)", "bars": "randombar(horizontal)",
        "wedge": "wedge", "wheel": "wheel(4)",
    ]
    private static let sharedLabels = [
        "fade": "Fade", "wipe": "Wipe", "split": "Split", "zoom": "Zoom", "dissolve": "Dissolve", "blinds": "Blinds",
        "checkerboard": "Checkerboard", "circle": "Circle", "diamond": "Diamond", "plus": "Plus", "bars": "RandomBars",
        "wedge": "Wedge", "wheel": "Wheel",
    ]

    static let all = (basic + SlideTransition.Preset.Kind.allCases.map(\.rawValue)).map(TransitionChoice.init(id:))
    static let directions: [SlideTransition.Direction] = [.left, .right, .up, .down]

    private init(id: String) {
        self.id = id
    }

    init?(named name: String?) {
        guard let choice = Self.all.first(where: { $0.id == name }) else { return nil }
        self = choice
    }

    /// The choice that makes `transition`, or `nil` for one the pickers don't list.
    init?(_ transition: SlideTransition) {
        let name: String? = switch transition.effect {
        case .cut(throughBlack: true), .fade(throughBlack: true): "fadeBlack"
        case .fade: "fade"
        case .flash: "flash"
        case .push: "push"
        case .wipe: "wipe"
        case .cover: "cover"
        case .uncover: "uncover"
        case .split: "split"
        case .zoom, .newsflash: "zoom"
        case .comb: "comb"
        case .pattern(let filter): Self.patterns.first { $0.value.hasPrefix(filter.kind) }?.key
        case .morph: transition.morphOption == .word ? "morphWord" : transition.morphOption == .character ? "morphCharacter" : "morph"
        case .random: "random"
        case .preset(let preset):
            switch preset.kind {
            case .prism where preset.isReversed: "prismInverted"
            case .reveal where preset.throughBlack: "revealBlack"
            case .warp where preset.isReversed: "warpOut"
            case .flythrough where preset.hasBounce: preset.isReversed ? "flythroughOutBounce" : "flythroughBounce"
            case .flythrough where preset.isReversed: "flythroughOut"
            default: preset.kind.rawValue
            }
        case .cut, .zoomObject: nil
        }
        self.init(named: name)
    }

    var availableDirections: [SlideTransition.Direction] {
        switch id {
        case "push", "wipe", "cover", "uncover", "prism", "prismInverted", "pan", "vortex", "glitter", "flip": Self.directions
        case "reveal", "revealBlack", "switch", "gallery", "conveyor", "ferris": [.left, .right]
        default: []
        }
    }

    var hasDirection: Bool { !availableDirections.isEmpty }

    func transition(direction: SlideTransition.Direction = .left, duration: Double? = nil) -> SlideTransition {
        let direction = availableDirections.contains(direction) ? direction : .left
        let effect: SlideTransition.Effect = switch id {
        case "fade": .fade(throughBlack: false)
        case "fadeBlack": .fade(throughBlack: true)
        case "flash": .flash
        case "push": .push(direction)
        case "wipe": .wipe(direction)
        case "cover": .cover(direction)
        case "uncover": .uncover(direction)
        case "split": .split(vertical: true, outward: true)
        case "zoom": .zoom(outward: false)
        case "comb": .comb(vertical: false)
        case "morph", "morphWord", "morphCharacter": .morph
        case "random": .random
        case "revealBlack": .preset(.init(.reveal, direction: direction, throughBlack: true))
        case "flythroughBounce", "flythroughOutBounce", "flythroughOut":
            .preset(.init(.flythrough, isReversed: id != "flythroughBounce", hasBounce: id != "flythroughOut"))
        case "warpOut": .preset(.init(.warp, isReversed: true))
        case "prismInverted": .preset(.init(.prism, direction: direction, isReversed: true))
        default:
            if let filter = Self.patterns[id].flatMap(AnimationFilter.init) {
                .pattern(filter)
            } else {
                .preset(SlideTransition.Preset(SlideTransition.Preset.Kind(rawValue: id) ?? .vortex, direction: hasDirection ? direction : nil))
            }
        }
        let option: SlideTransition.MorphOption = id == "morphWord" ? .word : id == "morphCharacter" ? .character : .object
        return SlideTransition(effect: effect, duration: duration, morphOption: option)
    }

    var label: String {
        if id == "morphWord" || id == "morphCharacter" {
            let unit = id == "morphWord" ? String(localized: "Animation.Word") : String(localized: "Animation.Character")
            return "\(String(localized: "Transition.Effect.Morph")) · \(unit)"
        }
        let key = Self.sharedLabels[id].map { "Animation.Effect." + $0 } ?? "Transition.Effect." + id.prefix(1).uppercased() + id.dropFirst()
        return String(localized: String.LocalizationValue(key))
    }
}

extension Slide {
    /// The transition the pickers show: `nil` for a slide that is cut to.
    var shownTransition: SlideTransition? { transition.flatMap { $0.isAnimated ? $0 : nil } }
}

extension SlideTransition {
    var canMirror: Bool {
        guard case .preset(let preset) = effect else { return false }
        return preset.kind.isPresetTransition
    }

    var mirroredHorizontally: Bool {
        get { if case .preset(let preset) = effect { return canMirror && preset.isReversed }; return false }
        set {
            guard case .preset(var preset) = effect, canMirror else { return }
            preset.isReversed = newValue
            effect = .preset(preset)
        }
    }

    var mirroredVertically: Bool {
        get { if case .preset(let preset) = effect { return canMirror && preset.isMirroredVertically }; return false }
        set {
            guard case .preset(var preset) = effect, canMirror else { return }
            preset.isMirroredVertically = newValue
            effect = .preset(preset)
        }
    }

    /// The way a pushed, wiped, covered or uncovered slide travels.
    var travelDirection: Direction? {
        switch effect {
        case .push(let direction), .wipe(let direction), .cover(let direction), .uncover(let direction): direction
        case .preset(let preset) where TransitionChoice(self)?.hasDirection == true: preset.direction ?? .left
        default: nil
        }
    }
}

extension SlideTransition.Direction {
    var label: String {
        switch self {
        case .left: String(localized: "Animation.Direction.Left")
        case .right: String(localized: "Animation.Direction.Right")
        case .up: String(localized: "Transition.Direction.Up")
        case .down: String(localized: "Transition.Direction.Down")
        default: rawValue
        }
    }
}
