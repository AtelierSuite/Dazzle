import Foundation

/// A slide's builds as PowerPoint animations.
///
/// Keynote keeps a build per object and a list of chunks, in playing order,
/// each naming its build. A build delivered by paragraph has a chunk per
/// paragraph. A chunk starts on a tap, or by itself after a delay; In, Out
/// and Action builds become entrance, exit and emphasis effects, each the
/// nearest of Dazzle's.
///
/// A movie plays as its slide appears, unless it starts on a tap, which
/// Keynote keeps as a Start Movie build; either way it plays with
/// PowerPoint's play command.
public struct KeynoteBuilds {
    public let archive: KeynoteArchive

    /// The animations; whether any build was lost, its object not brought
    /// across; and whether any had no counterpart, so plays as the nearest.
    /// `media` are the movies brought across as media, which play.
    public func animations(
        _ slide: KeynoteArchive.Object, shapeIDs: [UInt64: Int], media: Set<UInt64> = []
    ) -> (animations: [ShapeAnimation], chunks: [UUID: UInt64], lost: Bool, approximated: Bool) {
        var chunks: [UUID: UInt64] = [:]
        var animations: [ShapeAnimation] = []
        var startedByBuild: Set<UInt64> = []
        var lost = false
        var approximated = false
        var partsBuilt: [UInt64: Int] = [:]
        for chunkID in slide.message.references(43) {
            let previousCount = animations.count
            defer {
                if animations.count > previousCount, let last = animations.last { chunks[last.id] = chunkID }
            }
            guard let chunk = archive[chunkID]?.message, let buildID = chunk.reference(1),
                  let build = archive[buildID]?.message else { continue }
            let attributes = build.message(4)?.message(18)
            guard let shapeID = build.reference(1).flatMap({ shapeIDs[$0] }) else {
                lost = true
                continue
            }
            let type = attributes?.string(1), name = attributes?.string(2)
            let trigger: ShapeAnimation.Trigger = chunk.bool(5) != true ? .onClick :
                (build.message(4)?.has(7) == true && build.message(4)?.has(6) != true ? .withPrevious : .afterPrevious)
            if name?.lowercased().contains("movie") == true {
                if let target = build.reference(1), media.contains(target), let command = Self.movieCommand(name) {
                    if command == .play { startedByBuild.insert(target) }
                    animations.append(.controllingMedia(command, shapeID: shapeID, trigger: trigger, delay: chunk.float(3) ?? 0))
                } else {
                    approximated = true
                }
                continue
            }
            let category: ShapeAnimation.Category, effect: ShapeAnimation.Effect
            if let path = Self.motionPath(build.message(4)) {
                category = .motionPath
                effect = .path(path)
            } else if let match = Self.effect(type: type, name: name) {
                category = match.0
                let direction: ShapeAnimation.Direction? = switch attributes?.int(4) {
                case 11: .right
                case 12: .left
                case 13: .bottom
                case 14: .top
                case 21: .bottomRight
                case 22: .bottomLeft
                case 23: .topRight
                case 24: .topLeft
                default: nil
                }
                effect = direction.map { match.1.with($0) } ?? match.1
            } else {
                (category, effect) = Self.nearestEffect(type: type)
                approximated = true
            }
            var paragraphs: ClosedRange<Int>?
            let delivery = (build.string(2) ?? "").lowercased().filter(\.isLetter)
            let unit: ShapeAnimation.TableBuild.Unit? = switch delivery {
            case "byrow", "byrows", "rowbyrow": .row
            case "bycolumn", "bycolumns", "columnbycolumn": .column
            case "bycell", "bycells", "cellbycell": .cell
            default: nil
            }
            var tableBuild: ShapeAnimation.TableBuild?
            if delivery.contains("paragraph") || unit != nil {
                let implicit = partsBuilt[buildID, default: 0]
                let index = chunk.int(2).flatMap { (0...100_000).contains($0) ? $0 : nil } ?? implicit
                partsBuilt[buildID] = max(implicit, index + 1)
                if let unit, let target = build.reference(1), archive[target]?.type == KeynoteType.table {
                    tableBuild = .init(unit, index: index)
                } else if unit == nil {
                    paragraphs = index...index
                } else {
                    approximated = true
                }
            }
            var animation = ShapeAnimation(
                shapeID: shapeID, paragraphs: paragraphs, category: category, effect: effect,
                trigger: trigger, duration: chunk.float(4) ?? attributes?.float(3), delay: chunk.float(3) ?? 0
            )
            animation.tableBuild = tableBuild
            if let name = name?.lowercased(), name.contains("typewriter") || name.contains("keyboard") {
                let delivery = build.message(4)?.int(20) ?? 0
                let order = build.message(4)?.int(21) ?? 0
                if delivery != 1 {
                    animation.textDelivery = .init(delivery == 2 ? .word : .character, backwards: order == 2)
                    if animation.duration == 0 { animation.duration = 1 }
                }
                if delivery > 3 || order > 2 { approximated = true }
            }
            if let properties = build.message(4) {
                if let count = properties.int(24), count > 1 {
                    if category == .emphasis, effect.supportsKeynoteRepeat, count <= 10_000 {
                        animation.duration /= Double(count)
                        animation.repetition = AnimationRepetition(count: Double(count))
                    } else {
                        approximated = true
                    }
                }
                if let curve = properties.int(13) {
                    if (0...3).contains(curve) { animation.curveIndex = curve } else { approximated = true }
                }
                if effect == .spin, let value = properties.float(9), abs(value) <= 35_000 {
                    let clockwise = properties.int(10) != 32
                    animation.rotationBehavior = AnimationScalar(by: clockwise ? value : -value)
                }
                if effect == .growShrink, let value = properties.float(11), (0...1000).contains(value) {
                    animation.scaling = AnimationScale(to: CGSize(width: value, height: value))
                }
                if effect == .transparency, let value = properties.float(12), (0...1).contains(value) {
                    animation.opacity = AnimationScalar(to: value)
                }
            }
            animations.append(animation)
        }
        // Older documents say a movie starts by itself; newer ones leave it
        // to a build if it does not.
        let automatic = media.filter { movie in
            !startedByBuild.contains(movie) && archive[movie]?.message.bool(8) != false
        }.compactMap { shapeIDs[$0] }.sorted()
        let plays = automatic.enumerated().map { index, shapeID in
            ShapeAnimation.playingMedia(shapeID: shapeID, trigger: index == 0 ? .afterPrevious : .withPrevious)
        }
        return (plays + animations, chunks, lost, approximated)
    }

    static func motionPath(_ properties: ProtoMessage?) -> MotionPath? {
        guard let source = properties?.message(22),
              let size = (source.message(5) ?? source.message(8))?.message(2),
              let width = size.float(1), let height = size.float(2),
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let dx = source.bool(1) == true ? -width : width
        let dy = source.bool(2) == true ? -height : height
        var tokens: [String] = []
        func point(_ data: ProtoMessage?) -> String? {
            guard let x = data?.float(1), let y = data?.float(2), (x / dx).isFinite, (y / dy).isFinite else { return nil }
            return String(x / dx) + " " + String(y / dy)
        }
        if let elements = source.message(5)?.message(3)?.messages(1) {
            guard elements.count <= 8192 else { return nil }
            for element in elements {
                let points = element.messages(2)
                switch (element.int(1), points.count) {
                case (1, 1): tokens.append("M")
                case (2, 1): tokens.append("L")
                case (3, 2): tokens.append("Q")
                case (4, 3): tokens.append("C")
                case (5, 0): tokens.append("Z")
                default: return nil
                }
                for item in points {
                    guard let p = point(item) else { return nil }
                    tokens.append(p)
                }
            }
        } else if let editable = source.message(8) {
            var count = 0
            for part in editable.messages(1) {
                let nodes = part.messages(1)
                count += nodes.count
                guard count <= 4096, let first = nodes.first, let start = point(first.message(2)) else { return nil }
                tokens += ["M", start]
                var previous = first
                var last = start
                let closed = part.bool(2) == true
                for node in nodes.dropFirst() + (closed ? [first] : []) {
                    guard let end = point(node.message(2)) else { return nil }
                    let a = point(previous.message(3)) ?? last
                    let b = point(node.message(1)) ?? end
                    if a == last && b == end { tokens += ["L", end] }
                    else { tokens += ["C", a, b, end] }
                    previous = node
                    last = end
                }
                if closed { tokens.append("Z") }
            }
        } else { return nil }
        var path = MotionPath(path: tokens.joined(separator: " ") + " E")
        let nodes = path.nodes
        guard nodes.count >= 2, nodes.first?.kind == "M" else { return nil }
        if tokens.contains("Q") { path.edit(nodes) }
        path.alignsToPath = properties?.bool(37) == true
        return path
    }

    public static func startsMovie(_ name: String?) -> Bool {
        movieCommand(name) == .play
    }

    static func movieCommand(_ name: String?) -> ShapeAnimation.MediaCommand? {
        guard let name = name?.lowercased(), name.contains("movie") else { return nil }
        if name.contains("pause") { return .pause }
        if name.contains("stop") { return .stop }
        if name.contains("start") || name.contains("play") || name.contains("resume") { return .play }
        return nil
    }

    /// Keynote's build type and effect name as a category and effect.
    ///
    /// Keynote names its effects like `apple:dissolve` or
    /// `apple:action-rotation`, so they are matched by the words in them.
    public static func effect(type: String?, name: String?) -> (ShapeAnimation.Category, ShapeAnimation.Effect)? {
        let name = (name ?? "").lowercased()
        switch type?.lowercased() {
        case "in", "out":
            let entering = type?.lowercased() == "in"
            let category: ShapeAnimation.Category = entering ? .entrance : .exit
            let effect: ShapeAnimation.Effect? = if name.contains("appear") {
                .appear
            } else if name.contains("dissolve") || name.contains("fade") || name.contains("opacity") {
                .fade
            } else if name.contains("drift") || name.contains("float") || name.contains("rise") {
                .float
            } else if name.contains("drop") || name.contains("fall") || name.contains("anvil") {
                // Things that drop in from above, or fall away below.
                .fly(entering ? .top : .bottom)
            } else if name.contains("bounce") {
                .bounce
            } else if ["move", "fly", "skid", "slide", "push", "clothesline"].contains(where: name.contains) {
                .fly(.bottom)
            } else if name.contains("blind") {
                filter("blinds(horizontal)", id: 3, subtype: 10)
            } else if name.contains("iris") || name.contains("circle") {
                filter("circle(out)", id: 6, subtype: 32)
            } else if name.contains("grid") || name.contains("checker") {
                filter("checkerboard(across)", id: 5, subtype: 10)
            } else if ["sparkle", "shimmer", "confetti", "crumble", "blast", "shatter", "flame"].contains(where: name.contains) {
                // Effects that break the object up, or build it from specks.
                filter("dissolve", id: 9, subtype: 0)
            } else if name.contains("typewriter") || name.contains("keyboard") {
                .appear
            } else if name.contains("wipe")
                        || name.contains("line-draw") || name.contains("reveal") {
                .wipe(.left)
            } else if name.contains("twirl") || name.contains("spin") {
                .twirl
            } else if name.contains("compress") || name.contains("squeeze") {
                .compress
            } else if name.contains("pop") {
                .pop
            } else if ["zoom", "scale", "orbital", "blur"].contains(where: name.contains) {
                .zoom
            } else {
                nil
            }
            return effect.map { (category, $0) }
        case "action":
            let effect: ShapeAnimation.Effect? = if name.contains("flip") {
                .flip
            } else if name.contains("rotat") || name.contains("spin") {
                .spin
            } else if name.contains("blink") {
                .blink
            } else if name.contains("pulse") || name.contains("pop") {
                .pulse
            } else if name.contains("bounce") {
                .bounce
            } else if name.contains("shake") {
                .shake
            } else if name.contains("swing") {
                .swing
            } else if name.contains("jiggle") {
                .teeter
            } else if name.contains("opacity") || name.contains("alpha") {
                .transparency
            } else if name.contains("scale") {
                .growShrink
            } else {
                nil
            }
            return effect.map { (.emphasis, $0) }
        default:
            return nil
        }
    }

    /// What a build with no counterpart plays as: a dissolve for an In or
    /// Out build, a pulse for an Action, and an In build when the type is
    /// unknown.
    public static func nearestEffect(type: String?) -> (ShapeAnimation.Category, ShapeAnimation.Effect) {
        switch type?.lowercased() {
        case "out": (.exit, .fade)
        case "action": (.emphasis, .pulse)
        default: (.entrance, .fade)
        }
    }

    /// One of the filter effects PowerPoint calls by `presetID`.
    private static func filter(_ name: String, id: Int, subtype: Int) -> ShapeAnimation.Effect? {
        AnimationFilter(name).map { .filter($0, id: id, subtype: subtype) }
    }
}
