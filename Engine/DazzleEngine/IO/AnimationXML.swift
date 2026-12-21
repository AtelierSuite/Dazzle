#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// Reads a slide's animations from its `p:timing`, and writes them back.
///
/// PowerPoint keeps the animations a slide plays as it is clicked through in
/// its main sequence: a group per click, in each a group per run of effects
/// that start together, and in those the effects. Everything else in the
/// timing — effects a shape's click sets off, the nodes that play media — is
/// left as it was, but for whatever pointed at a shape that is gone.
public enum AnimationXML {
    // MARK: - Reading

    /// The effects in a slide's main sequence, in the order they play.
    public static func animations(in timing: XMLElement) -> [ShapeAnimation] {
        sequence(in: timing).animations
    }

    /// The effects in a slide's main sequence, in the order they play, and
    /// the steps between them that aren't effects on a shape.
    public static func sequence(in timing: XMLElement) -> (animations: [ShapeAnimation], opaqueSteps: [OpaqueAnimationStep]) {
        guard let sequence = mainSequence(in: timing) else { return ([], []) }
        return readGroups(sequence)
    }

    static func triggered(in timing: XMLElement) -> ([Int: [ShapeAnimation]], [Int: [OpaqueAnimationStep]]) {
        var steps: [Int: [OpaqueAnimationStep]] = [:]
        var result: [Int: [ShapeAnimation]] = [:]
        for sequence in timing.firstDescendant(atPath: "tnLst/par/cTn/childTnLst")?.children(named: "seq") ?? [] {
            guard let node = sequence.firstChild(named: "cTn"), node.attribute("nodeType") == "interactiveSeq",
                  let condition = node.firstChild(named: "stCondLst")?.children(named: "cond").first(where: { $0.attribute("evt") == "onClick" }),
                  let id = targets(of: condition).first else { continue }
            let parsed = readGroups(sequence)
            if !parsed.opaqueSteps.isEmpty { steps[id, default: []] += parsed.opaqueSteps }
            guard !parsed.animations.isEmpty else { continue }
            var entries = parsed.animations
            for index in entries.indices { entries[index].clickShapeID = id }
            entries[0].trigger = .onClick
            result[id, default: []] += entries
        }
        return (result, steps)
    }

    private static func readGroups(_ sequence: XMLElement) -> (animations: [ShapeAnimation], opaqueSteps: [OpaqueAnimationStep]) {
        guard let groups = sequence.firstDescendant(atPath: "cTn/childTnLst")?.children(named: "par") else { return ([], []) }
        var result: [ShapeAnimation] = []
        var opaque: [OpaqueAnimationStep] = []
        for (groupIndex, group) in groups.enumerated() {
            let groupNode = group.firstChild(named: "cTn")
            // The first group starts with the slide when it waits on the sequence beginning, not a click.
            let startsWithSlide = groupIndex == 0 && (groupNode?.firstChild(named: "stCondLst")?.children(named: "cond")
                .contains { $0.attribute("evt") == "onBegin" } ?? false)
            let runs = groupNode?.firstChild(named: "childTnLst")?.children(named: "par") ?? []
            for (runIndex, run) in runs.enumerated() {
                let effects = run.firstDescendant(atPath: "cTn/childTnLst")?.children(named: "par") ?? []
                for (effectIndex, effect) in effects.enumerated() {
                    let trigger: ShapeAnimation.Trigger = if effectIndex > 0 {
                        .withPrevious
                    } else if runIndex > 0 {
                        .afterPrevious
                    } else if startsWithSlide {
                        // Either way it starts with the slide; the file says which it was chosen as.
                        effect.firstChild(named: "cTn")?.attribute("nodeType") == "afterEffect" ? .afterPrevious : .withPrevious
                    } else {
                        .onClick
                    }
                    if let animation = animation(from: effect, trigger: trigger) {
                        result.append(animation)
                    } else if let source = XMLLite.serialize(effect) {
                        let node = effect.firstChild(named: "cTn")
                        opaque.append(OpaqueAnimationStep(
                            source: source, trigger: trigger, delay: milliseconds(node.flatMap(delay(of:))) ?? 0,
                            duration: node.map(duration(of:)) ?? 0, follows: result.map(\.id)
                        ))
                    }
                }
            }
        }
        return (result, opaque)
    }

    private static func animation(from par: XMLElement, trigger: ShapeAnimation.Trigger) -> ShapeAnimation? {
        guard let node = par.firstChild(named: "cTn"),
              let target = firstElement(named: "spTgt", in: node),
              let shapeID = target.attribute("spid").flatMap(Int.init) else { return nil }
        var paragraphs: ClosedRange<Int>?
        if let range = target.firstDescendant(atPath: "txEl/pRg"),
           let start = range.attribute("st").flatMap(Int.init), let end = range.attribute("end").flatMap(Int.init) {
            paragraphs = min(start, end)...max(start, end)
        }
        let category = ShapeAnimation.Category(presetClass: node.attribute("presetClass"))
        let presetID = node.attribute("presetID").flatMap(Int.init) ?? 0
        let subtype = node.attribute("presetSubtype").flatMap(Int.init) ?? 0
        var effect = Self.effect(category: category, presetID: presetID, subtype: subtype)
        if presetID == 0, category == .emphasis {
            if node.attribute("flip") == "1" { effect = .flip }
            if node.attribute("shake") == "1" { effect = .shake }
            if node.attribute("swing") == "1" { effect = .swing }
        }
        if presetID == 0, category == .entrance || category == .exit, node.attribute("pop") == "1" { effect = .pop }
        if category == .motionPath, let motion = firstElement(named: "animMotion", in: node),
           let path = motion.attribute("path") {
            effect = .path(MotionPath(path: path, usesSlideOrigin: motion.attribute("origin") != "layout",
                                      isAdditive: motion.firstChild(named: "cBhvr")?.attribute("additive") == "sum"))
        }
        if case .preset = effect, let filter = firstElement(named: "animEffect", in: node)?.attribute("filter") {
            if let transition = AnimationFilter(filter) {
                effect = .filter(transition, id: presetID, subtype: subtype)
            } else {
                let directions: [String: ShapeAnimation.Effect] = [
                    "slide(fromTop)": .fly(.top), "slide(fromBottom)": .fly(.bottom),
                    "slide(fromLeft)": .fly(.left), "slide(fromRight)": .fly(.right),
                    "wipe(up)": .wipe(.bottom), "wipe(down)": .wipe(.top),
                    "wipe(left)": .wipe(.right), "wipe(right)": .wipe(.left),
                ]
                effect = directions[filter] ?? effect
            }
        }
        var scaling: AnimationScale?
        if category == .emphasis, let scale = firstElement(named: "animScale", in: node) {
            func value(_ name: String) -> CGSize? {
                guard let point = scale.firstChild(named: name),
                      let x = point.attribute("x").flatMap(Double.init),
                      let y = point.attribute("y").flatMap(Double.init) else { return nil }
                return CGSize(width: x / 100_000, height: y / 100_000)
            }
            scaling = AnimationScale(from: value("from") ?? CGSize(width: 1, height: 1),
                                     to: value("to") ?? value("by") ?? CGSize(width: 1.5, height: 1.5))
        }
        let pulse = effect == .pulse ? pulseTiming(in: node) : nil
        if pulse != nil { scaling = nil }
        let timingCurve: AnimationTimingCurve? = if node.attribute("accel") != nil || node.attribute("decel") != nil {
            AnimationTimingCurve(acceleration: (node.attribute("accel").flatMap(Double.init) ?? 0) / 100_000,
                                 deceleration: (node.attribute("decel").flatMap(Double.init) ?? 0) / 100_000)
        } else { nil }
        let behaviourTiming = firstElement(named: "cTn", in: node) {
            $0.attribute("repeatCount") != nil || $0.attribute("autoRev") != nil || $0.attribute("repeatDur") != nil
        }
        let repeatNode = [node, behaviourTiming === pulse ? nil : behaviourTiming].compactMap { $0 }.first {
            $0.attribute("repeatCount") != nil || $0.attribute("autoRev") != nil || $0.attribute("repeatDur") != nil
        }
        let repetition = repeatNode.map {
            AnimationRepetition(count: $0.attribute("repeatCount") == "indefinite" ? nil : (milliseconds($0.attribute("repeatCount")) ?? 1),
                                autoReverses: ["1", "true"].contains($0.attribute("autoRev") ?? ""),
                                repeatDuration: milliseconds($0.attribute("repeatDur")))
        }
        func scalar(_ element: XMLElement) -> AnimationScalar? {
            func number(_ name: String) -> Double? {
                let raw = element.attribute(name) ?? element.firstChild(named: name)?.children.first?.attribute("val")
                guard let raw, let n = Double(raw), n.isFinite else { return nil }
                return n
            }
            let keys = element.firstChild(named: "tavLst")?.children(named: "tav").compactMap { key -> AnimationScalar.Keyframe? in
                guard let time = key.attribute("tm").flatMap(Double.init),
                      let value = key.firstChild(named: "val")?.children.first?.attribute("val").flatMap(Double.init),
                      time.isFinite, value.isFinite else { return nil }
                return .init(time: time / 100_000, value: value)
            } ?? []
            let value = AnimationScalar(from: number("from"), to: number("to"), by: number("by"), keyframes: keys,
                                        isDiscrete: element.attribute("calcmode") == "discrete")
            return value.from != nil || value.to != nil || value.by != nil || !keys.isEmpty ? value : nil
        }
        let opacityNode = firstElement(named: "anim", in: node) {
            $0.firstDescendant(atPath: "cBhvr/attrNameLst/attrName")?.text == "style.opacity"
        }
        let opacity = opacityNode.flatMap(scalar)
        if category == .emphasis, effect == .preset(id: 9, subtype: 0), let to = opacity?.to,
           (0...1).contains(to), opacity == AnimationScalar(to: to) { effect = .transparency }
        var rotation: AnimationScalar?
        if effect != .teeter, effect != .swing, let rotate = firstElement(named: "animRot", in: node), var value = scalar(rotate) {
            value.from = value.from.map { $0 / 60_000 }; value.to = value.to.map { $0 / 60_000 }; value.by = value.by.map { $0 / 60_000 }
            let twirl = category == .entrance ? AnimationScalar(from: 360, to: 0) : AnimationScalar(from: 0, to: 360)
            if effect != .twirl || value != twirl { rotation = value }
        }
        var colorChange: AnimationColorChange?
        if let color = firstElement(named: "animClr", in: node),
           let to = color.firstChild(named: "to")?.children.first.flatMap(DrawingColor.init(element:)) {
            let attribute = color.firstDescendant(atPath: "cBhvr/attrNameLst/attrName")?.text ?? ""
            let target: AnimationColorChange.Target? = switch attribute {
            case "fillcolor", "fill.color": .fill
            case "stroke.color": .stroke
            case "style.color": .text
            default: nil
            }
            if let target {
                colorChange = AnimationColorChange(target: target,
                    from: color.firstChild(named: "from")?.children.first.flatMap(DrawingColor.init(element:)), to: to,
                    usesHSL: color.attribute("clrSpc") == "hsl", clockwise: color.attribute("dir") != "ccw")
            }
        }
        var animation = ShapeAnimation(
            shapeID: shapeID, paragraphs: paragraphs, category: category, effect: effect, trigger: trigger,
            duration: duration(of: node) * (pulse == nil ? 1 : 2), delay: milliseconds(delay(of: node)) ?? 0,
            source: XMLLite.serialize(par), scaling: scaling, timingCurve: timingCurve, repetition: repetition,
            opacity: opacity, rotationBehavior: rotation, colorChange: colorChange
        )
        if effect == .blink, let visibility = firstElement(named: "anim", in: node, where: {
            $0.firstDescendant(atPath: "cBhvr/attrNameLst/attrName")?.text == "style.visibility"
        }), let values = visibility.firstChild(named: "tavLst")?.children(named: "tav") {
            let keys = values.compactMap { key -> ShapeAnimation.VisibilityKey? in
                guard let time = key.attribute("tm").flatMap(Int.init), (0...100_000).contains(time),
                      let value = key.firstDescendant(atPath: "val/strVal")?.attribute("val"),
                      value == "hidden" || value == "visible" else { return nil }
                return .init(time: time, visible: value == "visible")
            }
            if keys.count == values.count, keys != ShapeAnimation.defaultBlink,
               keys.first?.time == 0, zip(keys, keys.dropFirst()).allSatisfy({ $0.time < $1.time }) {
                animation.blinkKeys = keys
            }
        }
        let legacy = node.firstChild(named: "extLst")?.children(named: "ext") ?? []
        if case .path(var path) = effect, node.attribute("alignToPath") == "1" || legacy.contains(where: {
            $0.attribute("uri") == "{09E274B3-FF33-45EA-BEA6-1A417ABBAE21}" && $0.firstChild(named: "alignToPath") != nil
        }) {
            path.alignsToPath = true
            animation.effect = .path(path)
            animation.rotationBehavior = nil
        }
        if category == .emphasis, presetID == 0, node.attribute("bounce") == "1" { animation.effect = .bounce }
        let part = legacy.first { $0.attribute("uri") == "{FA4601D0-5C07-4AC9-94AE-50D7FC7F7104}" }?.firstChild(named: "tableBuild")
        if let unit = ShapeAnimation.TableBuild.Unit(rawValue: node.attribute("tableUnit") ?? part?.attribute("unit") ?? ""),
           let index = Int(node.attribute("tableIndex") ?? part?.attribute("index") ?? ""),
           (0...100_000).contains(index), paragraphs == nil {
            animation.tableBuild = .init(unit, index: index)
        }
        if let iterate = node.firstChild(named: "iterate"),
           let unit = ShapeAnimation.TextDelivery.Unit(rawValue: iterate.attribute("type") ?? "") {
            let absolute = milliseconds(iterate.firstChild(named: "tmAbs")?.attribute("val"))
            let percent = Double(iterate.firstChild(named: "tmPct")?.attribute("val") ?? "") ?? 0
            let interval = absolute ?? max(animation.duration, 0.001) * percent / 100_000
            if interval.isFinite && interval >= 0 {
                animation.textDelivery = .init(unit, backwards: ["1", "true"].contains(iterate.attribute("backwards")), interval: interval)
            }
        }
        if category == .other("mediacall"), let cmd = firstElement(named: "cmd", in: node)?.attribute("cmd") {
            if cmd.hasPrefix("playFrom("), cmd.hasSuffix(")"),
               let position = Double(cmd.dropFirst(9).dropLast()), (0...2_000_000).contains(position) {
                animation.mediaCommand = .play
                animation.mediaPosition = position
            } else {
                animation.mediaCommand = ShapeAnimation.MediaCommand(rawValue: cmd)
            }
        }
        return animation
    }

    private static func effect(category: ShapeAnimation.Category, presetID: Int, subtype: Int) -> ShapeAnimation.Effect {
        let direction = ShapeAnimation.Direction(rawValue: subtype) ?? .bottom
        switch (category, presetID) {
        case (.entrance, 1), (.exit, 1): return .appear
        case (.entrance, 2), (.exit, 2): return .fly(direction)
        case (.entrance, 10), (.exit, 10): return .fade
        case (.entrance, 22), (.exit, 22): return .wipe(direction.vertical ?? direction)
        case (.entrance, 26), (.exit, 26): return .bounce
        case (.entrance, 42), (.exit, 42): return .float
        case (.entrance, 49), (.exit, 49): return .twirl
        case (.entrance, 50), (.exit, 50): return .compress
        case (.entrance, 53), (.exit, 53): return .zoom
        case (.emphasis, 6): return .growShrink
        case (.emphasis, 8): return .spin
        case (.emphasis, 26): return .pulse
        case (.emphasis, 32): return .teeter
        case (.emphasis, 35): return .blink
        default: return .preset(id: presetID, subtype: subtype)
        }
    }

    private static func pulseTiming(in node: XMLElement) -> XMLElement? {
        guard let scale = firstElement(named: "animScale", in: node),
              let timing = scale.firstDescendant(atPath: "cBhvr/cTn"),
              ["1", "true"].contains(timing.attribute("autoRev") ?? ""),
              timing.attribute("repeatCount") == nil, timing.attribute("repeatDur") == nil,
              scale.firstChild(named: "from") == nil, scale.firstChild(named: "to") == nil,
              let by = scale.firstChild(named: "by"), by.attribute("x") == "105000", by.attribute("y") == "105000"
        else { return nil }
        return timing
    }

    /// How long an effect runs, in seconds: until its last behaviour ends.
    private static func duration(of node: XMLElement) -> Double {
        var end = 0.0
        func visit(_ element: XMLElement) {
            if element.name == "cBhvr", let timing = element.firstChild(named: "cTn") {
                let length = milliseconds(timing.attribute("dur")) ?? 0
                end = max(end, (milliseconds(delay(of: timing)) ?? 0) + length)
            }
            element.children.forEach(visit)
        }
        visit(node)
        // A behaviour a millisecond long, such as becoming visible, is instant.
        return end < 0.01 ? 0 : end
    }

    private static func delay(of node: XMLElement) -> String? {
        node.firstChild(named: "stCondLst")?.children(named: "cond").first { $0.attribute("evt") == nil }?.attribute("delay")
    }

    /// A time attribute in seconds; `nil` for one that never comes, such as `indefinite`.
    private static func milliseconds(_ value: String?) -> Double? {
        value.flatMap(Double.init).map { $0 / 1_000 }
    }

    private static func mainSequence(in timing: XMLElement) -> XMLElement? {
        firstElement(named: "seq", in: timing) { $0.firstChild(named: "cTn")?.attribute("nodeType") == "mainSeq" }
    }

    static func firstElement(
        named name: String, in element: XMLElement, where matches: (XMLElement) -> Bool = { _ in true }
    ) -> XMLElement? {
        for child in element.children {
            if child.name == name, matches(child) { return child }
            if let found = firstElement(named: name, in: child, where: matches) { return found }
        }
        return nil
    }

    // MARK: - Writing

    /// Puts `animations` in the slide's main sequence, with the steps Dazzle
    /// doesn't model where they were, making a timing for it if there is none
    /// and removing one left with nothing to do. Effects on shapes no longer
    /// on the slide are left out, and so is anything else in the timing that
    /// pointed at one.
    public static func write(
        _ animations: [ShapeAnimation], opaqueSteps: [OpaqueAnimationStep] = [], triggered: [Int: [ShapeAnimation]] = [:],
        triggeredSteps: [Int: [OpaqueAnimationStep]] = [:], changedTriggers: Set<Int> = [], shapes: [SlideShape],
        slideSize: CGSize = CGSize(width: 960, height: 540), into root: XMLElement
    ) {
        let shapeIDs = Set(shapes.flatMap(\.flattened).map(\.shapeID))
        // Shapes Dazzle reads without their id, such as ink, are still in the tree.
        let present = shapeIDs.union(allShapeIDs(in: root.firstChild(named: "cSld") ?? root))
        let animations = animations.filter { shapeIDs.contains($0.shapeID) }.map { $0.timedText(for: shapes, writing: true) }
        func survives(_ step: OpaqueAnimationStep) -> Bool {
            XMLLite.fragment(step.source, namespaces: OOXML.namespaces).map { targets(of: $0).isSubset(of: present) } ?? false
        }
        let sequence = merged(animations, opaqueSteps.filter(survives))
        var timing = root.firstChild(named: "timing")
        if timing == nil {
            guard !sequence.entries.isEmpty || !triggered.isEmpty, let created = XMLLite.fragment(Self.emptyTiming, namespaces: OOXML.namespaces) else { return }
            // After the slide's transition; before its extensions.
            let after = root.children.lastIndex { ["cSld", "clrMapOvr", "transition", "AlternateContent"].contains($0.name) }
            root.insertChild(created, at: (after ?? 0) + 1)
            timing = created
        }
        guard let timing, let rootList = timing.firstDescendant(atPath: "tnLst/par/cTn/childTnLst") else { return }

        var nextID = (allNodeIDs(in: timing).max() ?? 2) + 1
        for id in changedTriggers {
            for child in rootList.children(named: "seq") {
                guard let node = child.firstChild(named: "cTn"), node.attribute("nodeType") == "interactiveSeq",
                      let start = node.firstChild(named: "stCondLst"),
                      start.children(named: "cond").contains(where: { $0.attribute("evt") == "onClick" && targets(of: $0) == [id] }),
                      !readGroups(child).animations.isEmpty else { continue }
                rootList.removeChild(child)
            }
        }

        // Whatever else the timing does, it cannot do to a shape that is gone.
        for child in rootList.children where !isMainSequence(child) && !prune(child, keeping: present) {
            rootList.removeChild(child)
        }

        let existing = rootList.children.first(where: isMainSequence)
        if sequence.entries.isEmpty {
            if let existing { rootList.removeChild(existing) }
        } else {
            let sequenceElement = existing ?? {
                let created = XMLLite.fragment(sequenceXML(id: nextID), namespaces: OOXML.namespaces)
                nextID += 1
                if let created { rootList.insertChild(created, at: 0) }
                return created
            }()
            if let sequenceElement, let node = sequenceElement.firstChild(named: "cTn") {
                let sequenceID = node.attribute("id") ?? "2"
                node.firstChild(named: "childTnLst").map(node.removeChild)
                let groups = groupsXML(sequence.entries, asRead: sequence.opaqueIDs, sequenceID: sequenceID, slideSize: slideSize, nextID: &nextID)
                if let list = XMLLite.fragment("<p:childTnLst>\(groups)</p:childTnLst>", namespaces: OOXML.namespaces) {
                    let after = node.children.lastIndex { ["stCondLst", "endCondLst", "endSync", "iterate"].contains($0.name) }
                    node.insertChild(list, at: (after ?? -1) + 1)
                }
            }
        }

        for id in changedTriggers.sorted() {
            guard present.contains(id) else { continue }
            let effects = triggered[id]?.filter { present.contains($0.shapeID) }.map { $0.timedText(for: shapes, writing: true) } ?? []
            var mixed = merged(effects, triggeredSteps[id]?.filter(survives) ?? [])
            guard !mixed.entries.isEmpty else { continue }
            mixed.entries[0].trigger = .onClick
            let seq = take(&nextID)
            let groups = groupsXML(mixed.entries, asRead: mixed.opaqueIDs, sequenceID: String(seq), slideSize: slideSize, nextID: &nextID, interactive: true)
            let click = "<p:cond evt=\"onClick\" delay=\"0\"><p:tgtEl><p:spTgt spid=\"\(id)\"/></p:tgtEl></p:cond>"
            let xml = """
            <p:seq concurrent="1" nextAc="seek"><p:cTn id="\(seq)" restart="whenNotActive" fill="hold" evtFilter="cancelBubble" nodeType="interactiveSeq">\
            <p:stCondLst>\(click)</p:stCondLst><p:endSync evt="end" delay="0"><p:rtn val="all"/></p:endSync>\
            <p:childTnLst>\(groups)</p:childTnLst></p:cTn><p:nextCondLst>\(click)</p:nextCondLst></p:seq>
            """
            if let child = XMLLite.fragment(xml, namespaces: OOXML.namespaces) {
                rootList.insertChild(child, at: rootList.children.count)
            }
        }
        if rootList.children.isEmpty {
            root.removeChild(timing)
            return
        }
        writeBuilds(for: animations + triggered.keys.sorted().flatMap { triggered[$0] ?? [] }, shapes: shapes, into: timing)
    }

    /// The effects with the steps Dazzle doesn't model put back among them,
    /// each after the nearest effect it followed that is still there, as
    /// stand-ins written as read.
    static func merged(
        _ animations: [ShapeAnimation], _ steps: [OpaqueAnimationStep]
    ) -> (entries: [ShapeAnimation], opaqueIDs: Set<ShapeAnimation.ID>) {
        let ids = Set(animations.map(\.id))
        var following: [ShapeAnimation.ID?: [ShapeAnimation]] = [:]
        var opaqueIDs: Set<ShapeAnimation.ID> = []
        for step in steps {
            let standIn = ShapeAnimation(
                id: step.playbackID, shapeID: 0, category: .other(""), effect: .preset(id: 0, subtype: 0), trigger: step.trigger,
                duration: step.duration, delay: step.delay, source: step.source
            )
            opaqueIDs.insert(standIn.id)
            following[step.follows.last(where: ids.contains), default: []].append(standIn)
        }
        var entries = following[nil] ?? []
        for animation in animations {
            entries.append(animation)
            entries += following[animation.id] ?? []
        }
        return (entries, opaqueIDs)
    }

    /// Whether to keep a part of the timing other than the main sequence. A
    /// shape's own sequence loses the effects on shapes that are gone, and
    /// goes once its shape or every effect is gone; anything else goes if it
    /// names a shape that is gone.
    private static func prune(_ element: XMLElement, keeping present: Set<Int>) -> Bool {
        guard element.name == "seq", let node = element.firstChild(named: "cTn"),
              node.attribute("nodeType") == "interactiveSeq", let groups = node.firstChild(named: "childTnLst") else {
            return targets(of: element).isSubset(of: present)
        }
        let triggers = [node.firstChild(named: "stCondLst"), element.firstChild(named: "nextCondLst"),
                        element.firstChild(named: "prevCondLst")].compactMap { $0 }
        guard triggers.allSatisfy({ targets(of: $0).isSubset(of: present) }) else { return false }
        for group in groups.children(named: "par") {
            let runs = group.firstDescendant(atPath: "cTn/childTnLst")
            for run in runs?.children(named: "par") ?? [] {
                let effects = run.firstDescendant(atPath: "cTn/childTnLst")
                for effect in effects?.children(named: "par") ?? [] where !targets(of: effect).isSubset(of: present) {
                    effects?.removeChild(effect)
                }
                if effects?.children.isEmpty ?? true { runs?.removeChild(run) }
            }
            if runs?.children.isEmpty ?? true { groups.removeChild(group) }
        }
        return !groups.children.isEmpty && targets(of: element).isSubset(of: present)
    }

    /// The effects, grouped by the click that starts them and the runs
    /// that start together, as PowerPoint nests them.
    private static func groupsXML(
        _ animations: [ShapeAnimation], asRead: Set<ShapeAnimation.ID>, sequenceID: String, slideSize: CGSize, nextID: inout Int, interactive: Bool = false
    ) -> String {
        let timeline = AnimationTimeline(animations: animations)
        var xml = ""
        for (stepIndex, step) in timeline.steps.enumerated() {
            var runs: [(start: Double, entries: [AnimationTimeline.Entry])] = []
            for entry in step {
                if runs.isEmpty || entry.animation.trigger == .afterPrevious {
                    runs.append((entry.start - entry.animation.delay, []))
                }
                runs[runs.count - 1].entries.append(entry)
            }
            let startsWithSlide = stepIndex == 0 && timeline.startsAutomatically
            let condition = interactive && stepIndex == 0 ? "<p:cond delay=\"0\"/>" : startsWithSlide
                ? "<p:cond delay=\"indefinite\"/><p:cond evt=\"onBegin\" delay=\"0\"><p:tn val=\"\(sequenceID)\"/></p:cond>"
                : "<p:cond delay=\"indefinite\"/>"
            xml += "<p:par><p:cTn id=\"\(take(&nextID))\" fill=\"hold\"><p:stCondLst>\(condition)</p:stCondLst><p:childTnLst>"
            for run in runs {
                xml += "<p:par><p:cTn id=\"\(take(&nextID))\" fill=\"hold\"><p:stCondLst><p:cond delay=\"\(ms(run.start))\"/></p:stCondLst><p:childTnLst>"
                for entry in run.entries {
                    let animation = entry.animation
                    xml += effectXML(animation, nodeType: nodeType(of: animation), asRead: asRead.contains(animation.id), slideSize: slideSize, nextID: &nextID)
                }
                xml += "</p:childTnLst></p:cTn></p:par>"
            }
            xml += "</p:childTnLst></p:cTn></p:par>"
        }
        return xml
    }

    private static func nodeType(of animation: ShapeAnimation) -> String {
        switch animation.trigger {
        case .onClick: "clickEffect"
        case .withPrevious: "withEffect"
        case .afterPrevious: "afterEffect"
        }
    }

    /// One effect's `p:par`: as read, retimed, if it has not changed; made
    /// anew if it has. A step Dazzle doesn't model is written just as read.
    private static func effectXML(_ animation: ShapeAnimation, nodeType: String, asRead: Bool = false, slideSize: CGSize, nextID: inout Int) -> String {
        if asRead, let source = animation.source, let par = XMLLite.fragment(source, namespaces: OOXML.namespaces),
           let xml = XMLLite.serialize(par, inheritedNamespaces: OOXML.namespaces) {
            return xml
        }
        if let source = animation.source, let par = XMLLite.fragment(source, namespaces: OOXML.namespaces),
           let node = par.firstChild(named: "cTn") {
            renumber(par, nextID: &nextID)
            node.setAttribute("nodeType", nodeType)
            if let old = Self.animation(from: par, trigger: animation.trigger) {
                if let value = animation.actionAmount, value != old.actionAmount {
                    switch animation.effect {
                    case .spin:
                        firstElement(named: "animRot", in: node)?.setAttribute("by", String(Int((value * 60_000).rounded())))
                    case .growShrink:
                        if let scale = firstElement(named: "animScale", in: node),
                           let end = scale.firstChild(named: "to") ?? scale.firstChild(named: "by") {
                            for axis in ["x", "y"] { end.setAttribute(axis, String(Int((value * 1000).rounded()))) }
                        }
                    case .transparency:
                        let opacity = firstElement(named: "anim", in: node) {
                            $0.firstDescendant(atPath: "cBhvr/attrNameLst/attrName")?.text == "style.opacity"
                        }
                        opacity?.setAttribute("to", String(value / 100))
                    default: break
                    }
                }
                if old.timingCurve != animation.timingCurve {
                    node.setAttribute("accel", animation.timingCurve.map { String(Int($0.acceleration * 100_000)) })
                    node.setAttribute("decel", animation.timingCurve.map { String(Int($0.deceleration * 100_000)) })
                }
                if old.repetition != animation.repetition {
                    let keys = ["repeatCount", "repeatDur", "autoRev"]
                    let pulse = old.effect == .pulse ? pulseTiming(in: node) : nil
                    func clear(_ element: XMLElement) {
                        if element === pulse { return }
                        if element.name == "cTn" { for key in keys { element.setAttribute(key, nil) } }
                        for child in element.children { clear(child) }
                    }
                    clear(node)
                    if let value = animation.repetition {
                        node.setAttribute("repeatCount", value.count.map(ms) ?? "indefinite")
                        node.setAttribute("autoRev", value.autoReverses ? "1" : "0")
                        node.setAttribute("repeatDur", value.repeatDuration.map(ms))
                    }
                }
            }
            if let condition = node.firstChild(named: "stCondLst")?.children(named: "cond").first(where: { $0.attribute("evt") == nil }) {
                condition.setAttribute("delay", ms(animation.delay))
            }
            if let xml = XMLLite.serialize(par, inheritedNamespaces: OOXML.namespaces) { return xml }
        }
        let category = animation.category
        let id = take(&nextID)
        let behaviours = behavioursXML(animation, slideSize: slideSize, nextID: &nextID)
        let bouncesInPlace = category == .emphasis && animation.effect == .bounce
        let preset = bouncesInPlace ? 0 : animation.effect.presetID
        var metadata = ""
        if case .path(let path) = animation.effect, path.alignsToPath { metadata += " dz:alignToPath=\"1\"" }
        if animation.effect == .pop { metadata += " dz:pop=\"1\"" }
        if animation.effect == .flip { metadata += " dz:flip=\"1\"" }
        if animation.effect == .shake { metadata += " dz:shake=\"1\"" }
        if animation.effect == .swing { metadata += " dz:swing=\"1\"" }
        if bouncesInPlace { metadata += " dz:bounce=\"1\"" }
        if let part = animation.tableBuild {
            metadata += " dz:tableUnit=\"\(part.unit.rawValue)\" dz:tableIndex=\"\(part.index)\""
        }
        if !metadata.isEmpty {
            metadata += """
                 xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
                xmlns:dz="urn:ateliersuite:dazzle:animation" mc:Ignorable="dz" mc:PreserveAttributes="dz:*"
                """
        }
        let iterate = animation.textDelivery.map {
            let interval = min(86_400, max(0, $0.interval ?? 0))
            return "<p:iterate type=\"\($0.unit.rawValue)\" backwards=\"\($0.backwards ? 1 : 0)\"><p:tmAbs val=\"\(ms(interval))\"/></p:iterate>"
        } ?? ""
        let curve = animation.timingCurve.map {
            " accel=\"\(Int(($0.acceleration * 100_000).rounded()))\" decel=\"\(Int(($0.deceleration * 100_000).rounded()))\""
        } ?? ""
        let repeatTiming = animation.repetition.map {
            let count = $0.count.map { ms($0) } ?? "indefinite"
            let duration = $0.repeatDuration.map { " repeatDur=\"\(ms($0))\"" } ?? ""
            return " repeatCount=\"\(count)\" autoRev=\"\($0.autoReverses ? 1 : 0)\"" + duration
        } ?? ""
        return """
            <p:par><p:cTn id="\(id)" presetID="\(preset)" presetClass="\(category.presetClass)" \
            presetSubtype="\(animation.effect.presetSubtype)" fill="hold" grpId="0" \
            nodeType="\(nodeType)"\(curve)\(repeatTiming)\(metadata)><p:stCondLst><p:cond delay="\(ms(animation.delay))"/></p:stCondLst>\
            \(iterate)<p:childTnLst>\(behaviours)</p:childTnLst></p:cTn></p:par>
            """
    }

    /// What the effect does, in the behaviours PowerPoint uses for it.
    private static func behavioursXML(_ animation: ShapeAnimation, slideSize: CGSize, nextID: inout Int) -> String {
        var target = "<p:spTgt spid=\"\(animation.shapeID)\"/>"
        if let paragraphs = animation.paragraphs {
            target = "<p:spTgt spid=\"\(animation.shapeID)\"><p:txEl><p:pRg st=\"\(paragraphs.lowerBound)\" end=\"\(paragraphs.upperBound)\"/></p:txEl></p:spTgt>"
        }
        let duration = max(animation.duration, 0.001)
        let isEntrance = animation.category == .entrance

        func behaviour(_ name: String, attributes: String = "", additive: String = "", dur: Double, delay: Double = 0,
                       extra: String = "", attribute: [String] = [], content: String = "") -> String {
            let condition = delay > 0 ? "<p:stCondLst><p:cond delay=\"\(ms(delay))\"/></p:stCondLst>" : ""
            let names = attribute.isEmpty ? "" : "<p:attrNameLst>" + attribute.map { "<p:attrName>\($0)</p:attrName>" }.joined() + "</p:attrNameLst>"
            let timing = condition.isEmpty
                ? "<p:cTn id=\"\(take(&nextID))\" dur=\"\(ms(dur))\"\(extra)/>"
                : "<p:cTn id=\"\(take(&nextID))\" dur=\"\(ms(dur))\"\(extra)>\(condition)</p:cTn>"
            return "<p:\(name)\(attributes)><p:cBhvr\(additive)>\(timing)<p:tgtEl>\(target)</p:tgtEl>\(names)</p:cBhvr>\(content)</p:\(name)>"
        }
        func visibility(_ value: String, at delay: Double = 0) -> String {
            behaviour("set", dur: 0.001, delay: delay, extra: " fill=\"hold\"", attribute: ["style.visibility"],
                      content: "<p:to><p:strVal val=\"\(value)\"/></p:to>")
        }
        func fade(_ transition: String, filter: String = "fade") -> String {
            behaviour("animEffect", attributes: " transition=\"\(transition)\" filter=\"\(filter)\"", dur: duration)
        }
        func move(_ attribute: String, from: String, to: String) -> String {
            behaviour(
                "anim", attributes: " calcmode=\"lin\" valueType=\"num\"", additive: " additive=\"base\"", dur: duration,
                extra: " fill=\"hold\"", attribute: [attribute],
                content: "<p:tavLst><p:tav tm=\"0\"><p:val><p:strVal val=\"\(from)\"/></p:val></p:tav>"
                    + "<p:tav tm=\"100000\"><p:val><p:strVal val=\"\(to)\"/></p:val></p:tav></p:tavLst>"
            )
        }
        func flight(_ direction: ShapeAnimation.Direction) -> String {
            func axis(_ name: String, _ endpoint: String?) -> String {
                let rest = "#" + name
                return isEntrance ? move(name, from: endpoint ?? rest, to: rest) : move(name, from: rest, to: endpoint ?? rest)
            }
            let x = direction.horizontal.map { $0 == .left ? "0-#ppt_w/2" : "1+#ppt_w/2" }
            let y = direction.vertical.map { $0 == .top ? "0-#ppt_h/2" : "1+#ppt_h/2" }
            return axis("ppt_x", x) + axis("ppt_y", y)
        }
        func wipeFilter(_ direction: ShapeAnimation.Direction) -> String {
            switch direction {
            case .top, .topLeft, .topRight: "wipe(down)"
            case .bottom, .bottomLeft, .bottomRight: "wipe(up)"
            case .left: "wipe(right)"
            case .right: "wipe(left)"
            }
        }
        func size(from: String, to: String) -> String {
            move("ppt_w", from: from, to: to) + move("ppt_h", from: from == "0" ? "0" : "#ppt_h", to: to == "0" ? "0" : "#ppt_h")
        }

        func keyframes(_ attribute: String, value: (Double) -> String) -> String {
            let values = (0...50).map { index in
                let time = Double(animation.category == .exit ? 50 - index : index) / 50
                return "<p:tav tm=\"\(index * 2000)\"><p:val><p:strVal val=\"\(value(time))\"/></p:val></p:tav>"
            }.joined()
            return behaviour("anim", attributes: " calcmode=\"lin\" valueType=\"num\"", additive: " additive=\"base\"",
                             dur: duration, extra: " fill=\"hold\"", attribute: [attribute], content: "<p:tavLst>\(values)</p:tavLst>")
        }
        func build(_ body: String) -> String {
            isEntrance ? visibility("visible") + body : body + visibility("hidden", at: duration - 0.001)
        }
        func turn(fallback: String) -> String {
            func angle(_ degrees: Double) -> Int {
                Int(min(Double(Int32.max), max(Double(Int32.min), (degrees * 60_000).rounded())))
            }
            let attributes = animation.rotationBehavior.map { value in
                let from = value.from.map { " from=\"\(angle($0))\"" } ?? ""
                let to = value.to.map { " to=\"\(angle($0))\"" } ?? ""
                let by = value.by.map { " by=\"\(angle($0))\"" } ?? ""
                return from + to + by
            } ?? fallback
            return behaviour("animRot", attributes: attributes, dur: duration, extra: " fill=\"hold\"", attribute: ["r"])
        }
        func factor(_ n: Double) -> Double { (n * 1_000_000).rounded() / 1_000_000 }

        switch (animation.category, animation.effect) {
        case (.entrance, .twirl), (.exit, .twirl):
            let rotation = isEntrance ? " from=\"21600000\" to=\"0\"" : " from=\"0\" to=\"21600000\""
            let zoom = isEntrance ? size(from: "0", to: "#ppt_w") : size(from: "#ppt_w", to: "0")
            return build(turn(fallback: rotation) + zoom + fade(isEntrance ? "in" : "out"))
        case (.entrance, .compress), (.exit, .compress):
            let width = isEntrance ? move("ppt_w", from: "#ppt_w+.3", to: "#ppt_w") : move("ppt_w", from: "#ppt_w", to: "#ppt_w+.3")
            return build(width + fade(isEntrance ? "in" : "out"))
        case (.entrance, .pop), (.exit, .pop):
            let width = keyframes("ppt_w") { "#ppt_w*\(factor(ShapeAnimation.Effect.popScale(1 - $0)))" }
            let height = keyframes("ppt_h") { "#ppt_h*\(factor(ShapeAnimation.Effect.popScale(1 - $0)))" }
            return build(width + height)
        case (.emphasis, .shake):
            return keyframes("ppt_x") { time in
                let amount = factor(EmphasisMotion.shake(time))
                return amount == 0 ? "#ppt_x" : "#ppt_x\(amount < 0 ? "-" : "+")#ppt_w*\(abs(amount))"
            }
        case (.emphasis, .swing):
            let x = keyframes("ppt_x") { time in
                let amount = factor(EmphasisMotion.swing(time).x)
                return amount == 0 ? "#ppt_x" : "#ppt_x\(amount < 0 ? "-" : "+")#ppt_h*\(abs(amount))"
            }
            let y = keyframes("ppt_y") { time in
                let amount = factor(EmphasisMotion.swing(time).y)
                return amount == 0 ? "#ppt_y" : "#ppt_y-#ppt_h*\(abs(amount))"
            }
            var previous = 0
            let turns = (1...50).map { step in
                let angle = Int((EmphasisMotion.swing(Double(step) / 50).degrees * 60_000).rounded())
                defer { previous = angle }
                return behaviour("animRot", attributes: " by=\"\(angle - previous)\"", additive: " additive=\"sum\"",
                                 dur: duration / 50, delay: duration * Double(step - 1) / 50,
                                 extra: " fill=\"hold\"", attribute: ["r"])
            }.joined()
            return x + y + turns
        case (.emphasis, .flip):
            return keyframes("ppt_w") { "#ppt_w*\(factor(ShapeAnimation.Effect.flipWidth($0)))" }
        case (.entrance, .bounce), (.exit, .bounce), (.emphasis, .bounce):
            let emphasis = animation.category == .emphasis
            let distance = emphasis ? "#ppt_h" : "(#ppt_y+#ppt_h/2)"
            let bounce = keyframes("ppt_y") { time in
                let amount = factor(Bounce.height(time, emphasis: emphasis))
                return amount == 0 ? "#ppt_y" : "#ppt_y-\(distance)*\(amount)"
            }
            return emphasis ? bounce : build(bounce)
        case (.entrance, .appear):
            return visibility("visible")
        case (.entrance, .fade):
            return visibility("visible") + fade("in")
        case (.entrance, .fly(let direction)):
            return visibility("visible") + flight(direction)
        case (.entrance, .wipe(let direction)):
            return visibility("visible") + fade("in", filter: wipeFilter(direction))
        case (.entrance, .zoom):
            return visibility("visible") + size(from: "0", to: "#ppt_w") + fade("in")
        case (.entrance, .float):
            return visibility("visible") + fade("in") + move("ppt_x", from: "#ppt_x", to: "#ppt_x")
                + move("ppt_y", from: "#ppt_y+.1", to: "#ppt_y")
        case (.exit, .appear):
            return visibility("hidden")
        case (.exit, .fade):
            return fade("out") + visibility("hidden", at: duration - 0.001)
        case (.exit, .fly(let direction)):
            return flight(direction) + visibility("hidden", at: duration - 0.001)
        case (.exit, .wipe(let direction)):
            return fade("out", filter: wipeFilter(direction)) + visibility("hidden", at: duration - 0.001)
        case (.exit, .zoom):
            return size(from: "#ppt_w", to: "0") + fade("out") + visibility("hidden", at: duration - 0.001)
        case (.exit, .float):
            return fade("out") + move("ppt_x", from: "#ppt_x", to: "#ppt_x") + move("ppt_y", from: "#ppt_y", to: "#ppt_y-.1")
                + visibility("hidden", at: duration - 0.001)
        case (.entrance, .filter(let filter, _, _)):
            return visibility("visible") + fade("in", filter: filter.name)
        case (.exit, .filter(let filter, _, _)):
            return fade("out", filter: filter.name) + visibility("hidden", at: duration - 0.001)
        case (.emphasis, .transparency) where animation.opacity?.to != nil,
             (.emphasis, .preset(id: 9, subtype: 0)) where animation.opacity?.to != nil:
            let to = animation.opacity?.to ?? 1
            return behaviour("anim", attributes: " calcmode=\"lin\" valueType=\"num\" to=\"\(to)\"",
                             dur: duration, extra: " fill=\"hold\"", attribute: ["style.opacity"])
        case (.emphasis, .blink):
            let keys = animation.blinkKeys.isEmpty ? ShapeAnimation.defaultBlink : animation.blinkKeys
            let values = keys.map { key in
                "<p:tav tm=\"\(key.time)\"><p:val><p:strVal val=\"\(key.visible ? "visible" : "hidden")\"/></p:val></p:tav>"
            }.joined()
            return behaviour("anim", attributes: " calcmode=\"discrete\" valueType=\"str\"", dur: duration,
                             extra: " fill=\"hold\"", attribute: ["style.visibility"], content: "<p:tavLst>\(values)</p:tavLst>")
        case (.emphasis, .pulse):
            return behaviour("animScale", dur: duration / 2, extra: " autoRev=\"1\" fill=\"hold\"",
                             content: "<p:by x=\"105000\" y=\"105000\"/>")
        case (.emphasis, .spin):
            return turn(fallback: " by=\"21600000\"")
        case (.emphasis, .growShrink):
            let scale = animation.scaling ?? AnimationScale()
            let from = "<p:from x=\"\(Int((scale.from.width * 100_000).rounded()))\" y=\"\(Int((scale.from.height * 100_000).rounded()))\"/>"
            let to = "<p:to x=\"\(Int((scale.to.width * 100_000).rounded()))\" y=\"\(Int((scale.to.height * 100_000).rounded()))\"/>"
            return behaviour("animScale", dur: duration, extra: " fill=\"hold\"", content: from + to)
        case (.emphasis, .teeter):
            var start = 0.0
            return Teeter.swings.map { swing in
                defer { start += swing.share }
                return behaviour("animRot", attributes: " by=\"\(Int(swing.degrees * 60_000))\"", dur: duration * swing.share,
                                 delay: duration * start, extra: " fill=\"hold\"", attribute: ["r"])
            }.joined()
        case (.motionPath, .path(let path)):
            var motion = behaviour(
                "animMotion", attributes: " origin=\"\(path.usesSlideOrigin ? "parent" : "layout")\" path=\"\(XMLLite.escape(path.path))\" pathEditMode=\"relative\" ptsTypes=\"\"",
                additive: path.isAdditive ? " additive=\"sum\"" : "", dur: duration, extra: " fill=\"hold\"", attribute: ["ppt_x", "ppt_y"]
            )
            guard path.alignsToPath else { return motion }
            let track = path.track(size: slideSize)
            let count = min(120, max(1, Int((min(duration, 4) * 30).rounded())))
            var angle = 0.0
            func rotate(to degrees: Double, at start: Double, until end: Double) -> String {
                let units = Int((MotionPath.Track.turn(from: angle, to: degrees) * 60_000).rounded())
                guard units != 0 else { return "" }
                angle += Double(units) / 60_000
                return behaviour("animRot", attributes: " by=\"\(units)\"", additive: " additive=\"sum\"",
                                 dur: max(0.001, end - start), delay: start, extra: " fill=\"hold\"", attribute: ["r"])
            }
            motion += rotate(to: track.position(0).degrees, at: 0, until: 0.001)
            for i in 1...count {
                let t = Double(i) / Double(count)
                let start = (duration * 1000 * Double(i - 1) / Double(count)).rounded() / 1000
                let end = (duration * 1000 * t).rounded() / 1000
                motion += rotate(to: track.position(t).degrees, at: start, until: end)
            }
            return motion
        case (.other("mediacall"), _):
            let command = animation.mediaCommand ?? .play
            let value = command == .play ? "playFrom(\(animation.mediaPosition))" : command.rawValue
            return "<p:cmd type=\"call\" cmd=\"\(value)\"><p:cBhvr><p:cTn id=\"\(take(&nextID))\" dur=\"1\" fill=\"hold\"/>"
                + "<p:tgtEl>\(target)</p:tgtEl></p:cBhvr></p:cmd>"
        default:
            // Nothing Dazzle makes; shown as it fades, so written as one.
            return animation.category == .exit ? fade("out") + visibility("hidden", at: duration - 0.001)
                : visibility("visible") + fade("in")
        }
    }

    /// The build list, which ties each text shape to its effects: one entry
    /// per animated shape with text, none for shapes no longer animated.
    private static func writeBuilds(for animations: [ShapeAnimation], shapes: [SlideShape], into timing: XMLElement) {
        let shapes = shapes.flatMap(\.flattened)
        let textShapes = Set(shapes.filter { $0.canHoldText && $0.text != nil }.map(\.shapeID))
        let animated = Set(animations.map(\.shapeID))
        let referenced = targets(of: timing.firstChild(named: "tnLst") ?? timing)
        let list = timing.firstChild(named: "bldLst")
        for build in list?.children ?? [] {
            if let id = build.attribute("spid").flatMap(Int.init), !referenced.contains(id) { list?.removeChild(build) }
        }
        let built = Set(list?.children.compactMap { $0.attribute("spid").flatMap(Int.init) } ?? [])
        let needed = shapes.map(\.shapeID).filter { animated.contains($0) && textShapes.contains($0) && !built.contains($0) }
        guard !needed.isEmpty else {
            if let list, list.children.isEmpty { timing.removeChild(list) }
            return
        }
        let target = list ?? {
            let created = XMLLite.fragment("<p:bldLst/>", namespaces: OOXML.namespaces)
            if let created { timing.insertChild(created, at: timing.children.count) }
            return created
        }()
        for id in needed {
            let byParagraph = animations.contains { $0.shapeID == id && $0.paragraphs != nil }
            let xml = byParagraph ? "<p:bldP spid=\"\(id)\" grpId=\"0\" build=\"p\"/>" : "<p:bldP spid=\"\(id)\" grpId=\"0\" animBg=\"1\"/>"
            if let build = XMLLite.fragment(xml, namespaces: OOXML.namespaces) {
                target?.insertChild(build, at: target?.children.count ?? 0)
            }
        }
    }

    // MARK: - Helpers

    static let emptyTiming = """
        <p:timing><p:tnLst><p:par><p:cTn id="1" dur="indefinite" restart="never" nodeType="tmRoot"><p:childTnLst/>\
        </p:cTn></p:par></p:tnLst></p:timing>
        """

    private static func sequenceXML(id: Int) -> String {
        """
        <p:seq concurrent="1" nextAc="seek"><p:cTn id="\(id)" dur="indefinite" nodeType="mainSeq"/>\
        <p:prevCondLst><p:cond evt="onPrev" delay="0"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:prevCondLst>\
        <p:nextCondLst><p:cond evt="onNext" delay="0"><p:tgtEl><p:sldTgt/></p:tgtEl></p:cond></p:nextCondLst></p:seq>
        """
    }

    private static func isMainSequence(_ element: XMLElement) -> Bool {
        element.name == "seq" && element.firstChild(named: "cTn")?.attribute("nodeType") == "mainSeq"
    }

    /// Every shape a part of the timing points at.
    private static func targets(of element: XMLElement) -> Set<Int> {
        var result: Set<Int> = []
        func visit(_ element: XMLElement) {
            if ["spTgt", "inkTgt"].contains(element.name), let id = element.attribute("spid").flatMap(Int.init) { result.insert(id) }
            element.children.forEach(visit)
        }
        visit(element)
        return result
    }

    private static func allShapeIDs(in element: XMLElement) -> Set<Int> {
        var result: Set<Int> = []
        func visit(_ element: XMLElement) {
            if element.name == "cNvPr", let id = element.attribute("id").flatMap(Int.init) { result.insert(id) }
            element.children.forEach(visit)
        }
        visit(element)
        return result
    }

    static func allNodeIDs(in element: XMLElement) -> [Int] {
        var result: [Int] = []
        func visit(_ element: XMLElement) {
            if element.name == "cTn", let id = element.attribute("id").flatMap(Int.init) { result.append(id) }
            element.children.forEach(visit)
        }
        visit(element)
        return result
    }

    /// New ids for an effect's nodes as read, so they can't repeat any around it.
    private static func renumber(_ par: XMLElement, nextID: inout Int) {
        var ids: [String: String] = [:]
        var next = nextID
        func number(_ element: XMLElement) {
            if element.name == "cTn", let old = element.attribute("id") {
                let new = String(take(&next))
                ids[old] = new
                element.setAttribute("id", new)
            }
            for child in element.children { number(child) }
        }
        func relink(_ element: XMLElement) {
            if element.name == "tn", let new = element.attribute("val").flatMap({ ids[$0] }) { element.setAttribute("val", new) }
            for child in element.children { relink(child) }
        }
        number(par)
        relink(par)
        nextID = next
    }

    private static func take(_ id: inout Int) -> Int {
        defer { id += 1 }
        return id
    }

    private static func ms(_ seconds: Double) -> String {
        String(max(Int((seconds * 1_000).rounded()), 0))
    }
}
