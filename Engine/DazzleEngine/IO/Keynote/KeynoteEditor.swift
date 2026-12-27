#if canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif
import Foundation

public struct KeynoteEditor {
    private let source: KeynoteSource
    private var fillImages: [String: UInt64] = [:]
    private var styleContext: SlideStyleContext?
    private var importedMedia: [String: Data] = [:]
    public private(set) var archive: KeynoteArchive

    /// The archive with every edit made in it, or an error naming what
    /// was changed that Keynote can't be given.
    public static func archive(for presentation: Presentation) throws -> KeynoteArchive {
        guard let source = presentation.keynoteSource else { throw KeynoteSaveError.notFromKeynote }
        var editor = KeynoteEditor(source: source, archive: source.archive)
        try editor.apply(presentation)
        return editor.archive
    }

    /// Whether every edit made to a presentation opened from Keynote can be
    /// saved back to it.
    public static func canSave(_ presentation: Presentation) -> Bool {
        (try? archive(for: presentation)) != nil
    }

    static func create(_ presentation: Presentation) throws -> Data {
        guard !presentation.slides.isEmpty, !presentation.isInMasterView else { throw KeynoteSaveError.unsupportedChange }
        let documentPath = "Index/Document.iwa"
        let metadataPath = "Index/Metadata.iwa"
        var stream: [UInt8] = []
        func record(_ id: UInt64, _ type: UInt32, _ references: [UInt64], _ build: (inout ProtoFields) -> Void) {
            var body = ProtoFields(), info = ProtoFields(), header = ProtoFields()
            build(&body)
            info.setVarint(1, UInt64(type))
            info.setBytes(2, [1, 0, 0])
            info.setVarint(3, UInt64(body.bytes.count))
            if !references.isEmpty { info.setBytes(5, references.flatMap(ProtoFields.varint)) }
            header.setVarint(1, id)
            header.setBytes(2, info.bytes)
            stream += ProtoFields.varint(UInt64(header.bytes.count)) + header.bytes + body.bytes
        }
        record(1, KeynoteType.document, [2]) { doc in
            doc.setBytes(2, reference(2))
            doc.update(3) { $0.update(1) { $0.setBytes(4, Array("en_US".utf8)) } }
        }
        record(2, KeynoteType.show, [3, 4]) { show in
            show.setBytes(2, reference(3))
            show.setBytes(3, [])
            show.update(4) {
                $0.setFloat(1, Float(presentation.slideSize.points.width))
                $0.setFloat(2, Float(presentation.slideSize.points.height))
            }
            show.setBytes(5, reference(4))
            show.setBool(8, presentation.loopsSlideshow)
        }
        record(3, 10, [4, 5]) { theme in
            theme.update(1) { $0.setBytes(4, reference(4)) }
            theme.setBytes(2, reference(5))
            theme.setBytes(3, Array(UUID().uuidString.utf8))
        }
        record(4, 401, []) { _ in }
        record(5, KeynoteType.templateSlide, [6]) { template in
            template.setBytes(1, reference(6))
            template.update(4) { $0.setBytes(2, []) }
            template.setBytes(10, Array("Blank".utf8))
            template.setBool(19, true)
        }
        record(6, KeynoteType.slideStyle, []) { style in
            style.setBytes(1, [])
            style.setBytes(11, [])
        }
        let document = Snappy.iwaFile(stream)
        stream.removeAll()
        record(7, KeynoteType.packageMetadata, []) { metadata in
            metadata.setVarint(1, 7)
            metadata.update(3) {
                $0.setVarint(1, 1)
                $0.setBytes(2, Array("Document".utf8))
            }
        }
        let entries = [documentPath: document, metadataPath: Snappy.iwaFile(stream)]
        let archive = try KeynoteArchive(entries: entries)
        let source = KeynoteSource(entries: [], isPackage: false, archive: archive, original: presentation, slides: [:])
        var editor = KeynoteEditor(source: source, archive: archive)
        var nodes: [UInt64] = []
        for slide in presentation.slides {
            var pending = slide.shapes
            while let shape = pending.popLast() {
                if case .group(let group) = shape.kind { pending.append(contentsOf: group.children) }
                if case .picture(let picture) = shape.kind {
                    for path in [picture.imagePath, picture.media?.path, picture.usdzPath].compactMap({ $0 }) {
                        editor.importedMedia[path] = presentation.data(at: path)
                    }
                }
            }
            let id = try editor.createSlide(slide, template: 5, near: 2, reference: Slide(layoutPath: slide.layoutPath))
            try editor.archive.reference(id, from: 2)
            nodes.append(id)
        }
        try editor.edit(2) { show in show.update(3) { $0.setRepeatedBytes(2, nodes.map(reference)) } }
        guard let updated = editor.archive.iwaData(documentPath), let metadata = editor.archive.iwaData(metadataPath) else {
            throw KeynoteSaveError.unsupportedChange
        }
        let identifier = Data(UUID().uuidString.utf8)
        return try ZipArchive.archive(entries: [(documentPath, updated), (metadataPath, metadata),
                                                ("Metadata/DocumentIdentifier", identifier)] + editor.archive.addedMedia, compresses: false)
    }

    private mutating func apply(_ presentation: Presentation) throws {
        let original = source.original
        // Everything outside the slides must be as it was.
        var outside = presentation
        outside.slides = original.slides
        outside.keynoteSource = original.keynoteSource
        outside.isStructureModified = original.isStructureModified
        importedMedia = presentation.addedParts.filter { original.addedParts[$0.key] == nil }
        for path in importedMedia.keys {
            outside.addedParts[path] = nil
            outside.addedContentTypes[path] = nil
        }
        guard outside == original else { throw KeynoteSaveError.unsupportedChange }

        let originals = Dictionary(original.slides.map { ($0.id, $0) }) { first, _ in first }
        guard !presentation.slides.isEmpty, Set(presentation.slides.map(\.id)).count == presentation.slides.count else {
            throw KeynoteSaveError.unsupportedChange
        }
        var order: [UInt64] = []
        for slide in presentation.slides {
            if let before = originals[slide.id], let origin = source.slides[slide.id] {
                order.append(origin.node)
                if slide != before { try apply(slide, before: before, origin: origin) }
            } else if slide.sourcePart == nil {
                order.append(try newSlide(slide))
            } else {
                guard let part = slide.sourcePart, let before = original.slides.first(where: { $0.sourcePart == part }),
                      let origin = source.slides[before.id] else { throw KeynoteSaveError.unsupportedChange }
                var copies: [UInt64: UInt64] = [:]
                let node = try duplicate(origin.node, mapping: &copies)
                guard let slideID = copies[origin.slide] else { throw KeynoteSaveError.unsupportedChange }
                var copiedOrigin = KeynoteSlideOrigin(
                    node: node, slide: slideID, drawables: origin.drawables.compactMapValues { copies[$0] },
                    textStorages: origin.textStorages.compactMapValues { copies[$0] },
                    notesStorage: origin.notesStorage.flatMap { copies[$0] }
                )
                let baseline = before.duplicated(matching: slide)
                for (old, new) in zip(before.animations, baseline.animations) {
                    if let chunk = origin.chunks[old.id] {
                        guard let copy = copies[chunk] else { throw KeynoteSaveError.unsupportedChange }
                        copiedOrigin.chunks[new.id] = copy
                    }
                }
                try apply(slide, before: baseline, origin: copiedOrigin, sourceDrawables: origin.drawables)
                order.append(node)
            }
        }
        if presentation.slides.map(\.id) != original.slides.map(\.id) { try reorder(order) }
    }

    private mutating func newSlide(_ slide: Slide) throws -> UInt64 {
        guard let reference = source.original.slides.first(where: { $0.layoutPath == slide.layoutPath }),
              let origin = source.slides[reference.id], let template = archive[origin.slide]?.message.reference(17),
              slide.comments.isEmpty, slide.triggeredAnimations.isEmpty, slide.transitionSound == nil else { throw KeynoteSaveError.unsupportedChange }
        return try createSlide(slide, template: template, near: origin.slide, reference: reference)
    }

    private mutating func createSlide(_ slide: Slide, template: UInt64, near owner: UInt64, reference: Slide) throws -> UInt64 {
        styleContext = SlideStyleContext(presentation: source.original, slide: slide)
        guard slide.comments.isEmpty, slide.triggeredAnimations.isEmpty, slide.transitionSound == nil, slide.opaqueAnimationSteps.isEmpty else {
            throw KeynoteSaveError.unsupportedChange
        }
        var fields = ProtoFields()
        fields.setBytes(17, Self.reference(template))
        var dependencies = [template]
        if let style = archive[template]?.message.reference(1) {
            fields.setBytes(1, Self.reference(style))
            dependencies.append(style)
        }
        fields.update(4) { $0.setBytes(2, []) }
        fields.setBool(19, true)
        let id = try archive.append(KeynoteType.slide, fields: fields, near: owner, references: dependencies)
        let target = KeynoteSlideOrigin(node: owner, slide: id, drawables: [:], textStorages: [:], notesStorage: nil)
        var targets: [Int: UInt64] = [:]
        var drawables: [[UInt8]] = []
        for shape in slide.shapes {
            if shape.placeholder != nil && shape.text?.isEmpty == true { continue }
            let child = try insert(shape, original: reference, origin: target)
            try archive.reference(child, from: id)
            targets[shape.shapeID] = child
            drawables.append(Self.reference(child))
        }
        if !slide.notes.isEmpty {
            fields.setBytes(27, Self.reference(try addNote(slide.notes, to: id)))
        }
        fields.setRepeatedBytes(7, drawables)
        fields.setRepeatedBytes(42, drawables)
        try archive.replace(id, with: fields)
        try updateSlideStyle(slide, before: nil, id: id)
        var node = ProtoFields()
        node.setBytes(2, Self.reference(id))
        node.setBool(4, slide.isHidden)
        node.setBool(5, false)
        node.setBool(6, !slide.animations.isEmpty)
        if !slide.animations.isEmpty {
            try updateBuilds(slide, before: Slide(layoutPath: slide.layoutPath), origin: target, targets: targets)
        }
        node.setBool(7, slide.transition != nil)
        return try archive.append(KeynoteType.slideNode, fields: node, near: owner, references: [id])
    }

    private mutating func duplicate(_ id: UInt64, mapping: inout [UInt64: UInt64], depth: Int = 0) throws -> UInt64 {
        if let copy = mapping[id] { return copy }
        guard depth < 40, let object = source.archive[id], var fields = source.archive.fields(id),
              let location = source.archive.locations[id], let record = source.archive.files[location.file]?[location.index],
              record.messages.count == 1, let info = record.header.all(2).first else { throw KeynoteSaveError.unsupportedChange }
        let header = try ProtoMessage(info)
        let keys: [Int]
        switch object.type {
        case KeynoteType.slideNode: keys = [2]
        case KeynoteType.slide: keys = [42, 7, 5, 6, 27, 43]
        case KeynoteType.group, KeynoteType.table: keys = [2]
        case KeynoteType.image: keys = [5]
        case KeynoteType.shapeInfo: keys = [4, 3, 2]
        case KeynoteType.note, KeynoteType.buildChunk, KeynoteType.build: keys = [1]
        default: keys = []
        }
        var refs = Set(header.uints(5))
        for key in keys {
            let values = fields.all(key)
            guard !values.isEmpty else { continue }
            var replacements: [[UInt8]] = []
            for value in values {
                guard let child = try ProtoMessage(value).uint(1), let obj = source.archive[child],
                      object.type != KeynoteType.shapeInfo || obj.type == KeynoteType.storage else {
                    replacements.append(value)
                    continue
                }
                let copy = try duplicate(child, mapping: &mapping, depth: depth + 1)
                refs.remove(child)
                refs.insert(copy)
                replacements.append(Self.reference(copy))
            }
            fields.setRepeatedBytes(key, replacements)
        }
        if object.type == KeynoteType.tableModel, var store = fields.nested(4) {
            func clone(_ old: UInt64) throws -> UInt64 {
                let child = try duplicate(old, mapping: &mapping, depth: depth + 1)
                refs.remove(old)
                refs.insert(child)
                return child
            }
            if var rows = store.nested(1) {
                let headers = try rows.message.references(2).map { Self.reference(try clone($0)) }
                rows.setRepeatedBytes(2, headers)
                store.setBytes(1, rows.bytes)
            }
            for key in [2, 4, 5, 6, 13, 17] {
                if let strings = store.nested(key)?.uint(1) { store.setBytes(key, Self.reference(try clone(strings))) }
            }
            if var tiles = store.nested(3) {
                var entries = try tiles.all(1).map { try ProtoFields($0) }
                for index in entries.indices {
                    guard let tile = entries[index].nested(2)?.uint(1) else { throw KeynoteSaveError.unsupportedChange }
                    entries[index].setBytes(2, Self.reference(try clone(tile)))
                }
                tiles.setRepeatedBytes(1, entries.map(\.bytes))
                store.setBytes(3, tiles.bytes)
            }
            fields.setBytes(1, Array(UUID().uuidString.utf8))
            fields.setBytes(4, store.bytes)
        }
        if object.type == KeynoteType.placeholder, let storage = object.message.message(1)?.reference(4) {
            let copy = try duplicate(storage, mapping: &mapping, depth: depth + 1)
            fields.update(1) { $0.setBytes(4, Self.reference(copy)) }
            refs.remove(storage)
            refs.insert(copy)
        }
        let result = try archive.append(object.type, fields: fields, near: id, references: refs.sorted(), dataReferences: header.uints(6))
        mapping[id] = result
        return result
    }

    private mutating func updateSlideStyle(_ slide: Slide, before: Slide?, id: UInt64) throws {
        if slide.background != before?.background {
            let template = archive[id]?.message.reference(17)
            let inherited = archive[template]?.message.reference(1)
            let target: UInt64?
            if slide.background != nil, let background = styleContext?.background(of: slide) {
                var properties = ProtoFields()
                var data: [UInt64] = []
                properties.setBytes(1, try fillBytes(background.fill, data: &data, placeholder: background.placeholderColor))
                target = try style(KeynoteType.slideStyle, parent: archive[id]?.message.reference(1) ?? inherited,
                                   properties: properties, key: 11, owner: id, data: data)
            } else {
                target = inherited
                if let inherited { try archive.reference(inherited, from: id) }
            }
            try edit(id) { fields in
                if let target { fields.setBytes(1, Self.reference(target)) }
                else { fields.remove(1) }
            }
        }
        let changeEffect = slide.transition?.effect != before?.transition?.effect
        let changeTiming = slide.autoAdvanceAfter != before?.autoAdvanceAfter || slide.advancesOnClick != (before?.advancesOnClick ?? true)
        guard slide.transition != before?.transition || changeTiming else { return }
        guard !changeTiming || slide.advancesOnClick == (slide.autoAdvanceAfter == nil) else {
            throw KeynoteSaveError.unsupportedChange
        }
        try edit(id) { fields in
            try fields.update(4) { outer in
                try outer.update(2) { style in
                    if changeEffect || before?.transition?.morphOption != slide.transition?.morphOption {
                        if let transition = slide.transition, transition.effect == .morph {
                            style.setVarint(16, transition.morphOption == .word ? 2 : transition.morphOption == .character ? 3 : 1)
                        } else if before?.transition?.effect == .morph {
                            style.remove(16)
                        }
                    }
                    try style.update(8) { attributes in
                        if changeEffect {
                            let (name, code) = try Self.transition(slide.transition?.effect)
                            attributes.setBytes(2, Array(name.utf8))
                            attributes.setVarint(4, code)
                        }
                        if let transition = slide.transition { attributes.setDouble(3, transition.duration) }
                        if changeTiming {
                            attributes.setBool(6, slide.autoAdvanceAfter != nil)
                            if let seconds = slide.autoAdvanceAfter { attributes.setDouble(5, seconds) }
                        }
                    }
                }
            }
        }
    }

    private static func transition(_ effect: SlideTransition.Effect?) throws -> (String, UInt64) {
        func directed(_ name: String, _ direction: SlideTransition.Direction) -> (String, UInt64) {
            let code: UInt64 = switch direction {
            case .right: 11
            case .left: 12
            case .down: 13
            case .up: 14
            case .rightDown: 21
            case .leftDown: 22
            case .rightUp: 23
            case .leftUp: 24
            }
            return ("apple:" + name, code)
        }
        switch effect {
        case nil: return ("none", 0)
        case .fade(let black): return (black ? "apple:fade-thru-color" : "apple:dissolve", 0)
        case .morph: return ("apple:magic-move-implied-motion-path", 0)
        case .push(let direction): return directed("push", direction)
        case .wipe(let direction): return directed("wipe", direction)
        case .cover(let direction): return directed("slide", direction)
        case .uncover(let direction): return directed("reveal", direction)
        case .zoom(false): return ("apple:zoom", 0)
        case .pattern(let filter):
            switch filter.name {
            case "circle(out)": return ("apple:iris", 0)
            case "blinds(vertical)": return directed("blinds", .down)
            case "blinds(horizontal)": return directed("blinds", .left)
            default: throw KeynoteSaveError.unsupportedChange
            }
        case .preset(let preset):
            let name: String
            switch preset.kind {
            case .prism where !preset.isReversed && !preset.separatesContent: name = "cube"
            case .gallery: name = "reflection"
            case .flip: name = "flip"
            case .doors: name = "doorway"
            case .pageCurlSingle: name = "pageflip"
            case .switch: name = "swap"
            case .ripple: name = "droplet"
            case .fallOver: name = "fall"
            case .vortex: name = "twirl"
            case .glitter: name = "confetti"
            default: throw KeynoteSaveError.unsupportedChange
            }
            if preset.kind.isPresetTransition {
                if preset.isMirroredVertically { return directed(name, preset.isReversed ? .rightDown : .leftDown) }
                return directed(name, preset.isReversed ? .right : .left)
            }
            if preset.kind == .ripple && preset.direction == nil { return ("apple:" + name, 0) }
            return directed(name, preset.direction ?? .left)
        default: throw KeynoteSaveError.unsupportedChange
        }
    }

    // MARK: - Slides

    private mutating func apply(
        _ slide: Slide, before: Slide, origin: KeynoteSlideOrigin, sourceDrawables: [Int: UInt64]? = nil
    ) throws {
        styleContext = SlideStyleContext(presentation: source.original, slide: slide)
        var rest = slide
        try updateSlideStyle(slide, before: before, id: origin.slide)
        rest.background = before.background
        rest.isBackgroundModified = before.isBackgroundModified
        rest.transition = before.transition
        rest.isTransitionEffectModified = before.isTransitionEffectModified
        rest.isTransitionModified = before.isTransitionModified
        rest.advancesOnClick = before.advancesOnClick
        rest.autoAdvanceAfter = before.autoAdvanceAfter
        rest.animations = before.animations
        rest.areAnimationsModified = before.areAnimationsModified
        rest.shapes = before.shapes
        rest.hasRemovedShapes = before.hasRemovedShapes
        rest.notes = before.notes
        rest.isHidden = before.isHidden
        rest.isModified = before.isModified
        rest.areNotesModified = before.areNotesModified
        guard rest == before else { throw KeynoteSaveError.unsupportedChange }

        let originalIDs = Set(before.shapes.map(\.shapeID))
        let existing = slide.shapes.filter { originalIDs.contains($0.shapeID) }
        let added = slide.shapes.filter { !originalIDs.contains($0.shapeID) }
        guard Set(slide.shapes.map(\.shapeID)).count == slide.shapes.count else { throw KeynoteSaveError.unsupportedChange }
        var targets = origin.drawables
        for shape in added {
            let child = try insert(shape, original: before, origin: origin, sourceDrawables: sourceDrawables)
            targets[shape.shapeID] = child
            try archive.reference(child, from: origin.slide)
            try edit(origin.slide) { fields in
                let keys = fields.has(42) ? [7, 42] : [7]
                for key in keys { fields.setRepeatedBytes(key, fields.all(key) + [Self.reference(child)]) }
            }
        }
        let remaining = Set(slide.shapes.map(\.shapeID))
        let kept = before.shapes.filter { remaining.contains($0.shapeID) }
        let removed = before.shapes.filter { !remaining.contains($0.shapeID) }
        if !removed.isEmpty {
            let ids = Set(removed.compactMap { origin.drawables[$0.shapeID] })
            guard ids.count == removed.count else { throw KeynoteSaveError.unsupportedChange }
            try edit(origin.slide) { fields in
                var found = Set<UInt64>()
                for key in [7, 42] where fields.has(key) {
                    let retained = try fields.all(key).filter { bytes in
                        guard let id = try ProtoMessage(bytes).uint(1) else { throw KeynoteSaveError.unsupportedChange }
                        if ids.contains(id) { found.insert(id); return false }
                        return true
                    }
                    fields.setRepeatedBytes(key, retained)
                }
                guard found == ids else { throw KeynoteSaveError.unsupportedChange }
            }
        }
        let order = slide.shapes.map(\.shapeID)
        if order != (kept + added).map(\.shapeID) {
            let ids = order.compactMap { targets[$0] }
            guard Set(ids).count == order.count else { throw KeynoteSaveError.unsupportedChange }
            try edit(origin.slide) { fields in
                let key = fields.has(42) ? 42 : 7
                var refs = fields.all(key)
                let wanted = Set(ids)
                var slots: [Int] = []
                var values: [UInt64: [UInt8]] = [:]
                for (index, ref) in refs.enumerated() {
                    guard let id = try ProtoMessage(ref).uint(1), wanted.contains(id) else { continue }
                    slots.append(index)
                    values[id] = ref
                }
                guard slots.count == ids.count, values.count == ids.count else { throw KeynoteSaveError.unsupportedChange }
                for (index, id) in zip(slots, ids) {
                    guard let value = values[id] else { throw KeynoteSaveError.unsupportedChange }
                    refs[index] = value
                }
                fields.setRepeatedBytes(key, refs)
            }
        }
        let byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.shapeID, $0) })
        try apply(kept.compactMap { byID[$0.shapeID] }, before: kept, origin: origin)
        if slide.animations != before.animations || !removed.isEmpty {
            try updateBuilds(slide, before: before, origin: origin, targets: targets)
        }
        if slide.transition != before.transition {
            try edit(origin.node) { $0.setBool(7, slide.transition != nil) }
        }
        if slide.notes != before.notes {
            if let storage = origin.notesStorage {
                try editNotes(storage, from: before.notes, to: slide.notes)
            } else if archive[origin.slide]?.message.reference(27) == nil {
                let note = try addNote(slide.notes, to: origin.slide)
                try edit(origin.slide) { $0.setBytes(27, Self.reference(note)) }
            } else { throw KeynoteSaveError.unsupportedChange }
        }
        if slide.isHidden != before.isHidden {
            try edit(origin.node) { $0.setBool(4, slide.isHidden) }
        }
    }

    /// The slide list in the order given. Only the list newer documents keep
    /// can be reordered, and only when every slide in it is one Dazzle shows.
    private mutating func reorder(_ nodes: [UInt64]) throws {
        guard let document = archive.objects.values.first(where: { $0.type == KeynoteType.document }),
              let show = document.message.reference(2) else { throw KeynoteSaveError.unsupportedChange }
        let allNodes = Set(source.slides.values.map(\.node))
        for node in nodes where !allNodes.contains(node) { try archive.reference(node, from: show) }
        try edit(show) { show in
            guard var tree = show.nested(3) else { throw KeynoteSaveError.unsupportedChange }
            var references: [UInt64: [UInt8]] = [:]
            for value in tree.all(2) {
                guard let identifier = try? ProtoMessage(value).uint(1) else { throw KeynoteSaveError.unsupportedChange }
                references[identifier] = value
            }
            guard Set(references.keys) == allNodes else {
                throw KeynoteSaveError.unsupportedChange
            }
            tree.setRepeatedBytes(2, nodes.map { references[$0] ?? Self.reference($0) })
            show.setBytes(3, tree.bytes)
        }
    }

    private mutating func updateBuilds(_ slide: Slide, before: Slide, origin: KeynoteSlideOrigin, targets: [Int: UInt64]) throws {
        let shapes = Set(slide.shapes.flatMap(\.flattened).map(\.shapeID))
        let previous = Dictionary(uniqueKeysWithValues: before.animations.map { ($0.id, $0) })
        let existing = archive[origin.slide]?.message.references(43) ?? []
        var uses: [UInt64: Int] = [:]
        for chunk in existing {
            if let build = archive[chunk]?.message.reference(1) { uses[build, default: 0] += 1 }
        }
        let mapped = Set(origin.chunks.values)
        let automatic = before.animations.filter { origin.chunks[$0.id] == nil && shapes.contains($0.shapeID) }
        guard slide.animations.prefix(automatic.count).elementsEqual(automatic) else { throw KeynoteSaveError.unsupportedChange }
        var order: [UInt64] = []
        for animation in slide.animations.dropFirst(automatic.count) where shapes.contains(animation.shapeID) {
            guard let target = targets[animation.shapeID] else { throw KeynoteSaveError.unsupportedChange }
            if let chunk = origin.chunks[animation.id], var old = previous[animation.id] {
                let changed = old != animation
                old.delay = animation.delay
                old.duration = animation.duration
                old.trigger = animation.trigger
                let curveChanged = old.timingCurve != animation.timingCurve
                old.timingCurve = animation.timingCurve
                let amountChanged = old.actionAmount != animation.actionAmount
                if amountChanged, old.effect == animation.effect { old.actionAmount = animation.actionAmount }
                if old == animation {
                    if let index = animation.tableBuild?.index ?? animation.paragraphs?.lowerBound, index >= 0, archive[chunk]?.message.has(2) != true {
                        try edit(chunk) { $0.setVarint(2, UInt64(index)) }
                    }
                    if changed {
                        try edit(chunk) { try Self.setTiming(animation, in: &$0) }
                        if let shared = archive[chunk]?.message.reference(1) {
                            var build = shared
                            if uses[shared, default: 0] > 1 {
                                build = try separateBuild(shared, for: chunk)
                                uses[shared, default: 0] -= 1
                            }
                            try edit(build) { value in
                                value.setDouble(3, animation.activeDuration)
                                value.update(4) {
                                    Self.buildTiming(animation, in: &$0)
                                    if $0.nested(18) != nil {
                                        $0.update(18) { $0.setDouble(3, animation.activeDuration) }
                                    }
                                    if amountChanged { Self.setActionAmount(animation, in: &$0) }
                                    if curveChanged { $0.setVarint(13, UInt64(animation.curveIndex ?? 0)) }
                                }
                            }
                        }
                    }
                    order.append(chunk)
                    continue
                }
            }
            let shape = slide.shapes.lazy.flatMap(\.flattened).first { $0.shapeID == animation.shapeID }
            if let range = animation.paragraphs {
                guard range.lowerBound == range.upperBound,
                      shape?.text?.paragraphs.indices.contains(range.lowerBound) == true else { throw KeynoteSaveError.unsupportedChange }
            }
            if let part = animation.tableBuild {
                guard case .table(let table) = shape?.kind, animation.paragraphs == nil else { throw KeynoteSaveError.unsupportedChange }
                let count = switch part.unit {
                case .row: table.rows.count
                case .column: table.columnWidths.count
                case .cell: table.rows.reduce(0) { $0 + $1.cells.filter { !$0.isMerged }.count }
                }
                guard (0..<count).contains(part.index) else { throw KeynoteSaveError.unsupportedChange }
            }
            let chunk = try createBuild(animation, target: target, slide: origin.slide, frame: shape?.frame.points)
            order.append(chunk)
        }
        var next = order.makeIterator()
        var result: [UInt64] = []
        for id in existing {
            if !mapped.contains(id) { result.append(id) }
            else if let replacement = next.next() { result.append(replacement) }
        }
        result.append(contentsOf: next)
        try edit(origin.slide) { $0.setRepeatedBytes(43, result.map(Self.reference)) }
        if archive[origin.node]?.type == KeynoteType.slideNode {
            try edit(origin.node) { $0.setBool(6, !result.isEmpty) }
        }
    }

    private mutating func separateBuild(_ build: UInt64, for chunk: UInt64) throws -> UInt64 {
        guard archive[build]?.type == KeynoteType.build, let fields = archive.fields(build),
              let location = archive.locations[build], let record = archive.files[location.file]?[location.index],
              record.messages.count == 1, let bytes = record.header.all(2).first else {
            throw KeynoteSaveError.unsupportedChange
        }
        let info = try ProtoMessage(bytes)
        var references = Set(info.uints(5))
        if let target = archive[build]?.message.reference(1) { references.insert(target) }
        let copy = try archive.append(KeynoteType.build, fields: fields, near: chunk,
                                      references: references.sorted(), dataReferences: info.uints(6))
        try edit(chunk) { $0.setBytes(1, Self.reference(copy)) }
        try archive.reference(build, from: chunk, removing: true)
        try archive.reference(copy, from: chunk)
        return copy
    }

    private static func setTiming(_ animation: ShapeAnimation, in fields: inout ProtoFields) throws {
        guard animation.activeDuration.isFinite, animation.delay.isFinite else {
            throw KeynoteSaveError.unsupportedChange
        }
        fields.setDouble(3, animation.delay)
        fields.setDouble(4, animation.activeDuration)
        fields.setBool(5, animation.trigger != .onClick)
    }

    private static func buildTiming(_ animation: ShapeAnimation, in fields: inout ProtoFields) {
        fields.remove(6)
        fields.remove(7)
        if animation.trigger != .onClick {
            fields.setDouble(animation.trigger == .withPrevious ? 7 : 6, animation.delay)
        }
    }

    private static func setActionAmount(_ animation: ShapeAnimation, in properties: inout ProtoFields) {
        if animation.effect == .spin, let rotation = animation.actionAmount {
            properties.setDouble(9, abs(rotation))
            properties.setVarint(10, rotation >= 0 ? 31 : 32)
        }
        if animation.effect == .growShrink, let amount = animation.actionAmount { properties.setDouble(11, amount / 100) }
        if let alpha = animation.opacity?.to { properties.setDouble(12, alpha) }
    }

    private mutating func createBuild(_ animation: ShapeAnimation, target: UInt64, slide: UInt64, frame: CGRect?) throws -> UInt64 {
        var repeats: UInt64? = animation.effect == .blink ? 1 : nil
        if let repetition = animation.repetition {
            guard animation.category == .emphasis, animation.effect.supportsKeynoteRepeat,
                  !repetition.autoReverses, repetition.repeatDuration == nil,
                  let count = repetition.count, (1...10_000).contains(count), let integer = UInt64(exactly: count)
            else { throw KeynoteSaveError.unsupportedChange }
            repeats = integer
        }
        guard animation.colorChange == nil else {
            throw KeynoteSaveError.unsupportedChange
        }
        if let rotation = animation.rotationBehavior {
            guard animation.effect == .spin, let by = rotation.by, abs(by) <= 35_000, rotation == AnimationScalar(by: by) else {
                throw KeynoteSaveError.unsupportedChange
            }
        }
        if let scale = animation.scaling {
            guard animation.effect == .growShrink, scale.from == CGSize(width: 1, height: 1),
                  scale.to.width == scale.to.height, (0...1000).contains(scale.to.width) else { throw KeynoteSaveError.unsupportedChange }
        }
        if let opacity = animation.opacity {
            guard animation.category == .emphasis, animation.effect == .transparency || animation.effect == .preset(id: 9, subtype: 0),
                  let to = opacity.to, (0...1).contains(to), opacity == AnimationScalar(to: to) else {
                throw KeynoteSaveError.unsupportedChange
            }
        }
        let type: String
        switch animation.category {
        case .entrance: type = "In"
        case .exit: type = "Out"
        case .emphasis, .motionPath: type = "Action"
        case .other("mediacall"):
            guard archive[target]?.type == KeynoteType.movie, animation.mediaPosition == 0 else {
                throw KeynoteSaveError.unsupportedChange
            }
            type = animation.mediaCommand == .play ? "In" : "Action"
        default: throw KeynoteSaveError.unsupportedChange
        }
        let effect: String
        var pathSource: [UInt8]?
        switch animation.effect {
        case .path(let path):
            guard let frame else { throw KeynoteSaveError.unsupportedChange }
            let size = source.original.slideSize.points
            var nodes = path.nodes
            guard (2...12288).contains(nodes.count), nodes.first?.kind == "M" else { throw KeynoteSaveError.unsupportedChange }
            for index in nodes.indices {
                let point = nodes[index].point
                let x = point.x * size.width - (path.usesSlideOrigin ? frame.midX : 0)
                let y = point.y * size.height - (path.usesSlideOrigin ? frame.midY : 0)
                guard Float(x).isFinite, Float(y).isFinite else { throw KeynoteSaveError.unsupportedChange }
                nodes[index].point = CGPoint(x: x, y: y)
            }
            let outline = MotionPath.outline(nodes)
            var fields = ProtoFields()
            fields.setBytes(5, Self.bezier(outline, size: size))
            pathSource = fields.bytes
            effect = "action-motion-path"
        case .appear where animation.textDelivery != nil: effect = "typewriter"
        case .appear: effect = "appear"
        case .fade: effect = "dissolve"
        case .float: effect = "drift"
        case .twirl: effect = "twirl"
        case .compress: effect = "compress"
        case .pop: effect = "pop"
        case .flip: effect = "action-flip"
        case .zoom: effect = "scale"
        case .fly: effect = type == "In" ? "move-in" : "move-out"
        case .wipe: effect = "wipe"
        case .filter(let filter, _, _) where type == "In" || type == "Out":
            switch filter.name {
            case "blinds(horizontal)": effect = "blinds"
            case "circle(out)": effect = "iris"
            case "checkerboard(across)": effect = "grid"
            case "dissolve": effect = "confetti"
            default: throw KeynoteSaveError.unsupportedChange
            }
        case .preset(id: 9, subtype: 0) where animation.opacity != nil: effect = "action-opacity"
        case .transparency: effect = "action-opacity"
        case .spin: effect = "action-rotation"
        case .growShrink: effect = "action-scale"
        case .bounce: effect = animation.category == .emphasis ? "action-bounce" : "bounce"
        case .shake: effect = "action-shake"
        case .swing: effect = "action-swing"
        case .teeter: effect = "action-jiggle"
        case .preset where animation.category == .other("mediacall"):
            switch animation.mediaCommand {
            case .play: effect = "movie-start"
            case .pause: effect = "movie-pause"
            case .stop: effect = "movie-stop"
            default: throw KeynoteSaveError.unsupportedChange
            }
        case .blink where animation.blinkKeys.isEmpty: effect = "action-blink"
        case .pulse: effect = "action-pulse"
        default: throw KeynoteSaveError.unsupportedChange
        }
        var build = ProtoFields()
        build.setBytes(1, Self.reference(target))
        build.setBytes(2, Array((animation.tableBuild?.delivery ?? (animation.paragraphs == nil ? "All at Once" : "By Paragraph")).utf8))
        build.setDouble(3, animation.activeDuration)
        build.update(4) { properties in
            Self.buildTiming(animation, in: &properties)
            if let repeats { properties.setVarint(24, repeats) }
            if let curve = animation.curveIndex, curve > 0 { properties.setVarint(13, UInt64(curve)) }
            Self.setActionAmount(animation, in: &properties)
            if let delivery = animation.textDelivery {
                properties.setVarint(20, delivery.unit == .word ? 2 : 3)
                properties.setVarint(21, delivery.backwards ? 2 : 1)
            }
            if let pathSource, case .path(let path) = animation.effect {
                properties.setBytes(22, pathSource)
                properties.setBool(37, path.alignsToPath)
            }
            properties.update(18) { attributes in
                attributes.setBytes(1, Array(type.utf8))
                attributes.setBytes(2, Array(("apple:" + effect).utf8))
                attributes.setDouble(3, animation.activeDuration)
                if let direction = animation.effect.direction {
                    attributes.setVarint(4, Self.buildDirection(direction))
                }
            }
        }
        let id = try archive.append(KeynoteType.build, fields: build, near: slide, references: [target])
        var chunk = ProtoFields()
        chunk.setBytes(1, Self.reference(id))
        chunk.setVarint(2, UInt64(max(0, animation.tableBuild?.index ?? animation.paragraphs?.lowerBound ?? 0)))
        try Self.setTiming(animation, in: &chunk)
        let result = try archive.append(KeynoteType.buildChunk, fields: chunk, near: slide, references: [id])
        try archive.reference(result, from: slide)
        return result
    }

    private static func buildDirection(_ direction: ShapeAnimation.Direction) -> UInt64 {
        switch direction {
        case .right: 11
        case .left: 12
        case .bottom: 13
        case .top: 14
        case .bottomRight: 21
        case .bottomLeft: 22
        case .topRight: 23
        case .topLeft: 24
        }
    }

    // MARK: - Shapes

    private static func members(_ group: SlideShape.ShapeGroup, in frame: EMURect) throws -> [SlideShape] {
        let space = group.childFrame
        guard space.width > 0, space.height > 0, frame.width > 0, frame.height > 0, !group.children.isEmpty else {
            throw KeynoteSaveError.unsupportedChange
        }
        if space.x == 0, space.y == 0, space.width == frame.width, space.height == frame.height { return group.children }
        func scaled(_ value: Int, from origin: Int, _ length: Int, to size: Int) throws -> Int {
            let offset = Double(value) - Double(origin)
            guard let result = Int(exactly: (offset * Double(size) / Double(length)).rounded()) else {
                throw KeynoteSaveError.unsupportedChange
            }
            return result
        }
        return try group.children.map { member in
            var child = member
            child.frame = try EMURect(
                x: scaled(member.frame.x, from: space.x, space.width, to: frame.width),
                y: scaled(member.frame.y, from: space.y, space.height, to: frame.height),
                width: scaled(member.frame.width, from: 0, space.width, to: frame.width),
                height: scaled(member.frame.height, from: 0, space.height, to: frame.height)
            )
            return child
        }
    }

    private mutating func apply(_ shapes: [SlideShape], before: [SlideShape], origin: KeynoteSlideOrigin) throws {
        guard shapes.map(\.shapeID) == before.map(\.shapeID) else { throw KeynoteSaveError.unsupportedChange }
        for (shape, old) in zip(shapes, before) where shape != old {
            var rest = shape
            if shape.fill != old.fill || shape.line != old.line || shape.shadow != old.shadow {
                guard let drawable = origin.drawables[shape.shapeID] else { throw KeynoteSaveError.unsupportedChange }
                try appearance(drawable, from: old, to: shape)
                rest.fill = old.fill
                rest.line = old.line
                rest.shadow = old.shadow
            }
            rest.frame = old.frame
            rest.rotation = old.rotation
            if old.text?.hasEquation == true && shape.text != old.text { rest.isLocked = old.isLocked }
            rest.text = old.text
            rest.textFrame = old.textFrame
            rest.hasOwnFrame = old.hasOwnFrame
            rest.edits = old.edits
            if case .picture(var picture) = shape.kind, case .picture(let previous) = old.kind,
               var media = picture.media, let prior = previous.media, media != prior {
                guard let id = origin.drawables[shape.shapeID], archive[id]?.type == KeynoteType.movie,
                      media.volume.isFinite, (0...2_000_000).contains(media.trimStart) else { throw KeynoteSaveError.unsupportedChange }
                try edit(id) { fields in
                    if media.volume != prior.volume || media.isMuted != prior.isMuted {
                        fields.setFloat(7, media.isMuted ? 0 : Float(media.volume))
                    }
                    if media.trimStart != prior.trimStart { fields.setFloat(3, Float(media.trimStart)) }
                    if media.playsAcrossSlides != prior.playsAcrossSlides { fields.setBool(28, media.playsAcrossSlides) }
                    if media.loops != prior.loops { fields.setVarint(24, media.loops ? 1 : 0) }
                }
                media.volume = prior.volume
                media.isMuted = prior.isMuted
                media.trimStart = prior.trimStart
                media.playsAcrossSlides = prior.playsAcrossSlides
                media.loops = prior.loops
                picture.media = media
                rest.kind = .picture(picture)
            }
            if case .table(var table) = shape.kind, case .table(let prior) = old.kind,
               table != prior || shape.frame.width != old.frame.width || shape.frame.height != old.frame.height {
                if table.gridSize == prior.gridSize && (shape.frame.width != old.frame.width || shape.frame.height != old.frame.height) {
                    table.scale(toWidth: shape.frame.width, height: shape.frame.height)
                }
                guard let id = origin.drawables[shape.shapeID], let model = archive[id]?.message.reference(2) else {
                    throw KeynoteSaveError.unsupportedChange
                }
                try editTable(model, from: prior, to: table)
                rest.kind = old.kind
            }
            if case .chart(let chart?) = shape.kind, case .chart(let prior?) = old.kind, chart != prior {
                guard chart.legendPosition == prior.legendPosition else { throw KeynoteSaveError.unsupportedChange }
                guard let id = origin.drawables[shape.shapeID], let object = archive[id],
                      [KeynoteType.chart, KeynoteType.olderChart].contains(object.type),
                      var fields = archive.fields(id) else { throw KeynoteSaveError.unsupportedChange }
                if !fields.has(10_000) {
                    try updateOlderChart(chart, prior: prior, id: id, fields: &fields)
                } else {
                    guard var info = fields.nested(10_000) else { throw KeynoteSaveError.unsupportedChange }
                    if chart.title != prior.title || chart.hasLegend != prior.hasLegend {
                        let previous = object.message.message(10_000)?.reference(10)
                        let style = try chartStyle(chart, previous: previous, near: id)
                        info.setBytes(10, Self.reference(style))
                        try archive.reference(style, from: id)
                    }
                    if chart.plots != prior.plots || chart.categories != prior.categories {
                        if try !Self.updateChartGrid(chart, prior: prior, into: &info) {
                            try Self.chartGrid(chart, into: &info)
                        }
                    }
                    let styles = try chartProperties(chart, prior: prior, into: &info, near: id)
                    for style in styles { try archive.reference(style, from: id) }
                    fields.setBytes(10_000, info.bytes)
                }
                try archive.replace(id, with: fields)
                rest.kind = old.kind
            }
            if case .group(let group) = shape.kind, case .group(let oldGroup) = old.kind {
                let children = try Self.members(group, in: shape.frame)
                try apply(children, before: oldGroup.children, origin: origin)
                rest.kind = old.kind
            }
            if shape.altText != old.altText {
                guard let id = origin.drawables[shape.shapeID] else { throw KeynoteSaveError.unsupportedChange }
                try setDescription(shape.altText, on: id)
                rest.altText = old.altText
            }
            let picture = Self.pictureChange(from: old, to: shape)
            if picture != nil { rest.kind = old.kind }
            guard rest == old else { throw KeynoteSaveError.unsupportedChange }

            if picture != nil || shape.frame != old.frame || shape.rotation != old.rotation {
                guard let drawable = origin.drawables[shape.shapeID] else { throw KeynoteSaveError.unsupportedChange }
                if let picture {
                    try writePicture(picture, from: old, to: shape, id: drawable)
                } else {
                    try transform(drawable, from: old, to: shape)
                }
            }
            if shape.text != old.text {
                if old.text?.hasEquation == true, let id = origin.drawables[shape.shapeID],
                   archive[id]?.type == KeynoteType.image, var fields = archive.fields(id) {
                    let data = try writeEquation(shape, fields: &fields)
                    try archive.replace(id, with: fields, dataReferences: [data])
                    continue
                }
                guard let storage = origin.textStorages[shape.shapeID], let from = old.text, let to = shape.text else {
                    throw KeynoteSaveError.unsupportedChange
                }
                try editText(storage, from: from, to: to)
            }
        }
    }

    private static func drawablePath(_ type: UInt32) throws -> [Int] {
        // The path down to each kind's `TSD.DrawableArchive`.
        switch type {
        case KeynoteType.shape, KeynoteType.image, KeynoteType.movie, KeynoteType.group, KeynoteType.chart, KeynoteType.olderChart, KeynoteType.table: return [1]
        case KeynoteType.shapeInfo: return [1, 1]
        case KeynoteType.placeholder: return [1, 1, 1]
        default: throw KeynoteSaveError.unsupportedChange
        }
    }

    private mutating func setDescription(_ text: String?, on id: UInt64) throws {
        guard let object = archive[id] else { throw KeynoteSaveError.unsupportedChange }
        let path = try Self.drawablePath(object.type)
        try edit(id) { fields in
            try Self.update(&fields, path: path) { drawable in
                if let text, !text.isEmpty { drawable.setBytes(8, Array(text.utf8)) }
                else { drawable.remove(8) }
            }
        }
    }

    /// Moves, sizes or turns a drawable by as much as its shape was.
    ///
    /// The frame Dazzle shows can differ from the one Keynote saved, as for
    /// text that grows to fit, so the drawable moves by the difference rather
    /// than to the new place.
    private mutating func transform(_ drawable: UInt64, from old: SlideShape, to new: SlideShape) throws {
        guard let object = archive[drawable] else { throw KeynoteSaveError.unsupportedChange }
        let path = try Self.drawablePath(object.type)
        let resized = new.frame.width != old.frame.width || new.frame.height != old.frame.height
        var size = new.frame.points.size
        var offset = CGPoint.zero
        if resized, object.type == KeynoteType.image, object.message.has(5) {
            guard let maskID = object.message.reference(5),
                  let mask = Frame(archive[maskID]?.message.message(1)?.message(1)),
                  let image = Frame(object.message.message(1)?.message(1)),
                  mask.size.width > 0, mask.size.height > 0, size.width > 0, size.height > 0 else {
                throw KeynoteSaveError.unsupportedChange
            }
            let sx = size.width / mask.size.width, sy = size.height / mask.size.height
            offset = CGPoint(x: mask.origin.x * (1 - sx), y: mask.origin.y * (1 - sy))
            try edit(maskID) { fields in
                try Self.update(&fields, path: [1, 1]) { geometry in
                    geometry.update(1) {
                        $0.setFloat(1, Float(mask.origin.x * sx))
                        $0.setFloat(2, Float(mask.origin.y * sy))
                    }
                    geometry.update(2) {
                        $0.setFloat(1, Float(size.width))
                        $0.setFloat(2, Float(size.height))
                    }
                }
            }
            size = CGSize(width: image.size.width * sx, height: image.size.height * sy)
        }

        try edit(drawable) { fields in
            try Self.update(&fields, path: path) { drawable in
                // A placeholder that takes its frame from its template has none to change.
                guard var geometry = drawable.nested(1), geometry.has(1) else { throw KeynoteSaveError.unsupportedChange }
                let message = geometry.message
                let flags = message.uint(3) ?? 3
                let position = message.message(1)
                let x = (position?.float(1) ?? 0) + EMU.points(new.frame.x - old.frame.x) + offset.x
                let y = (position?.float(2) ?? 0) + EMU.points(new.frame.y - old.frame.y) + offset.y
                geometry.update(1) { point in
                    point.setFloat(1, Float(x))
                    point.setFloat(2, Float(y))
                }
                // Text that grows to fit is left to grow from its new place
                // when only its height changed, as Dazzle refits it.
                let growsOnly = flags & 2 == 0 && new.frame.width == old.frame.width
                if resized, !growsOnly {
                    geometry.update(2) {
                        $0.setFloat(1, Float(size.width))
                        $0.setFloat(2, Float(size.height))
                    }
                    geometry.setVarint(3, flags | 3)
                }
                if new.rotation != old.rotation {
                    // Keynote turns anticlockwise; Dazzle clockwise.
                    var angle = (-new.rotation).truncatingRemainder(dividingBy: 360)
                    if angle < 0 { angle += 360 }
                    geometry.setFloat(4, Float(angle))
                }
                drawable.setBytes(1, geometry.bytes)
            }
        }
    }

    private static func update(_ fields: inout ProtoFields, path: [Int], _ change: (inout ProtoFields) throws -> Void) throws {
        guard let first = path.first else { return try change(&fields) }
        guard fields.has(first) else { throw KeynoteSaveError.unsupportedChange }
        try fields.update(first) { try update(&$0, path: Array(path.dropFirst()), change) }
    }

    // MARK: - Text

    private mutating func writeEquation(_ shape: SlideShape, fields: inout ProtoFields) throws -> UInt64 {
        guard let paragraphs = shape.text?.paragraphs, paragraphs.count == 1, paragraphs[0].runs.count == 1,
              let run = paragraphs[0].runs.first, case .equation(let equation) = run.kind else {
            throw KeynoteSaveError.unsupportedChange
        }
        let xml = equation.mathML()
        guard MathEquation(mathML: xml) != nil else { throw KeynoteSaveError.unsupportedChange }
        let size = CGFloat(min(40000, max(100, run.properties.size ?? 2400))) / 100
        for key in [12, 13, 15, 16, 17, 23, 100, 102] { fields.remove(key) }
        fields.setBytes(103, Array(xml.utf8))
        fields.update(101) { $0.setFloat(3, Float(size)) }
        #if canImport(CoreGraphics)
        let box = MathLayout(fontSize: size, color: CGColor(gray: 0, alpha: 1)).box(for: equation)
        let width = box.width + 4, height = box.ascent + box.descent + 4
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { throw KeynoteSaveError.unsupportedChange }
        let scale = min(3, 4096 / max(width, height))
        guard let context = CGContext(data: nil, width: Int(ceil(width * scale)), height: Int(ceil(height * scale)),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw KeynoteSaveError.unsupportedChange }
        context.scaleBy(x: scale, y: scale)
        box.draw(in: context, at: CGPoint(x: 2, y: box.descent + 2))
        let bytes = NSMutableData()
        guard let image = context.makeImage(), let output = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)
        else { throw KeynoteSaveError.unsupportedChange }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw KeynoteSaveError.unsupportedChange }
        let data = try archive.insertMedia(bytes as Data, extension: "png")
        #else
        let preview = EquationPreview(equation).svg(size: Double(size))
        let data = try archive.insertMedia(preview, extension: "svg")
        fields.setBytes(23, Self.reference(data))
        #endif
        fields.setBytes(11, Self.reference(data))
        return data
    }

    private mutating func editText(_ storage: UInt64, from old: TextBody, to new: TextBody) throws {
        guard let fields = archive.fields(storage) else { throw KeynoteSaveError.unsupportedChange }
        if old.plainText == new.plainText, old.properties == new.properties, old.listStyle == new.listStyle {
            try restyle(storage, fields: fields, from: old, to: new)
        } else {
            try archive.replace(storage, with: KeynoteTextEdit.edit(fields, from: old, to: new))
        }
    }

    private mutating func addNote(_ text: String, to slide: UInt64) throws -> UInt64 {
        var storage = ProtoFields()
        storage.setBytes(3, Array(text.utf8))
        let id = try archive.append(KeynoteType.storage, fields: storage, near: slide)
        var note = ProtoFields()
        note.setBytes(1, Self.reference(id))
        let noteID = try archive.append(KeynoteType.note, fields: note, near: slide, references: [id])
        try archive.reference(noteID, from: slide)
        return noteID
    }

    private static func pictureChange(from old: SlideShape, to new: SlideShape) -> SlideShape.Picture? {
        guard case .picture(let before) = old.kind, case .picture(let after) = new.kind,
              before != after, before.media == nil, after.media == nil, before.usdzPath == nil, after.usdzPath == nil else { return nil }
        var rest = after
        if before.imagePath != after.imagePath {
            guard after.effects == BlipEffects() else { return nil }
            rest.imagePath = before.imagePath
            rest.effects = before.effects
        }
        rest.cropLeft = before.cropLeft
        rest.cropRight = before.cropRight
        rest.cropTop = before.cropTop
        rest.cropBottom = before.cropBottom
        return rest == before ? after : nil
    }

    private mutating func writePicture(_ picture: SlideShape.Picture, from old: SlideShape, to shape: SlideShape, id: UInt64) throws {
        guard case .picture(let before) = old.kind else { throw KeynoteSaveError.unsupportedChange }
        if before.imagePath != picture.imagePath {
            guard let path = picture.imagePath, let bytes = importedMedia[path], let ext = path.split(separator: ".").last,
                  let image = archive[id], image.type == KeynoteType.image, !image.message.has(103),
                  var fields = archive.fields(id) else { throw KeynoteSaveError.unsupportedChange }
            let data = try archive.insertMedia(bytes, extension: ext.lowercased())
            for key in [2, 6, 8] {
                if let child = image.message.reference(key) { try archive.reference(child, from: id, removing: true) }
            }
            // Thumbnails, source variants and traced paths describe the previous image.
            for key in [2, 4, 6, 8, 9, 10, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23] { fields.remove(key) }
            fields.setBytes(11, Self.reference(data))
            try archive.replace(id, with: fields, dataReferences: [data])
        }
        try writeCrop(picture, frame: shape.frame.points, rotation: shape.rotation, to: id)
    }

    private mutating func writeCrop(_ picture: SlideShape.Picture, frame: CGRect, rotation: Double, to id: UInt64) throws {
        let edges = [picture.cropLeft, picture.cropRight, picture.cropTop, picture.cropBottom]
        guard let image = archive[id], image.type == KeynoteType.image, let existing = archive.fields(id),
              edges.allSatisfy({ $0.isFinite && abs($0) <= 100 }),
              1 - picture.cropLeft - picture.cropRight > 0.001, 1 - picture.cropTop - picture.cropBottom > 0.001,
              frame.width > 0, frame.height > 0, rotation.isFinite else { throw KeynoteSaveError.unsupportedChange }
        let full = SlideShape.Picture.imageRect(frame: frame, picture: picture)
        let visible = frame.offsetBy(dx: -full.minX, dy: -full.minY)
        func setFrame(_ rect: CGRect, in fields: inout ProtoFields, angle: Double? = nil) {
            fields.update(1) { drawable in
                drawable.update(1) { geometry in
                    geometry.update(1) { $0.setFloat(1, Float(rect.minX)); $0.setFloat(2, Float(rect.minY)) }
                    geometry.update(2) { $0.setFloat(1, Float(rect.width)); $0.setFloat(2, Float(rect.height)) }
                    geometry.setVarint(3, (geometry.message.uint(3) ?? 0) | 3)
                    if let angle { geometry.setFloat(4, Float((-angle).truncatingRemainder(dividingBy: 360))) }
                }
            }
        }
        var fields = existing
        setFrame(full, in: &fields, angle: rotation)
        if let mask = image.message.reference(5) {
            guard let object = archive[mask], object.type == KeynoteType.mask || object.type == KeynoteType.shape else {
                throw KeynoteSaveError.unsupportedChange
            }
            if edges.allSatisfy({ $0 == 0 }), !object.message.has(2), !object.message.has(3) {
                fields.remove(5)
                try archive.reference(mask, from: id, removing: true)
            } else {
                try edit(mask) { setFrame(visible, in: &$0) }
            }
        } else if edges.contains(where: { $0 != 0 }) {
            var mask = ProtoFields()
            setFrame(visible, in: &mask)
            let child = try archive.append(KeynoteType.mask, fields: mask, near: id)
            fields.setBytes(5, Self.reference(child))
            try archive.reference(child, from: id)
        }
        try archive.replace(id, with: fields)
    }

    private mutating func editNotes(_ storage: UInt64, from old: String, to new: String) throws {
        guard let fields = archive.fields(storage) else { throw KeynoteSaveError.unsupportedChange }
        try archive.replace(storage, with: KeynoteTextEdit.editPlain(fields, from: old, to: new))
    }

    // MARK: - Objects

    private mutating func edit(_ identifier: UInt64, _ change: (inout ProtoFields) throws -> Void) throws {
        guard var fields = archive.fields(identifier) else { throw KeynoteSaveError.unsupportedChange }
        try change(&fields)
        try archive.replace(identifier, with: fields)
    }
}

private extension KeynoteEditor {
    mutating func insert(
        _ shape: SlideShape, original: Slide, origin: KeynoteSlideOrigin, sourceDrawables: [Int: UInt64]? = nil, depth: Int = 0
    ) throws -> UInt64 {
        if shape.link != nil {
            guard shape.link == .other, case .picture(let picture) = shape.kind, picture.media != nil else {
                throw KeynoteSaveError.unsupportedChange
            }
            if let source = shape.source {
                guard let root = XMLLite.fragment(source, namespaces: OOXML.namespaces),
                      let click = root.children.first?.firstDescendant(atPath: "cNvPr/hlinkClick"),
                      click.attribute("action")?.lowercased() == "ppaction://media", (click.attribute("id") ?? "").isEmpty else {
                    throw KeynoteSaveError.unsupportedChange
                }
            }
        }
        guard depth < 64, shape.effects.isEmpty, shape.reflection == nil, shape.scene3D == nil, shape.shape3D == nil,
              !shape.flipsHorizontally, !shape.flipsVertically else { throw KeynoteSaveError.unsupportedChange }
        if let source = shape.source, let old = original.shapes.first(where: { $0.source == source }),
           let drawable = (sourceDrawables ?? origin.drawables)[old.shapeID] {
            let picture = Self.pictureChange(from: old, to: shape)
            guard shape.text == old.text, shape.kind == old.kind || picture != nil, shape.geometry == old.geometry else {
                throw KeynoteSaveError.unsupportedChange
            }
            var copies: [UInt64: UInt64] = [:]
            let copy = try duplicate(drawable, mapping: &copies)
            if shape.altText != old.altText { try setDescription(shape.altText, on: copy) }
            if let picture {
                try writePicture(picture, from: old, to: shape, id: copy)
            } else {
                try transform(copy, from: old, to: shape)
            }
            try appearance(copy, from: old, to: shape)
            return copy
        }

        let frame = shape.frame.points
        var geometry = ProtoFields()
        geometry.update(1) { $0.setFloat(1, Float(frame.minX)); $0.setFloat(2, Float(frame.minY)) }
        geometry.update(2) { $0.setFloat(1, Float(frame.width)); $0.setFloat(2, Float(frame.height)) }
        geometry.setVarint(3, 3)
        geometry.setFloat(4, Float(-shape.rotation))
        var drawable = ProtoFields()
        drawable.setBytes(1, geometry.bytes)
        if let alt = shape.altText, !alt.isEmpty { drawable.setBytes(8, Array(alt.utf8)) }
        var fields = ProtoFields()
        if case .group(let group) = shape.kind {
            var children: [UInt64] = []
            for child in try Self.members(group, in: shape.frame) {
                children.append(try insert(child, original: original, origin: origin, sourceDrawables: sourceDrawables, depth: depth + 1))
            }
            fields.setBytes(1, drawable.bytes)
            fields.setRepeatedBytes(2, children.map(Self.reference))
            return try archive.append(KeynoteType.group, fields: fields, near: origin.slide, references: children)
        }
        if case .table(let table) = shape.kind {
            let id = try insertTable(table, near: origin.slide)
            fields.setBytes(1, drawable.bytes)
            fields.setBytes(2, Self.reference(id))
            return try archive.append(KeynoteType.table, fields: fields, near: origin.slide, references: [id])
        }
        if case .chart(let chart?) = shape.kind {
            let id = try chartStyle(chart, previous: nil, near: origin.slide)
            var info = ProtoFields()
            try Self.chartGrid(chart, into: &info)
            let styles = try chartProperties(chart, prior: nil, into: &info, near: origin.slide)
            info.setBytes(10, Self.reference(id))
            fields.setBytes(1, drawable.bytes)
            fields.setBytes(10_000, info.bytes)
            return try archive.append(KeynoteType.chart, fields: fields, near: origin.slide, references: [id] + styles)
        }
        if shape.name == "Dazzle.LiveCamera", case .shape = shape.kind {
            if let label = shape.text?.plainText { drawable.setBytes(8, Array(label.utf8)) }
            fields.setBytes(1, drawable.bytes)
            fields.setBool(30, true)
            return try archive.append(KeynoteType.movie, fields: fields, near: origin.slide)
        }
        if case .picture(let picture) = shape.kind, let media = picture.media {
            guard let path = media.path, let bytes = importedMedia[path], let ext = path.split(separator: ".").last,
                  (0...2_000_000).contains(media.trimStart), media.trimEnd == 0, media.fadeIn == 0, media.fadeOut == 0,
                  !media.playsFullScreen, !media.rewinds, !media.hidesWhenNotPlaying || media.isNarration,
                  !media.isNarration || (media.kind == .audio && media.playsAutomatically && frame.maxX <= 0),
                  media.volume.isFinite, picture.cropTop == 0, picture.cropBottom == 0,
                  picture.cropLeft == 0, picture.cropRight == 0 else { throw KeynoteSaveError.unsupportedChange }
            let file = try archive.insertMedia(bytes, extension: ext.lowercased(), movie: true)
            var files = [file]
            fields.setBytes(1, drawable.bytes)
            if media.trimStart > 0 { fields.setFloat(3, Float(media.trimStart)) }
            if media.isNarration { fields.setBool(27, true) }
            if media.playsAcrossSlides { fields.setBool(28, true) }
            fields.setFloat(7, media.isMuted ? 0 : Float(media.volume))
            fields.setBool(8, media.playsAutomatically)
            fields.setBool(9, media.kind == .audio)
            fields.setBytes(14, Self.reference(file))
            fields.setVarint(24, media.loops ? 1 : 0)
            if let poster = picture.imagePath {
                guard let image = importedMedia[poster], let suffix = poster.split(separator: ".").last else {
                    throw KeynoteSaveError.unsupportedChange
                }
                let data = try archive.insertMedia(image, extension: suffix.lowercased())
                files.append(data)
                fields.setBytes(media.kind == .audio ? 16 : 15, Self.reference(data))
            }
            return try archive.append(KeynoteType.movie, fields: fields, near: origin.slide, dataReferences: files)
        }
        if case .shape = shape.kind, shape.text?.hasEquation == true {
            fields.setBytes(1, drawable.bytes)
            let data = try writeEquation(shape, fields: &fields)
            return try archive.append(KeynoteType.image, fields: fields, near: origin.slide, dataReferences: [data])
        }
        if case .picture(let picture) = shape.kind, let path = picture.imagePath,
           let bytes = importedMedia[path], let ext = path.split(separator: ".").last {
            let data = try archive.insertMedia(bytes, extension: ext.lowercased())
            fields.setBytes(1, drawable.bytes)
            let cropped = picture.cropTop != 0 || picture.cropBottom != 0 || picture.cropLeft != 0 || picture.cropRight != 0
            if let path = picture.usdzPath {
                guard !cropped else { throw KeynoteSaveError.unsupportedChange }
                guard let bytes = importedMedia[path], bytes.starts(with: [80, 75, 3, 4]) else {
                    throw KeynoteSaveError.unsupportedChange
                }
                let model = try archive.insertMedia(bytes, extension: "usdz", movie: true)
                fields.update(200) {
                    $0.setBytes(1, Self.reference(model))
                    $0.setBytes(5, Self.reference(data))
                }
                fields.setBytes(15, Self.reference(data))
                return try archive.append(KeynoteType.movie, fields: fields, near: origin.slide, dataReferences: [model, data])
            }
            fields.setBytes(11, Self.reference(data))
            let image = try archive.append(KeynoteType.image, fields: fields, near: origin.slide, dataReferences: [data])
            if cropped { try writeCrop(picture, frame: frame, rotation: shape.rotation, to: image) }
            return image
        }
        guard case .shape = shape.kind, case .preset(let preset, let adjustments) = shape.geometry,
              shape.text?.hasEquation != true else { throw KeynoteSaveError.unsupportedChange }
        var base = ProtoFields()
        base.setBytes(1, drawable.bytes)
        if preset == "roundRect" {
            let radius = min(frame.width, frame.height) * CGFloat(adjustments["adj"] ?? 16667) / 100_000
            base.update(3) { $0.update(4) { $0.setVarint(1, 0); $0.setFloat(2, Float(radius)) } }
        } else if preset != "rect" {
            guard ["ellipse", "triangle", "diamond", "star5", "rightArrow", "wedgeRoundRectCallout"].contains(preset) else {
                throw KeynoteSaveError.unsupportedChange
            }
            let outline = PresetGeometry.path(preset, adjustments: adjustments, in: CGRect(origin: .zero, size: frame.size))
            guard !outline.isEmpty else { throw KeynoteSaveError.unsupportedChange }
            base.update(3) { $0.setBytes(5, Self.bezier(outline, size: frame.size)) }
        }
        fields.setBytes(1, base.bytes)
        fields.setBool(6, shape.isTextBox || shape.placeholder != nil)
        var references: [UInt64] = []
        if let text = shape.text {
            if let anchor = text.properties.anchor {
                var style = ProtoFields()
                style.update(1) { $0.setBytes(1, []) }
                style.update(11) { $0.setVarint(2, anchor == .center ? 1 : anchor == .bottom ? 2 : 0) }
                let styleID = try archive.append(KeynoteType.textShapeStyle, fields: style, near: origin.slide)
                fields.update(1) { $0.setBytes(2, Self.reference(styleID)) }
                references.append(styleID)
            }
            let id = try storeText(text, near: origin.slide)
            fields.setBytes(4, Self.reference(id))
            references.append(id)
        }
        let id = try archive.append(KeynoteType.shapeInfo, fields: fields, near: origin.slide, references: references)
        var blank = shape
        blank.fill = nil
        blank.line = nil
        blank.shadow = nil
        var styled = shape
        if styled.fill == nil, !styled.isTextBox, styled.placeholder == nil {
            let context = SlideStyleContext(presentation: source.original, slide: original)
            styled.fill = .solid(.rgb(context.color(.scheme("accent1")).hexValue))
        }
        try appearance(id, from: blank, to: styled)
        return id
    }

    private static func updateNumber(_ cell: inout [UInt8], value: String) throws {
        let unsupported = KeynoteSaveError.unsupportedChange
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cell[8] & 0x1f == 1 || cell[8] & 0x1f == 2, cell.count >= 20 else { throw unsupported }
        if cell[1] == 6 {
            guard cell[8] & 2 != 0, ["true", "false"].contains(text.lowercased()) else { throw unsupported }
            let bit = text.lowercased() == "true" ? 1.0 : 0.0
            withUnsafeBytes(of: bit.bitPattern.littleEndian) { cell.replaceSubrange(12..<20, with: $0) }
            return
        }
        guard let number = Double(text), number.isFinite else { throw unsupported }
        if cell[8] & 2 != 0 {
            withUnsafeBytes(of: number.bitPattern.littleEndian) { cell.replaceSubrange(12..<20, with: $0) }
            return
        }
        guard cell.count >= 28 else { throw unsupported }
        let parts = text.lowercased().split(separator: "e", omittingEmptySubsequences: false)
        guard parts.count <= 2, let power = Int(parts.count == 2 ? parts[1] : "0"), (-400...400).contains(power) else { throw unsupported }
        var mantissa = parts[0]
        if mantissa.first == "-" || mantissa.first == "+" { mantissa = mantissa.dropFirst() }
        let digits = mantissa.split(separator: ".", omittingEmptySubsequences: false)
        guard digits.count <= 2 else { throw unsupported }
        var significant = digits.joined().drop(while: { $0 == "0" })
        var exponent = power - (digits.count == 2 ? digits[1].count : 0)
        while significant.last == "0" { significant = significant.dropLast(); exponent += 1 }
        guard significant.count <= 34, significant.isEmpty || number != 0, (-300...308).contains(exponent) else { throw unsupported }
        var decimal = [UInt8](repeating: 0, count: 16)
        for digit in significant.utf8 {
            guard (48...57).contains(digit) else { throw unsupported }
            var carry = Int(digit - 48)
            for i in 0...14 {
                carry += 10 * Int(decimal[i])
                decimal[i] = UInt8(truncatingIfNeeded: carry)
                carry >>= 8
            }
        }
        decimal[14] |= UInt8(truncatingIfNeeded: (0x1820 + exponent) << 1)
        decimal[15] = UInt8((0x1820 + exponent) >> 7) | (text.first == "-" ? 128 : 0)
        cell.replaceSubrange(12..<28, with: decimal)
    }

    private struct TableList {
        var list = ProtoFields()
        var entries: [ProtoFields] = []
        var positions: [UInt64: Int] = [:]
        var references: [UInt64] = []
        var next: UInt64 = 1

        var segments: [(id: UInt64, start: Int, location: UInt64, length: UInt64)] = []
        var changed = false

        init() {}

        init(_ fields: ProtoFields, archive: KeynoteArchive, type: UInt64) throws {
            list = fields
            next = max(1, fields.uint(2) ?? 1)
            try load(fields)
            let parts = try fields.all(4).map { raw -> (UInt64, UInt64, UInt64) in
                guard let id = try ProtoFields(raw).uint(1), let segment = archive[id], segment.type == 6011,
                      segment.message.uint(1) == type, let range = segment.message.message(2),
                      let start = range.uint(1), let length = range.uint(2),
                      start <= UInt32.max, length <= UInt32.max else { throw KeynoteSaveError.unsupportedChange }
                return (id, start, length)
            }
            var end: UInt64 = 0
            var seen = Set<UInt64>()
            for (id, location, length) in parts.sorted(by: { $0.1 < $1.1 }) {
                guard location >= end, seen.insert(id).inserted, let segment = archive.fields(id) else {
                    throw KeynoteSaveError.unsupportedChange
                }
                end = location + length
                segments.append((id, entries.count, location, length))
                try load(segment, range: location..<end)
            }
            if let last = segments.last { next = max(next, last.location) }
        }

        private mutating func load(_ fields: ProtoFields, range: Range<UInt64>? = nil) throws {
            for raw in fields.all(3) {
                let entry = try ProtoFields(raw)
                guard let key = entry.uint(1), key < UInt64(UInt32.max), positions[key] == nil,
                      range?.contains(key) != false else { throw KeynoteSaveError.unsupportedChange }
                next = max(next, key + 1)
                positions[key] = entries.count
                entries.append(entry)
            }
        }

        mutating func releaseString(_ bytes: ArraySlice<UInt8>) throws {
            let key = bytes.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard let old = positions[key] else { throw KeynoteSaveError.unsupportedChange }
            if let count = entries[old].uint(2), count > 0 {
                entries[old].setVarint(2, count - 1)
                changed = true
            }
        }

        mutating func addString(_ value: String) throws -> [UInt8] {
            guard next < UInt32.max else { throw KeynoteSaveError.unsupportedChange }
            var entry = ProtoFields()
            entry.setVarint(1, next)
            entry.setVarint(2, 1)
            entry.setBytes(3, Array(value.utf8))
            entries.append(entry)
            changed = true
            defer { next += 1 }
            return withUnsafeBytes(of: UInt32(next).littleEndian) { Array($0) }
        }

        mutating func finish(type: UInt64 = 8) -> ProtoFields {
            list.setVarint(1, type)
            list.setVarint(2, next)
            list.setRepeatedBytes(3, entries.prefix(segments.first?.start ?? entries.count).map(\.bytes))
            return list
        }
    }

    private static func formatted(_ body: TextBody) -> Bool {
        body.paragraphs.contains { paragraph in
            paragraph.properties.alignment != nil || paragraph.runs.contains { run in
                let style = run.properties
                return style.isBold == true || style.isItalic == true || style.isUnderlined == true ||
                    style.isStruckThrough == true || style.size != nil || style.latinFont != nil || style.fill != nil
            }
        }
    }

    private mutating func storeText(_ text: TextBody, near owner: UInt64) throws -> UInt64 {
        var storage = ProtoFields()
        storage.setBytes(3, Array(text.plainText.utf8))
        let id = try archive.append(KeynoteType.storage, fields: storage, near: owner)
        var plain = text
        for i in plain.paragraphs.indices {
            plain.paragraphs[i].properties = ParagraphProperties()
            for j in plain.paragraphs[i].runs.indices { plain.paragraphs[i].runs[j].properties = RunProperties() }
        }
        if !text.plainText.isEmpty { try restyle(id, fields: storage, from: plain, to: text) }
        return id
    }

    private mutating func richCell(_ body: TextBody, at row: Int, column: Int, near owner: UInt64,
                                   list: inout TableList, replacing key: UInt64? = nil, old: TextBody? = nil) throws -> UInt32 {
        let unsupported = KeynoteSaveError.unsupportedChange
        guard row < 65536, column < 65536, list.next < UInt64(UInt32.max), !body.hasEquation else { throw unsupported }
        let storage: UInt64
        var payload = ProtoFields()
        if let key, let old {
            guard let position = list.positions[key] else { throw unsupported }
            let entry = list.entries[position]
            guard let payloadID = entry.nested(9)?.uint(1) ?? entry.nested(4)?.uint(1),
                  let fields = archive.fields(payloadID), let parent = fields.nested(1)?.uint(1),
                  let original = archive.fields(parent), !fields.has(2) else { throw unsupported }
            if let count = entry.uint(2), count > 0 { list.entries[position].setVarint(2, count - 1) }
            var mapping: [UInt64: UInt64] = [:]
            storage = try duplicate(parent, mapping: &mapping)
            if old.plainText == body.plainText {
                try restyle(storage, fields: original, from: old, to: body)
            } else {
                let edited = try KeynoteTextEdit.edit(original, from: old, to: body)
                try archive.replace(storage, with: edited)
            }
            payload = fields
        } else {
            storage = try storeText(body, near: owner)
        }
        payload.setBytes(1, Self.reference(storage))
        let packed = UInt32(row) << 16 | UInt32(column)
        payload.update(3) { $0.replace(1, wireType: 5, with: [withUnsafeBytes(of: packed.littleEndian) { Array($0) }]) }
        let id = try archive.append(6218, fields: payload, near: owner, references: [storage])
        let index = list.next
        list.next += 1
        var entry = ProtoFields()
        entry.setVarint(1, index)
        entry.setVarint(2, 1)
        entry.setBytes(9, Self.reference(id))
        list.entries.append(entry)
        list.references.append(id)
        return UInt32(index)
    }

    private mutating func writeList(_ list: inout TableList, type: UInt64, field: Int, model: UInt64) throws {
        guard list.changed || !list.references.isEmpty else { return }
        for (index, part) in list.segments.enumerated() {
            guard var segment = archive.fields(part.id) else { throw KeynoteSaveError.unsupportedChange }
            let last = index == list.segments.count - 1
            let end = last ? list.entries.count : list.segments[index + 1].start
            let bytes = list.entries[part.start..<end].map(\.bytes)
            if bytes == segment.all(3) { continue }
            if last, list.next > part.location + part.length {
                segment.update(2) { $0.setVarint(2, list.next - part.location) }
            }
            segment.setRepeatedBytes(3, bytes)
            try archive.replace(part.id, with: segment)
        }
        if let id = archive[model]?.message.message(4)?.reference(field) {
            try archive.replace(id, with: list.finish(type: type))
            for child in list.references { try archive.reference(child, from: list.segments.last?.id ?? id) }
        } else {
            let id = try archive.append(6005, fields: list.finish(type: type), near: model, references: list.references)
            try archive.reference(id, from: model)
            try edit(model) { $0.update(4) { $0.setBytes(field, Self.reference(id)) } }
        }
    }

    private mutating func cellFill(_ fill: Fill?, cell: inout [UInt8], row: Int, column: Int,
                                   model: UInt64, list: inout TableList) throws {
        let unsupported = KeynoteSaveError.unsupportedChange
        guard let message = archive[model]?.message, list.next < UInt64(UInt32.max) else { throw unsupported }
        let flags = cell[8]
        let index = 12 + (flags & 1 == 0 ? 0 : 16) + (flags & 6).nonzeroBitCount * 8 + (flags & 24).nonzeroBitCount * 4
        guard index <= cell.count else { throw unsupported }
        let parent: UInt64?
        if flags & 32 != 0 {
            guard index + 4 <= cell.count else { throw unsupported }
            let key = cell[index..<(index + 4)].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard let i = list.positions[key], let style = list.entries[i].nested(4)?.uint(1) else { throw unsupported }
            if let count = list.entries[i].uint(2), count > 0 { list.entries[i].setVarint(2, count - 1) }
            parent = style
            cell.removeSubrange(index..<(index + 4))
        } else {
            let header = row < (message.int(9) ?? 0)
            let footer = row >= (message.int(6) ?? 0) - (message.int(11) ?? 0)
            let first = column < (message.int(10) ?? 0)
            parent = message.reference(header ? 19 : footer ? 21 : first ? 20 : 18)
        }
        var properties = ProtoFields()
        var data: [UInt64] = []
        properties.setBytes(1, try fillBytes(fill ?? Fill.none, data: &data))
        guard data.isEmpty else { throw unsupported }
        let id = try style(KeynoteType.cellStyle, parent: parent, properties: properties, key: 11, owner: model)
        var entry = ProtoFields()
        entry.setVarint(1, list.next)
        entry.setVarint(2, 1)
        entry.setBytes(4, Self.reference(id))
        list.entries.append(entry)
        list.references.append(id)
        cell[8] |= 32
        withUnsafeBytes(of: UInt32(list.next).littleEndian) { cell.insert(contentsOf: $0, at: index) }
        list.next += 1
    }

    private mutating func resizeHeaders(_ ids: [UInt64], visible: [Int], sizes: [Int], previous: [Int], bucketSize: Int, count: Int) throws {
        guard sizes != previous else { return }
        guard sizes.count == previous.count, bucketSize > 0, !ids.isEmpty, sizes.allSatisfy({ $0 > 0 }) else {
            throw KeynoteSaveError.unsupportedChange
        }
        guard visible.count == sizes.count else { throw KeynoteSaveError.unsupportedChange }
        var changed = Dictionary(uniqueKeysWithValues: sizes.indices.filter { sizes[$0] != previous[$0] }.map { (visible[$0], sizes[$0]) })
        var buckets = try ids.map { id -> [ProtoFields] in
            guard let fields = archive.fields(id) else { throw KeynoteSaveError.unsupportedChange }
            return try fields.all(2).map { try ProtoFields($0) }
        }
        for i in buckets.indices {
            for j in buckets[i].indices {
                guard let key = buckets[i][j].uint(1), let index = Int(exactly: key),
                      let size = changed.removeValue(forKey: index) else { continue }
                buckets[i][j].setFloat(2, Float(size) / 12700)
            }
        }
        for (index, size) in changed.sorted(by: { $0.key < $1.key }) {
            let bucket = index / bucketSize
            guard buckets.indices.contains(bucket) else { throw KeynoteSaveError.unsupportedChange }
            var header = ProtoFields()
            header.setVarint(1, UInt64(index))
            header.setFloat(2, Float(size) / 12700)
            header.setVarint(3, 0)
            header.setVarint(4, UInt64(count))
            buckets[bucket].append(header)
        }
        for i in ids.indices {
            let sorted = buckets[i].sorted { ($0.uint(1) ?? 0) < ($1.uint(1) ?? 0) }
            try edit(ids[i]) { $0.setRepeatedBytes(2, sorted.map(\.bytes)) }
        }
    }

    private static func updateOlderCell(_ cell: inout [UInt8], value: String, strings: inout TableList) throws {
        let unsupported = KeynoteSaveError.unsupportedChange
        guard cell.count >= 12, (2...4).contains(cell[0]) else { throw unsupported }
        let type = cell[cell[0] == 4 ? 1 : 2]
        let flags = cell[4..<8].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        // Leave the original style keys and packed layout in place.
        guard flags & ~0xB2 == 0 else { throw unsupported }
        let offset = 12 + (flags & 0x82).nonzeroBitCount * 4
        switch (type, flags & 0x30) {
        case (3, 0x10):
            guard cell.count == offset + 4 else { throw unsupported }
            try strings.releaseString(cell[offset...])
            cell.replaceSubrange(offset..., with: try strings.addString(value))
        case (2, 0x20), (6, 0x20), (10, 0x20):
            guard cell.count == offset + 8 else { throw unsupported }
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let number: Double
            if type == 6 {
                guard ["true", "false"].contains(text.lowercased()) else { throw unsupported }
                number = text.lowercased() == "true" ? 1 : 0
            } else {
                guard let parsed = Double(text), parsed.isFinite else { throw unsupported }
                number = parsed
            }
            withUnsafeBytes(of: number.bitPattern.littleEndian) { cell.replaceSubrange(offset..., with: $0) }
        default: throw unsupported
        }
    }

    private static func tableMerges(_ table: SlideTable) throws -> [[UInt8]] {
        let rows = table.rows.count, columns = table.columnCount
        var merges: [[UInt8]] = []
        var covered = Set<Int>()
        for (r, row) in table.rows.enumerated() {
            for (c, cell) in row.cells.enumerated() {
                let position = r * columns + c
                if cell.isMerged {
                    guard covered.contains(position) else { throw KeynoteSaveError.unsupportedChange }
                    continue
                }
                guard (1...rows - r).contains(cell.rowSpan), (1...columns - c).contains(cell.columnSpan),
                      !covered.contains(position) else { throw KeynoteSaveError.unsupportedChange }
                if cell.rowSpan == 1 && cell.columnSpan == 1 { continue }
                for y in r..<(r + cell.rowSpan) {
                    for x in c..<(c + cell.columnSpan) where x != c || y != r {
                        let member = table.rows[y].cells[x]
                        guard member.isHorizontalMerge == (x != c), member.isVerticalMerge == (y != r),
                              covered.insert(y * columns + x).inserted else { throw KeynoteSaveError.unsupportedChange }
                    }
                }
                var range = ProtoFields()
                func packed(_ value: Int) -> [UInt8] {
                    withUnsafeBytes(of: UInt32(value).littleEndian) { Array($0) }
                }
                range.update(1) { $0.replace(1, wireType: 5, with: [packed(r << 16 | c)]) }
                range.update(2) { $0.replace(1, wireType: 5, with: [packed(cell.columnSpan << 16 | cell.rowSpan)]) }
                merges.append(range.bytes)
            }
        }
        return merges
    }

    private struct TableAxis {
        let origins: [Int?]
        let destinations: [Int?]
        let visible: [Int]
        let sizes: [Double]

        init(_ original: [(size: Double, hidden: Bool)], mapping: [Int?], dimensions: [Int]) throws {
            let shown = original.indices.filter { !original[$0].hidden }
            var from: [Int?] = [], positions: [Int] = [], points: [Double] = []
            var next = 0
            func keepHidden(until end: Int) {
                for index in next..<end where original[index].hidden {
                    from.append(index)
                    points.append(original[index].size)
                }
                next = end
            }
            guard mapping.count == dimensions.count, !mapping.isEmpty else { throw KeynoteSaveError.unsupportedChange }
            for (index, source) in mapping.enumerated() {
                var previous: Int?
                if let source {
                    guard shown.indices.contains(source), shown[source] >= next else { throw KeynoteSaveError.unsupportedChange }
                    previous = shown[source]
                    keepHidden(until: shown[source])
                    next += 1
                }
                guard dimensions[index] > 0 else { throw KeynoteSaveError.unsupportedChange }
                positions.append(from.count)
                from.append(previous)
                points.append(Double(dimensions[index]) / 12700)
            }
            keepHidden(until: original.count)
            guard from.count <= KeynoteTable.maximumCells else { throw KeynoteSaveError.unsupportedChange }
            origins = from
            var to = [Int?](repeating: nil, count: original.count)
            for (index, origin) in from.enumerated() {
                if let origin { to[origin] = index }
            }
            destinations = to
            visible = positions
            sizes = points
        }

        func headers(from buckets: [ProtoFields], count: Int) throws -> [[UInt8]] {
            var old: [Int: ProtoFields] = [:]
            for bucket in buckets {
                for bytes in bucket.all(2) {
                    let header = try ProtoFields(bytes)
                    guard let index = header.message.int(1), old[index] == nil else { throw KeynoteSaveError.unsupportedChange }
                    old[index] = header
                }
            }
            return origins.indices.map { index in
                var header = origins[index].flatMap { old[$0] } ?? ProtoFields()
                header.setVarint(1, UInt64(index))
                header.setFloat(2, Float(sizes[index]))
                if !header.has(3) { header.setVarint(3, 0) }
                header.setVarint(4, UInt64(count))
                return header.bytes
            }
        }
    }

    private mutating func writeHeaders(_ headers: [[UInt8]], size: Int, near owner: UInt64, existing: [UInt64] = []) throws -> [UInt64] {
        var ids: [UInt64] = []
        for start in stride(from: 0, to: headers.count, by: size) {
            let index = start / size
            var bucket = ProtoFields()
            if existing.indices.contains(index) {
                guard let fields = archive.fields(existing[index]) else { throw KeynoteSaveError.unsupportedChange }
                bucket = fields
            }
            bucket.setVarint(1, UInt64(size))
            bucket.setRepeatedBytes(2, Array(headers[start..<min(headers.count, start + size)]))
            if existing.indices.contains(index) {
                try archive.replace(existing[index], with: bucket)
                ids.append(existing[index])
            } else {
                ids.append(try archive.append(6006, fields: bucket, near: owner))
            }
        }
        return ids
    }

    private mutating func writeTiles(_ rows: [ProtoFields], width: Int, size: Int, near owner: UInt64,
                                     existing: [Int: ProtoFields] = [:]) throws -> [ProtoFields] {
        var entries: [ProtoFields] = []
        for start in stride(from: 0, to: rows.count, by: size) {
            let index = start / size
            var entry = existing[index] ?? ProtoFields()
            let id = entry.message.reference(2)
            var tile = id.flatMap { archive.fields($0) } ?? ProtoFields()
            let block = rows[start..<min(start + size, rows.count)]
            var count = 0
            let records = block.enumerated().map { local, row in
                var record = row
                record.setVarint(1, UInt64(local))
                count += record.message.int(2) ?? 0
                return record.bytes
            }
            tile.setVarint(1, UInt64(width - 1))
            tile.setVarint(2, UInt64(block.count - 1))
            tile.setVarint(3, UInt64(count))
            tile.setVarint(4, UInt64(block.count))
            tile.setRepeatedBytes(5, records)
            tile.setVarint(6, 5)
            tile.setBool(7, true)
            if let id {
                try archive.replace(id, with: tile)
            } else {
                let child = try archive.append(6002, fields: tile, near: owner)
                entry.setVarint(1, UInt64(index))
                entry.setBytes(2, Self.reference(child))
            }
            entries.append(entry)
        }
        return entries
    }

    private struct FormulaMove {
        let columns: TableAxis
        let rows: TableAxis
        let old: TableCellPosition
        let new: TableCellPosition
        private let unsupported = KeynoteSaveError.unsupportedChange

        private enum ReferenceIssue: Error { case deleted }

        private func source(_ node: ProtoFields, field: Int, before: Int) throws -> Int {
            guard let coordinate = node.nested(field), let raw = coordinate.uint(1), raw <= UInt32.max else { throw unsupported }
            let offset = Int(raw >> 1) ^ -Int(raw & 1)
            return offset + (coordinate.uint(2) == 1 ? 0 : before)
        }

        private func set(_ node: inout ProtoFields, field: Int, target: Int, after: Int) throws {
            guard var coordinate = node.nested(field) else { throw unsupported }
            let value = target - (coordinate.uint(2) == 1 ? 0 : after)
            coordinate.setVarint(1, UInt64(value < 0 ? -2 * value - 1 : 2 * value))
            node.setBytes(field, coordinate.bytes)
        }

        private func interval(_ a: Int, _ b: Int, axis: TableAxis) throws -> (Int, Int) {
            guard axis.destinations.indices.contains(a), axis.destinations.indices.contains(b) else { throw unsupported }
            let kept = axis.destinations[min(a, b)...max(a, b)]
            guard case let first?? = kept.first(where: { $0 != nil }),
                  case let last?? = kept.last(where: { $0 != nil }) else { throw ReferenceIssue.deleted }
            return a <= b ? (first, last) : (last, first)
        }

        private func references(_ nodes: inout [ProtoFields]) throws {
            for field in [26, 27] {
                let axis = field == 26 ? columns : rows
                let before = field == 26 ? old.column : old.row
                let after = field == 26 ? new.column : new.row
                let specified = nodes.indices.filter { nodes[$0].has(field) }
                guard !specified.isEmpty else { continue }
                let a = try source(nodes[specified[0]], field: field, before: before)
                let b = specified.count > 1 ? try source(nodes[specified[1]], field: field, before: before) : a
                let (first, last) = try interval(a, b, axis: axis)
                try set(&nodes[specified[0]], field: field, target: first, after: after)
                if specified.count > 1 { try set(&nodes[specified[1]], field: field, target: last, after: after) }
            }
        }

        private func ranges(_ tract: inout ProtoFields, field: Int, axis: TableAxis, before: Int, after: Int) throws {
            guard tract.has(field) || tract.has(field + 2) else { return }
            for key in [field, field + 2] where tract.has(key) {
                let absolute = key > 2
                let parts = try tract.all(key).compactMap { raw -> [UInt8]? in
                    var range = try ProtoFields(raw)
                    guard let start = range.uint(1) else { throw unsupported }
                    let end = range.uint(2) ?? start
                    let whole: UInt64 = field == 1 ? 0x7fff : 0x7fffffff
                    if absolute && start == whole && end == whole { return raw }
                    func resolve(_ n: UInt64) -> Int {
                        absolute ? Int(clamping: n) : before + Int(Int32(truncatingIfNeeded: n))
                    }
                    let lower = resolve(start), upper = resolve(end)
                    guard axis.destinations.indices.contains(lower), axis.destinations.indices.contains(upper), lower <= upper else {
                        throw unsupported
                    }
                    let first: Int, last: Int
                    do { (first, last) = try interval(lower, upper, axis: axis) }
                    catch ReferenceIssue.deleted { return nil }
                    func encode(_ index: Int) -> UInt64 { UInt64(bitPattern: Int64(absolute ? index : index - after)) }
                    range.setVarint(1, encode(first))
                    if range.has(2) { range.setVarint(2, encode(last)) }
                    return range.bytes
                }
                tract.setRepeatedBytes(key, parts)
            }
            if !tract.has(field) && !tract.has(field + 2) { throw ReferenceIssue.deleted }
        }

        private func rewrite(_ array: inout ProtoFields, depth: Int = 0) throws {
            guard depth < 32, array.has(1) else { throw unsupported }
            let input = try array.all(1).map { try ProtoFields($0) }
            guard !input.isEmpty else { throw unsupported }
            for node in input where [15, 16, 28, 30, 38, 39, 44].contains(where: node.has) { throw unsupported }
            var nodes: [[UInt8]] = []
            var index = 0
            while index < input.count {
                var node = input[index]
                index += 1
                guard let type = node.uint(1) else { throw unsupported }
                do {
                    switch type {
                    case 1...25, 29...35, 46, 52...57, 69, 70: break
                    case 26:
                        guard var nested = node.nested(14) else { throw unsupported }
                        try rewrite(&nested, depth: depth + 1)
                        node.setBytes(14, nested.bytes)
                    case 36:
                        var endpoints = [node]
                        if index + 1 < input.count, input[index].uint(1) == 36, input[index + 1].uint(1) == 29 {
                            endpoints.append(input[index])
                            index += 2
                        }
                        guard endpoints.allSatisfy({ $0.has(26) || $0.has(27) }) else { throw unsupported }
                        try references(&endpoints)
                        nodes += endpoints.map(\.bytes)
                        if endpoints.count == 2 { nodes.append(input[index - 1].bytes) }
                        continue
                    case 67:
                        guard var tract = node.nested(40), (1...4).contains(where: tract.has) else { throw unsupported }
                        try ranges(&tract, field: 1, axis: columns, before: old.column, after: new.column)
                        try ranges(&tract, field: 2, axis: rows, before: old.row, after: new.row)
                        node.setBytes(40, tract.bytes)
                    default: throw unsupported
                    }
                } catch ReferenceIssue.deleted {
                    node = ProtoFields()
                    node.setVarint(1, 30)
                }
                nodes.append(node.bytes)
            }
            array.setRepeatedBytes(1, nodes)
        }

        func apply(_ formula: inout ProtoFields) throws {
            guard var nodes = formula.nested(1), ![7, 8, 9].contains(where: formula.has),
                  formula.uint(4) != 1, formula.uint(5) != 1 else { throw unsupported }
            try rewrite(&nodes)
            formula.setBytes(1, nodes.bytes)
            if formula.has(2) { formula.setVarint(2, UInt64(new.column)) }
            if formula.has(3) { formula.setVarint(3, UInt64(new.row)) }
        }
    }

    private static func formulaPointer(_ cell: [UInt8]) throws -> (Int, UInt64) {
        let flags = Int(cell[8]) | Int(cell[9] & 1) << 8
        let at = 12 + (flags & 1 == 0 ? 0 : 16) + (flags & 6).nonzeroBitCount * 8 + (flags >> 3).nonzeroBitCount * 4
        guard at + 4 <= cell.count else { throw KeynoteSaveError.unsupportedChange }
        let key = cell[at..<(at + 4)].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        return (at, key)
    }

    private static func editFormula(_ cell: inout [UInt8], list: inout TableList, move: FormulaMove?) throws {
        guard cell[9] & 2 != 0 else { return }
        let (at, key) = try formulaPointer(cell)
        guard let i = list.positions[key], var formula = list.entries[i].nested(5),
              let count = list.entries[i].uint(2), count > 0 else { throw KeynoteSaveError.unsupportedChange }
        guard let move else {
            list.entries[i].setVarint(2, count - 1)
            list.changed = true
            return
        }
        let original = formula.bytes
        try move.apply(&formula)
        guard original != formula.bytes else { return }
        if count == 1 {
            list.entries[i].setBytes(5, formula.bytes)
        } else {
            guard list.next < UInt32.max else { throw KeynoteSaveError.unsupportedChange }
            var entry = list.entries[i]
            list.entries[i].setVarint(2, count - 1)
            entry.setVarint(1, list.next)
            entry.setVarint(2, 1)
            entry.setBytes(5, formula.bytes)
            list.entries.append(entry)
            withUnsafeBytes(of: UInt32(list.next).littleEndian) { cell.replaceSubrange(at..<(at + 4), with: $0) }
            list.next += 1
        }
        list.changed = true
    }

    private mutating func reshapeTable(_ id: UInt64, from prior: SlideTable, to table: SlideTable) throws -> SlideTable {
        let unsupported = KeynoteSaveError.unsupportedChange
        guard let model = archive[id]?.message, let store = model.message(4), let layout = KeynoteTable.layout(model, archive: archive),
              layout.visibleRows.count == prior.rows.count, layout.visibleColumns.count == prior.columnCount,
              table.rows.allSatisfy({ $0.cells.count == table.columnCount }),
              let rowStore = store.message(1), let columnBucket = store.reference(2), let columnFields = archive.fields(columnBucket),
              let tiles = archive.fields(id)?.nested(4)?.nested(3),
              ![34, 35, 38, 39, 44, 45, 46, 49].contains(where: model.has),
              ![12, 18, 19, 20, 21].contains(where: { field in
                  guard let ref = store.reference(field) else { return false }
                  guard let list = archive[ref]?.message else { return true }
                  return list.has(3) || list.has(4)
              }) else { throw unsupported }
        for field in [9, 10] {
            let nodes = store.message(field)?.messages(1) ?? []
            guard nodes.count <= 1, nodes.allSatisfy({ $0.int(1) == 0 && $0.int(2) == 0 }) else { throw unsupported }
        }
        let rows = try TableAxis(layout.rows, mapping: table.rows.map(\.sourceIndex), dimensions: table.rows.map(\.height))
        let columns = try TableAxis(layout.columns, mapping: table.sourceColumns, dimensions: table.columnWidths)
        let height = rows.origins.count, width = columns.origins.count
        let tileSize = tiles.message.int(2) ?? 256
        let bucketSize = rowStore.int(1) ?? 256
        let rowBuckets = rowStore.references(2)
        guard width <= 256, height <= KeynoteTable.maximumCells / width,
              (1...KeynoteTable.maximumCells).contains(tileSize), (1...65_536).contains(bucketSize),
              Set(rowBuckets).count == rowBuckets.count, !rowBuckets.contains(columnBucket) else { throw unsupported }
        let merges = try Self.tableMerges(table)
        if let map = store.reference(13) {
            guard !model.has(47), height == table.rows.count, width == table.columnCount,
                  archive[map]?.type == 6144 else { throw unsupported }
            try edit(map) { $0.setRepeatedBytes(1, merges) }
        } else if model.has(47) {
            guard height == table.rows.count, width == table.columnCount,
                  let list = archive.fields(id)?.nested(47)?.nested(2), list.all(3).count == layout.spans.count else { throw unsupported }
            var pairs: [[UInt8]] = []
            var remaining = Set(layout.spans.keys)
            for raw in list.all(3) {
                var pair = try ProtoFields(raw)
                guard let formula = pair.nested(2), let nodes = formula.nested(1), nodes.all(1).count == 1,
                      let tract = nodes.nested(1)?.nested(40) else { throw unsupported }
                func start(_ key: Int) throws -> Int {
                    if let first = tract.nested(key + 2)?.message.int(1) { return first }
                    guard let offset = tract.nested(key)?.message.int(1) else { throw unsupported }
                    let (first, overflow) = offset.addingReportingOverflow(formula.message.int(key + 1) ?? 0)
                    guard !overflow else { throw unsupported }
                    return first
                }
                let origin = try [start(2), start(1)]
                guard remaining.remove(origin) != nil, let span = layout.spans[origin] else { throw unsupported }
                let ys = rows.origins.indices.filter { (rows.origins[$0] ?? -1) >= origin[0] && (rows.origins[$0] ?? -1) < origin[0] + span.rowSpan }
                let xs = columns.origins.indices.filter { (columns.origins[$0] ?? -1) >= origin[1] && (columns.origins[$0] ?? -1) < origin[1] + span.columnSpan }
                guard let top = ys.first, let left = xs.first else { continue }
                let cell = table.rows[top].cells[left]
                if cell.columnSpan == 1 && cell.rowSpan == 1 { continue }
                guard !cell.isMerged else { throw unsupported }
                pair.update(2) { $0.update(1) { $0.update(1) { $0.update(40) { value in
                    for field in 1...4 { value.remove(field) }
                    value.update(3) { $0.setVarint(1, UInt64(left)); $0.setVarint(2, UInt64(left + cell.columnSpan - 1)) }
                    value.update(4) { $0.setVarint(1, UInt64(top)); $0.setVarint(2, UInt64(top + cell.rowSpan - 1)) }
                } } } }
                pairs.append(pair.bytes)
            }
            guard pairs.count == merges.count else { throw unsupported }
            try edit(id) { $0.update(47) { $0.update(2) { $0.setRepeatedBytes(3, pairs) } } }
        } else if !merges.isEmpty { throw unsupported }

        var records: [Int: ProtoFields] = [:]
        var cells: [TableCellPosition: [UInt8]] = [:]
        var entries: [Int: ProtoFields] = [:]
        var tileIDs = Set<UInt64>()
        for bytes in tiles.all(1) {
            let entry = try ProtoFields(bytes)
            guard let index = entry.message.int(1), (0...KeynoteTable.maximumCells / tileSize).contains(index),
                  entries[index] == nil, let tileID = entry.message.reference(2), tileIDs.insert(tileID).inserted,
                  archive[tileID]?.type == 6002, let tile = archive.fields(tileID), (tile.uint(6) ?? 5) == 5 else { throw unsupported }
            entries[index] = entry
            for raw in tile.all(5) {
                let record = try ProtoFields(raw)
                guard let local = record.message.int(1), (0..<tileSize).contains(local) else { throw unsupported }
                let row = index * tileSize + local
                guard layout.rows.indices.contains(row), records[row] == nil,
                      record.all(3).last?.isEmpty != false, let data = record.all(6).last,
                      let offsets = record.all(7).last, offsets.count.isMultiple(of: 2), offsets.count <= 131072 else { throw unsupported }
                records[row] = record
                let scale = record.uint(8) == 1 ? 4 : 1
                var end = data.count
                for column in (0..<(offsets.count / 2)).reversed() {
                    let offset = Int(offsets[2 * column]) | Int(offsets[2 * column + 1]) << 8
                    if offset == 65535 { continue }
                    let start = offset * scale
                    guard layout.columns.indices.contains(column), start + 12 <= end, data[start] == 5,
                          data[start + 9] & 0x0c == 0 else { throw unsupported }
                    cells[.init(row: row, column: column)] = Array(data[start..<end])
                    end = start
                }
                guard end == 0 else { throw unsupported }
            }
        }
        var baseline = prior
        baseline.rows = table.rows
        baseline.columnWidths = table.columnWidths
        baseline.sourceColumns = table.sourceColumns
        var anchors: [TableCellPosition: TableCellPosition] = [:]
        for (r, row) in table.rows.enumerated() {
            for (c, cell) in row.cells.enumerated() where !cell.isMerged {
                if let y = row.sourceIndex, let x = table.sourceColumns[c] {
                    let original = prior.anchor(of: .init(row: y, column: x))
                    guard var old = prior.cell(at: original) else { throw unsupported }
                    old.rowSpan = cell.rowSpan
                    old.columnSpan = cell.columnSpan
                    baseline.rows[r].cells[c] = old
                    anchors[.init(row: rows.visible[r], column: columns.visible[c])] =
                        .init(row: layout.visibleRows[original.row], column: layout.visibleColumns[original.column])
                } else {
                    if cell.text?.plainText.isEmpty == false { baseline.rows[r].cells[c].text = nil }
                    baseline.rows[r].cells[c].fill = nil
                }
            }
        }
        func load(_ field: Int, type: UInt64) throws -> TableList {
            guard let ref = store.reference(field), let fields = archive.fields(ref) else { return TableList() }
            return try TableList(fields, archive: archive, type: type)
        }
        var rich = try load(17, type: 8)
        var strings = try load(4, type: 1)
        var styles = try load(5, type: 4)
        var formulas = try load(6, type: 3)
        var uses: [UInt64: UInt64] = [:]
        for cell in cells.values where cell[9] & 2 != 0 {
            let (_, key) = try Self.formulaPointer(cell)
            uses[key, default: 0] += 1
        }
        for (key, count) in uses {
            guard let i = formulas.positions[key], formulas.entries[i].uint(2) == count else { throw unsupported }
        }
        var output: [ProtoFields] = []
        for r in 0..<height {
            var record = rows.origins[r].flatMap { records[$0] } ?? ProtoFields()
            var buffer: [UInt8] = []
            var offsets = [UInt8](repeating: 255, count: 512)
            let scale = (record.uint(8) ?? tiles.uint(3)) == 1 ? 4 : 1
            var count = 0
            for c in 0..<width {
                var origin = anchors[.init(row: r, column: c)]
                if origin == nil, let y = rows.origins[r], let x = columns.origins[c] { origin = .init(row: y, column: x) }
                guard let origin, var cell = cells.removeValue(forKey: origin) else { continue }
                let move = FormulaMove(columns: columns, rows: rows, old: origin, new: .init(row: r, column: c))
                try Self.editFormula(&cell, list: &formulas, move: move)
                if cell[8] & 16 != 0 {
                    guard cell[8] & 15 == 0, cell.count >= 16 else { throw unsupported }
                    let key = cell[12..<16].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                    guard let index = rich.positions[key], let payload = rich.entries[index].nested(9)?.uint(1) ?? rich.entries[index].nested(4)?.uint(1),
                          rich.entries[index].uint(2) == 1, archive[payload]?.type == 6218 else { throw unsupported }
                    try edit(payload) { fields in
                        fields.update(3) { $0.replace(1, wireType: 5, with: [withUnsafeBytes(of: UInt32(r << 16 | c).littleEndian) { Array($0) }]) }
                    }
                }
                guard buffer.count.isMultiple(of: scale), buffer.count / scale < 65535 else { throw unsupported }
                let offset = buffer.count / scale
                offsets[c * 2] = UInt8(truncatingIfNeeded: offset)
                offsets[c * 2 + 1] = UInt8(offset >> 8)
                buffer += cell
                count += 1
            }
            record.setVarint(2, UInt64(count))
            record.setBytes(3, [])
            record.setBytes(4, [])
            record.setVarint(5, 5)
            record.setBytes(6, buffer)
            record.setBytes(7, offsets)
            record.setBool(8, scale == 4)
            output.append(record)
        }
        for var cell in cells.values {
            try Self.editFormula(&cell, list: &formulas, move: nil)
            var index = 12 + (cell[8] & 1 == 0 ? 0 : 16) + (cell[8] & 6).nonzeroBitCount * 8
            for bit in [8, 16, 32, 64] where Int(cell[8]) & bit != 0 {
                guard index + 4 <= cell.count else { throw unsupported }
                let bytes = cell[index..<(index + 4)]
                switch bit {
                case 8: try strings.releaseString(bytes)
                case 16: try rich.releaseString(bytes)
                default: try styles.releaseString(bytes)
                }
                index += 4
            }
        }
        try writeList(&strings, type: 1, field: 4, model: id)
        try writeList(&styles, type: 4, field: 5, model: id)
        try writeList(&rich, type: 8, field: 17, model: id)
        try writeList(&formulas, type: 3, field: 6, model: id)
        let updated = try writeTiles(output, width: width, size: tileSize, near: id, existing: entries)
        let buckets = try rowBuckets.map { ref -> ProtoFields in
            guard archive[ref]?.type == 6006, let bucket = archive.fields(ref) else { throw unsupported }
            return bucket
        }
        let headers = try rows.headers(from: buckets, count: width)
        let rowIDs = try writeHeaders(headers, size: bucketSize, near: id, existing: rowBuckets)
        let oldRefs = tileIDs.union(rowBuckets)
        let newRefs = Set(updated.compactMap { $0.message.reference(2) }).union(rowIDs)
        for ref in oldRefs.subtracting(newRefs) { try archive.reference(ref, from: id, removing: true) }
        for ref in newRefs.subtracting(oldRefs).sorted() { try archive.reference(ref, from: id) }
        let columnValues = try columns.headers(from: [columnFields], count: height)
        try edit(columnBucket) { $0.setRepeatedBytes(2, columnValues) }
        try edit(id) { fields in
            fields.setVarint(6, UInt64(height))
            fields.setVarint(7, UInt64(width))
            fields.update(4) {
                $0.update(1) { $0.setRepeatedBytes(2, rowIDs.map(Self.reference)) }
                $0.update(3) { $0.setRepeatedBytes(1, updated.map(\.bytes)) }
                $0.setVarint(7, UInt64(height))
                $0.setVarint(8, UInt64(width))
            }
        }
        return baseline
    }

    private mutating func editTable(_ id: UInt64, from prior: SlideTable, to table: SlideTable) throws {
        var prior = prior
        if prior.rows.map(\.sourceIndex) != table.rows.map(\.sourceIndex) || prior.sourceColumns != table.sourceColumns {
            prior = try reshapeTable(id, from: prior, to: table)
        }
        let unsupported = KeynoteSaveError.unsupportedChange
        guard let model = archive[id]?.message, let store = model.message(4),
              let layout = KeynoteTable.layout(model, archive: archive),
              layout.visibleRows.count == table.rows.count, layout.visibleColumns.count == table.columnWidths.count,
              prior.rows.count == table.rows.count, prior.columnWidths.count == table.columnWidths.count else { throw unsupported }
        try resizeHeaders(store.message(1)?.references(2) ?? [], visible: layout.visibleRows,
                          sizes: table.rows.map(\.height), previous: prior.rows.map(\.height),
                          bucketSize: store.message(1)?.int(1) ?? 256, count: layout.columns.count)
        try resizeHeaders(store.references(2), visible: layout.visibleColumns, sizes: table.columnWidths, previous: prior.columnWidths,
                          bucketSize: layout.columns.count, count: layout.rows.count)
        var changes: [Int: [Int: (row: Int, column: Int)]] = [:]
        var compared = table
        compared.columnWidths = prior.columnWidths
        for (r, row) in table.rows.enumerated() {
            compared.rows[r].height = prior.rows[r].height
            guard prior.rows[r].cells.count == row.cells.count, row.cells.count == layout.visibleColumns.count else { throw unsupported }
            for (c, cell) in row.cells.enumerated() where cell.text != prior.rows[r].cells[c].text || cell.fill != prior.rows[r].cells[c].fill {
                compared.rows[r].cells[c].fill = prior.rows[r].cells[c].fill
                guard !cell.isMerged, cell.text?.hasEquation != true else {
                    throw unsupported
                }
                let visible = [layout.visibleRows[r], layout.visibleColumns[c]]
                let origin = layout.mergedFrom[visible] ?? visible
                changes[origin[0], default: [:]][origin[1]] = (r, c)
                compared.rows[r].cells[c].text = prior.rows[r].cells[c].text
            }
        }
        guard compared == prior else { throw unsupported }
        guard !changes.isEmpty else { return }
        let tiles = store.message(3)
        func loadList(_ field: Int, type: UInt64) throws -> TableList {
            guard let listID = store.reference(field) else { return TableList() }
            guard let fields = archive.fields(listID) else { throw unsupported }
            return try TableList(fields, archive: archive, type: type)
        }
        var strings = try loadList(4, type: 1)
        var rich = try loadList(17, type: 8)
        var styles = try loadList(5, type: 4)
        let tileSize = tiles?.int(2) ?? 256
        guard (1...KeynoteTable.maximumCells).contains(tileSize) else { throw unsupported }
        let existing = tiles?.messages(1) ?? []
        let missingTiles = Set(changes.keys.map { $0 / tileSize }).subtracting(existing.compactMap { $0.int(1) })
        if !missingTiles.isEmpty {
            var newEntries: [ProtoFields] = []
            for index in missingTiles.sorted() {
                var tile = ProtoFields()
                tile.setVarint(1, 0)
                tile.setVarint(2, 0)
                tile.setVarint(3, 0)
                tile.setVarint(4, 0)
                tile.setVarint(6, 5)
                tile.setBool(7, true)
                let tileID = try archive.append(6002, fields: tile, near: id)
                try archive.reference(tileID, from: id)
                var entry = ProtoFields()
                entry.setVarint(1, UInt64(index))
                entry.setBytes(2, Self.reference(tileID))
                newEntries.append(entry)
            }
            try edit(id) { fields in
                try fields.update(4) { store in
                    try store.update(3) { tiles in
                        let original = try tiles.all(1).map { try ProtoFields($0) }
                        let sorted = (original + newEntries).sorted { ($0.uint(1) ?? 0) < ($1.uint(1) ?? 0) }
                        tiles.setRepeatedBytes(1, sorted.map(\.bytes))
                        tiles.setVarint(2, UInt64(tileSize))
                    }
                }
            }
        }
        guard let updated = archive[id]?.message.message(4)?.message(3) else { throw unsupported }
        for entry in updated.messages(1) {
            guard let index = entry.int(1), (0...KeynoteTable.maximumCells / tileSize).contains(index),
                  let tileID = entry.reference(2), var tile = archive.fields(tileID) else { throw unsupported }
            var rows = try tile.all(5).map { try ProtoFields($0) }
            let present = Set(rows.compactMap { $0.uint(1) })
            let missing = changes.keys.filter { $0 / tileSize == index && !present.contains(UInt64($0 % tileSize)) }
            if !missing.isEmpty {
                guard tile.uint(6) == 5 || tile.uint(7) == 1 else { throw unsupported }
                for r in missing.sorted() {
                    var row = ProtoFields()
                    row.setVarint(1, UInt64(r % tileSize))
                    row.setVarint(2, 0)
                    row.setBytes(3, [])
                    row.setBytes(4, [])
                    row.setVarint(5, 5)
                    row.setBytes(6, [])
                    row.setBytes(7, Array(repeating: 255, count: max(256, layout.columns.count) * 2))
                    row.setBool(8, tile.uint(8) == 1)
                    rows.append(row)
                }
                rows.sort { ($0.uint(1) ?? 0) < ($1.uint(1) ?? 0) }
                tile.setVarint(4, UInt64(rows.count))
            }
            var edited = false
            var added = 0
            for i in rows.indices {
                guard let row = rows[i].uint(1), row < UInt64(tileSize),
                      let edits = changes.removeValue(forKey: index * tileSize + Int(row)) else { continue }
                let scale = rows[i].uint(8) == 1 ? 4 : 1
                let storage = rows[i].all(7).last?.isEmpty == false ? 6 : 3
                guard let bytes = rows[i].all(storage).last, var offsets = rows[i].all(storage + 1).last,
                      offsets.count <= 131072, offsets.count.isMultiple(of: 2), let last = edits.keys.max(), last < 65536 else { throw unsupported }
                if last >= offsets.count / 2 {
                    offsets += repeatElement(255, count: (last + 1) * 2 - offsets.count)
                }
                tile.setVarint(1, max(tile.uint(1) ?? 0, UInt64(last)))
                tile.setVarint(2, max(tile.uint(2) ?? 0, row))
                var positions: [Int: Int] = [:]
                var ends: [Int: Int] = [:]
                var previous: Int?
                for column in 0..<(offsets.count / 2) {
                    let offset = Int(offsets[2 * column]) | Int(offsets[2 * column + 1]) << 8
                    if offset == 65535 { continue }
                    guard offset * scale < bytes.count else { throw unsupported }
                    if let previous {
                        guard positions[previous, default: 0] < offset * scale else { throw unsupported }
                        ends[previous] = offset * scale
                    }
                    positions[column] = offset * scale
                    previous = column
                }
                if let previous { ends[previous] = bytes.count }
                var buffer: [UInt8] = []
                var count = 0
                for c in 0..<(offsets.count / 2) {
                    guard edits[c] != nil || positions[c] != nil else { continue }
                    guard buffer.count.isMultiple(of: scale), buffer.count / scale < 65535 else { throw unsupported }
                    let offset = buffer.count / scale
                    offsets[2 * c] = UInt8(truncatingIfNeeded: offset)
                    offsets[2 * c + 1] = UInt8(offset >> 8)
                    count += 1
                    var cell: [UInt8]
                    if let start = positions[c], let end = ends[c] { cell = Array(bytes[start..<end]) }
                    else { cell = [5] + Array(repeating: 0, count: 11); added += 1 }
                    if let position = edits[c] {
                        let current = table.rows[position.row].cells[position.column]
                        let previous = prior.rows[position.row].cells[position.column]
                        let value = current.text?.plainText ?? ""
                        if storage == 3 || cell.first != 5 {
                            guard positions[c] != nil, current.fill == previous.fill, value != previous.text?.plainText,
                                  let body = current.text, !Self.formatted(body) || (
                                    body.paragraphs.count == 1 && previous.text?.paragraphs.count == 1 &&
                                    previous.text?.paragraphs.first?.replacingText(value) == body.paragraphs.first
                                  ) else {
                                throw unsupported
                            }
                            try Self.updateOlderCell(&cell, value: value, strings: &strings)
                            buffer += cell
                            continue
                        }
                        guard cell.count >= 12 else { throw unsupported }
                        let r = index * tileSize + Int(row)
                        if current.fill != previous.fill {
                            try cellFill(current.fill, cell: &cell, row: r, column: c, model: id, list: &styles)
                        }
                        let old = previous.text
                        if current.text == old {
                            buffer += cell
                            continue
                        }
                        guard cell[9] & 0x0E == 0 else { throw unsupported }
                        let body = current.text ?? TextBody(paragraphs: [Paragraph(runs: [])])
                        if [2, 6, 10].contains(cell[1]) {
                            guard value != old?.plainText else { throw unsupported }
                            try Self.updateNumber(&cell, value: value)
                            buffer += cell
                            continue
                        }
                        guard [0, 3, 9].contains(cell[1]), cell[8] & 7 == 0, strings.next < UInt64(UInt32.max) else { throw unsupported }
                        var richKey: UInt64?
                        if cell[1] == 9 {
                            guard cell[8] & 0x18 == 0x10, cell.count >= 16, old != nil else { throw unsupported }
                            richKey = cell[12..<16].reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                            cell.removeSubrange(12..<16)
                        } else if cell[8] & 0x10 != 0 { throw unsupported }
                        if cell[8] & 8 != 0 {
                            guard cell.count >= 16 else { throw unsupported }
                            try strings.releaseString(cell[12..<16])
                            cell.removeSubrange(12..<16)
                        }
                        if richKey != nil || Self.formatted(body) || value == old?.plainText {
                            let key = try richCell(body, at: r, column: c, near: id, list: &rich, replacing: richKey, old: old)
                            cell[1] = 9
                            cell[8] = (cell[8] & 0xe0) | 0x10
                            withUnsafeBytes(of: key.littleEndian) { cell.insert(contentsOf: $0, at: 12) }
                            buffer += cell
                            continue
                        }
                        cell[1] = 3
                        cell[8] |= 8
                        cell.insert(contentsOf: try strings.addString(value), at: 12)
                    }
                    buffer += cell
                }
                rows[i].setVarint(2, UInt64(count))
                rows[i].setBytes(storage, buffer)
                rows[i].setBytes(storage + 1, offsets)
                edited = true
            }
            if edited {
                if let count = tile.uint(3), count <= UInt64(UInt32.max) { tile.setVarint(3, count + UInt64(added)) }
                tile.setRepeatedBytes(5, rows.map(\.bytes))
                try archive.replace(tileID, with: tile)
            }
        }
        guard changes.isEmpty else { throw unsupported }
        try writeList(&rich, type: 8, field: 17, model: id)
        try writeList(&styles, type: 4, field: 5, model: id)
        try writeList(&strings, type: 1, field: 4, model: id)
    }

    private mutating func insertTable(_ table: SlideTable, near owner: UInt64) throws -> UInt64 {
        let rows = table.rows.count, columns = table.columnWidths.count
        guard (1...256).contains(columns), rows > 0, rows <= KeynoteTable.maximumCells / columns,
              table.rows.allSatisfy({ $0.cells.count == columns }) else { throw KeynoteSaveError.unsupportedChange }
        let merges = try Self.tableMerges(table)
        func headers(_ sizes: [Int], count: Int) -> [[UInt8]] {
            sizes.enumerated().map { index, size in
                var header = ProtoFields()
                header.setVarint(1, UInt64(index))
                header.setFloat(2, Float(size) / 12700)
                header.setVarint(3, 0)
                header.setVarint(4, UInt64(count))
                return header.bytes
            }
        }
        let rowHeaders = try writeHeaders(headers(table.rows.map(\.height), count: columns), size: 256, near: owner)
        let columnHeaders = try writeHeaders(headers(table.columnWidths, count: rows), size: 256, near: owner)
        var strings: [[UInt8]] = []
        var rich = TableList()
        let records = try table.rows.enumerated().map { index, row in
            var record = ProtoFields()
            var buffer: [UInt8] = []
            var offsets = [UInt8](repeating: 255, count: 512)
            for (column, cell) in row.cells.enumerated() {
                guard let body = cell.text, !body.plainText.isEmpty else { continue }
                let formatted = Self.formatted(body)
                let key: UInt32
                if formatted {
                    key = try richCell(body, at: index, column: column, near: owner, list: &rich)
                } else {
                    key = UInt32(strings.count + 1)
                    var item = ProtoFields()
                    item.setVarint(1, UInt64(key))
                    item.setVarint(2, 1)
                    item.setBytes(3, Array(body.plainText.utf8))
                    strings.append(item.bytes)
                }
                offsets[column * 2] = UInt8(truncatingIfNeeded: buffer.count)
                offsets[column * 2 + 1] = UInt8(buffer.count >> 8)
                buffer += [5, formatted ? 9 : 3, 0, 0, 0, 0, 0, 0, formatted ? 16 : 8, 0, 0, 0]
                withUnsafeBytes(of: key.littleEndian) { buffer += $0 }
            }
            record.setVarint(2, UInt64(buffer.count / 16))
            record.setBytes(3, [])
            record.setBytes(4, [])
            record.setVarint(5, 5)
            record.setBytes(6, buffer)
            record.setBytes(7, offsets)
            return record
        }
        let entries = try writeTiles(records, width: columns, size: 256, near: owner)
        var store = ProtoFields()
        store.update(1) { $0.setVarint(1, 256); $0.setRepeatedBytes(2, rowHeaders.map(Self.reference)) }
        store.setRepeatedBytes(2, columnHeaders.map(Self.reference))
        store.update(3) { tiles in
            tiles.setRepeatedBytes(1, entries.map(\.bytes))
            tiles.setVarint(2, 256)
        }
        var refs = rowHeaders + columnHeaders + entries.compactMap { $0.message.reference(2) }
        if !rich.entries.isEmpty {
            let list = try archive.append(6005, fields: rich.finish(), near: owner, references: rich.references)
            store.setBytes(17, Self.reference(list))
            refs.append(list)
        }
        if !merges.isEmpty {
            var map = ProtoFields()
            map.setRepeatedBytes(1, merges)
            let id = try archive.append(6144, fields: map, near: owner)
            refs.append(id)
            store.setBytes(13, Self.reference(id))
        }
        for (field, type) in [(4, 1), (5, 4), (6, 3), (11, 2)] {
            var list = ProtoFields()
            list.setVarint(1, UInt64(type))
            list.setVarint(2, UInt64(type == 1 ? strings.count + 1 : 1))
            if type == 1 { list.setRepeatedBytes(3, strings) }
            let id = try archive.append(6005, fields: list, near: owner)
            refs.append(id)
            store.setBytes(field, Self.reference(id))
        }
        store.setVarint(7, UInt64(rows))
        store.setVarint(8, UInt64(columns))
        for field in [9, 10] {
            store.update(field) { tree in tree.update(1) { $0.setVarint(1, 0); $0.setVarint(2, 0) } }
        }
        var model = ProtoFields()
        let style = table.styleID.flatMap { source.original.resources.tableStyles[$0] }
        let builtIn = table.styleID != nil && style == nil
        let accent = styleContext?.color(.scheme("accent1")) ?? .black
        func background(_ region: SlideTable.CellRegions) -> Fill? {
            guard builtIn else { return style?.fill(for: region) }
            let color = region.builtInTint.map { accent.applying(.init(name: "tint", value: $0)) } ?? accent
            return .solid(.rgb(color.hexValue, opacity: color.alpha))
        }
        var defaults: [Int: Fill] = [:]
        for key in [3, 18, 19, 20, 21, 24, 25, 26, 27] {
            var properties = ProtoFields()
            var media: [UInt64] = []
            let type: UInt32
            if key == 3 {
                type = KeynoteType.tableStyle
                if table.hasBandedRows, let fill = background(.init(rowBand: false)) {
                    properties.setBool(1, true)
                    properties.setBytes(2, try fillBytes(fill, data: &media))
                    defaults[3] = fill
                }
            } else {
                let part = key >= 24 ? key - 6 : key
                let region = SlideTable.CellRegions(isHeaderRow: part == 19, isTotalRow: part == 21, isFirstColumn: part == 20,
                                                    rowBand: part == 18 && table.hasBandedRows ? true : nil)
                if key < 24 {
                    type = KeynoteType.cellStyle
                    if let fill = background(region) {
                        properties.setBytes(1, try fillBytes(fill, data: &media))
                        defaults[key] = fill
                    }
                    for (field, edge) in [(10, "top"), (11, "right"), (12, "bottom"), (13, "left")] {
                        let line = style?.border(edge, for: region) ?? style?.border(field.isMultiple(of: 2) ? "insideH" : "insideV", for: region)
                        let fill = line?.fill ?? (builtIn ? .solid(.scheme("lt1")) : nil)
                        guard case .solid(let color)? = fill else { continue }
                        var stroke = ProtoFields()
                        stroke.setBytes(1, try colorBytes(color))
                        stroke.setFloat(2, Float(EMU.points(line?.width ?? 12700)))
                        properties.setBytes(field, stroke.bytes)
                    }
                } else {
                    type = KeynoteType.paragraphStyle
                    if let color = style?.textColor(for: region) ?? (builtIn && region.isEmphasised ? .scheme("lt1") : nil) {
                        properties.setBytes(7, try colorBytes(color))
                    }
                    if let bold = style?.isBold(for: region) ?? (builtIn && region.isEmphasised ? true : nil) {
                        properties.setBool(1, bold)
                    }
                }
            }
            var fields = ProtoFields()
            fields.setBytes(1, [])
            fields.setBytes(11, properties.bytes)
            let id = try archive.append(type, fields: fields, near: owner, dataReferences: media)
            refs.append(id)
            model.setBytes(key, Self.reference(id))
        }
        model.setBytes(1, Array(UUID().uuidString.utf8))
        model.setBytes(4, store.bytes)
        model.setVarint(6, UInt64(rows))
        model.setVarint(7, UInt64(columns))
        model.setBytes(8, Array("Table".utf8))
        model.setBool(9, table.hasHeaderRow)
        model.setBool(10, table.hasFirstColumn)
        model.setBool(11, table.hasTotalRow)
        model.setDouble(16, Double(table.rows[0].height) / 12700)
        model.setDouble(17, Double(table.columnWidths[0]) / 12700)
        let id = try archive.append(KeynoteType.tableModel, fields: model, near: owner, references: refs)
        var blank = table
        var styled = table
        for r in blank.rows.indices {
            for c in blank.rows[r].cells.indices where !blank.rows[r].cells[c].isMerged {
                blank.rows[r].cells[c].fill = nil
                guard table.rows[r].cells[c].fill == nil else { continue }
                let region = table.regions(row: r, column: c)
                let part = region.isHeaderRow ? 19 : region.isTotalRow ? 21 : region.isFirstColumn ? 20 :
                    (region.rowBand == false && defaults[3] != nil ? 3 : 18)
                if let fill = background(region), defaults[part] != fill { styled.rows[r].cells[c].fill = fill }
            }
        }
        if blank != styled { try editTable(id, from: blank, to: styled) }
        return id
    }

    private mutating func chartStyle(_ chart: Chart, previous: UInt64?, near owner: UInt64) throws -> UInt64 {
        var style = ProtoFields()
        style.update(1) { base in
            if let previous { base.setBytes(3, Self.reference(previous)) }
        }
        style.update(10_000) { properties in
            properties.setBool(20, chart.hasLegend)
            properties.setBool(21, chart.title != nil)
            if let title = chart.title { properties.setBytes(23, Array(title.utf8)) }
        }
        return try archive.append(5023, fields: style, near: owner, references: previous.map { [$0] } ?? [])
    }

    private mutating func chartProperties(_ chart: Chart, prior: Chart?, into info: inout ProtoFields, near owner: UInt64) throws -> [UInt64] {
        var references: [UInt64] = []
        let old = info.message
        if chart.showsGridlines != prior?.showsGridlines {
            let axes = old.references(13)
            var settings = ProtoFields()
            settings.setBool(28, chart.showsGridlines)
            let axis = try style(5026, parent: axes.first, properties: settings, key: 10_000, owner: owner)
            info.setRepeatedBytes(13, ([axis] + axes.dropFirst()).map(Self.reference))
            references.append(axis)
        }
        if chart.minimum != prior?.minimum || chart.maximum != prior?.maximum {
            let axes = old.references(14)
            var fields = axes.first.flatMap { archive.fields($0) } ?? ProtoFields()
            if !fields.has(1) { fields.setBytes(1, []) }
            fields.update(10_000) { settings in
                for (field, value) in [(17, chart.maximum), (18, chart.minimum)] {
                    if let value, value.isFinite { settings.update(field) { $0.setDouble(1, value) } }
                    else { settings.remove(field) }
                }
            }
            let axis = try archive.append(5027, fields: fields, near: owner, references: fields.message.message(1)?.references(3) ?? [])
            info.setRepeatedBytes(14, ([axis] + axes.dropFirst()).map(Self.reference))
            references.append(axis)
        }
        let mixed = chart.plots.count > 1
        let series = chart.plots.flatMap { plot in plot.series.map { (plot.kind, $0) } }
        let previous = prior?.plots.flatMap { plot in plot.series.map { (plot.kind, $0) } } ?? []
        for field in [18, 19] {
            var entries = KeynoteChart.sparse(old.message(field))
            let themes = old.references(17)
            var changed = series.count != previous.count
            for (index, item) in series.enumerated() {
                let (kind, value) = item
                let oldItem = previous.indices.contains(index) ? previous[index] : nil
                var settings = ProtoFields()
                var parent = entries[index]
                if field == 18 {
                    guard let color = value.color, oldItem?.1.color != color || oldItem?.0 != kind else { continue }
                    if parent == nil, !themes.isEmpty { parent = themes[index % themes.count] }
                    var paint = ProtoFields()
                    paint.setBytes(1, try colorBytes(color))
                    let property = switch kind {
                    case .column: 13
                    case .bar: 12
                    case .area: 11
                    case .pie, .doughnut: 17
                    case .line, .radar: 48
                    case .scatter: 59
                    default: 14
                    }
                    if property == 48 { paint.setFloat(2, 2.25) }
                    settings.setBytes(property, paint.bytes)
                } else {
                    guard oldItem?.0 != kind || prior?.showsValueLabels != chart.showsValueLabels || prior?.plots.count != chart.plots.count else { continue }
                    if mixed { settings.setVarint(26, kind == .line ? 3 : kind == .area ? 4 : 1) }
                    settings.setBool(KeynoteChart.labelField(kind, mixed: mixed), chart.showsValueLabels)
                    settings.setBool(41, chart.showsValueLabels)
                }
                let id = try style(field == 18 ? 5028 : 5029, parent: parent, properties: settings, key: 10_000, owner: owner)
                entries[index] = id
                references.append(id)
                changed = true
            }
            guard changed else { continue }
            let records = series.indices.compactMap { index -> [UInt8]? in
                guard let id = entries[index] else { return nil }
                var record = ProtoFields()
                record.setVarint(1, UInt64(index))
                record.setBytes(2, Self.reference(id))
                return record.bytes
            }
            info.update(field) {
                $0.setVarint(1, UInt64(series.count))
                $0.setRepeatedBytes(2, records)
            }
        }
        return references
    }

    private mutating func updateOlderChart(_ chart: Chart, prior: Chart, id: UInt64, fields: inout ProtoFields) throws {
        guard !chart.kind.isXY, chart.plots.count == 1, prior.plots.count == 1,
              chart.categories.count == prior.categories.count, chart.allSeries.count == prior.allSeries.count,
              var model = fields.nested(2) else { throw KeynoteSaveError.unsupportedChange }
        let series = chart.allSeries
        var unchanged = chart
        unchanged.categories = prior.categories
        unchanged.path = prior.path
        unchanged.plots[0].source = prior.plots[0].source
        for index in series.indices {
            let old = prior.plots[0].series[index]
            unchanged.plots[0].series[index].name = old.name
            unchanged.plots[0].series[index].values = old.values
            unchanged.plots[0].series[index].source = old.source
        }
        guard unchanged == prior else { throw KeynoteSaveError.unsupportedChange }
        let ref = model.message.reference(2)
        guard var grid = model.nested(5) ?? ref.flatMap({ archive.fields($0) }) else { throw KeynoteSaveError.unsupportedChange }
        let byRow = grid.uint(1) == 1
        if chart.categories != prior.categories {
            grid.setRepeatedBytes(byRow ? 3 : 2, chart.categories.map { Array($0.utf8) })
        }
        if series.map(\.name) != prior.allSeries.map(\.name) {
            grid.setRepeatedBytes(byRow ? 2 : 3, series.map { Array($0.name.utf8) })
        }
        var rows = grid.all(4)
        let height = byRow ? series.count : chart.categories.count
        let width = byRow ? chart.categories.count : series.count
        guard rows.count == height, (series + prior.allSeries).allSatisfy({ $0.values.count == chart.categories.count }) else {
            throw KeynoteSaveError.unsupportedChange
        }
        for r in rows.indices {
            var row = try ProtoFields(rows[r])
            let original = row.fields.filter { $0.number == 1 }
            let packed = original.allSatisfy { $0.wireType == 2 && $0.value.count.isMultiple(of: 8) }
            guard packed || original.allSatisfy({ $0.wireType == 1 }) else { throw KeynoteSaveError.unsupportedChange }
            var bytes = original.flatMap(\.value)
            guard bytes.count == width * 8 else { throw KeynoteSaveError.unsupportedChange }
            var edited = false
            for c in 0..<width {
                let index = byRow ? r : c, point = byRow ? c : r
                let value = series[index].values[point]
                guard value != prior.plots[0].series[index].values[point] else { continue }
                let raw = (value ?? Double.nan).bitPattern
                for i in 0..<8 { bytes[8 * c + i] = UInt8(truncatingIfNeeded: raw >> (i * 8)) }
                edited = true
            }
            if edited {
                if packed { row.setBytes(1, bytes) }
                else { row.replace(1, wireType: 1, with: (0..<width).map { Array(bytes[$0 * 8..<$0 * 8 + 8]) }) }
                rows[r] = row.bytes
            }
        }
        grid.setRepeatedBytes(4, rows)
        if model.has(5) {
            model.setBytes(5, grid.bytes)
        } else if let ref {
            var mapping: [UInt64: UInt64] = [:]
            let copy = try duplicate(ref, mapping: &mapping)
            try archive.replace(copy, with: grid)
            model.setBytes(2, Self.reference(copy))
            try archive.reference(copy, from: id)
            try archive.reference(ref, from: id, removing: true)
        }
        fields.setBytes(2, model.bytes)
    }

    private static func updateChartGrid(_ chart: Chart, prior: Chart, into info: inout ProtoFields) throws -> Bool {
        let type = Int(truncatingIfNeeded: info.uint(1) ?? 1)
        let unknown = KeynoteChart.needsApproximation(type)
        guard !chart.kind.isXY, chart.plots.count == prior.plots.count,
              zip(chart.plots, prior.plots).allSatisfy({ a, b in
                  a.kind == b.kind && a.grouping == b.grouping && a.isThreeD == b.isThreeD && a.series.count == b.series.count
              }), chart.categories.count == prior.categories.count, var grid = info.nested(7) else {
            if unknown && chart.kind == prior.kind { throw KeynoteSaveError.unsupportedChange }
            return false
        }
        let byRow = info.uint(5) == 1
        let series = chart.allSeries, before = prior.allSeries
        if chart.categories != prior.categories {
            grid.setRepeatedBytes(byRow ? 2 : 1, chart.categories.map { Array($0.utf8) })
        }
        if series.map(\.name) != before.map(\.name) {
            grid.setRepeatedBytes(byRow ? 1 : 2, series.map { Array($0.name.utf8) })
        }
        var rows = grid.all(3)
        let rowCount = byRow ? series.count : chart.categories.count
        let columnCount = byRow ? chart.categories.count : series.count
        guard rowCount <= 1_048_576 / max(1, columnCount) else { throw KeynoteSaveError.unsupportedChange }
        for r in 0..<rowCount {
            var changed: [Int: Double?] = [:]
            for c in 0..<columnCount {
                let index = byRow ? r : c, point = byRow ? c : r
                let value = series[index].values.indices.contains(point) ? series[index].values[point] : nil
                let previous = before[index].values.indices.contains(point) ? before[index].values[point] : nil
                if value != previous { changed.updateValue(value, forKey: c) }
            }
            guard !changed.isEmpty else { continue }
            while rows.count <= r { rows.append([]) }
            var row = try ProtoFields(rows[r])
            var cells = row.all(1)
            for (c, value) in changed {
                while cells.count <= c { cells.append([]) }
                var cell = try ProtoFields(cells[c])
                let message = cell.message
                let fields = [1, 4, 3, 2].filter { message.float($0) != nil }
                if let value {
                    guard value.isFinite else { throw KeynoteSaveError.unsupportedChange }
                    let field = fields.first ?? 1
                    if case .fixed32? = message.fields[field]?.last {
                        guard Float(value).isFinite else { throw KeynoteSaveError.unsupportedChange }
                        cell.setFloat(field, Float(value))
                    } else {
                        cell.setDouble(field, value)
                    }
                } else {
                    for field in fields { cell.remove(field) }
                }
                cells[c] = cell.bytes
            }
            row.setRepeatedBytes(1, cells)
            rows[r] = row.bytes
        }
        grid.setRepeatedBytes(3, rows)
        info.setBytes(7, grid.bytes)
        return true
    }

    private static func chartGrid(_ chart: Chart, into info: inout ProtoFields) throws {
        guard let plot = chart.plots.first, !chart.categories.isEmpty, plot.grouping != .percentStacked,
              chart.plots.allSatisfy({ !$0.series.isEmpty && (chart.plots.count == 1 ||
                ([.column, .area, .line].contains($0.kind) && $0.grouping == .standard && !$0.isThreeD)) }) else {
            throw KeynoteSaveError.unsupportedChange
        }
        let stacked = plot.grouping == .stacked
        let type: UInt64
        switch plot.kind {
        case .column: type = stacked ? 6 : 1
        case .bar: type = stacked ? 7 : 2
        case .line: type = 3
        case .area: type = stacked ? 8 : 4
        case .pie: type = 5
        case .scatter: type = 9
        case .bubble: type = 22
        case .doughnut: type = 25
        case .radar: type = 27
        default: throw KeynoteSaveError.unsupportedChange
        }
        var native = plot.isThreeD && type < 9 ? type + 11 : type
        if plot.isThreeD && type == 25 { native = 26 }
        if let existing = info.uint(1), ([20: 1, 21: 2, 23: 9, 24: 22] as [UInt64: UInt64])[existing] == native {
            native = existing
        }
        let mixed: UInt64 = info.uint(1) == 11 ? 11 : 10
        info.setVarint(1, chart.plots.count > 1 ? mixed : native)
        info.setVarint(5, 2)
        var columns: [(String, [Double?])] = []
        let separate = !chart.separateXColumns.isEmpty
        if plot.kind.isXY {
            info.setVarint(2, separate ? 1 : 2)
            if !separate { columns.append(("X", chart.categories.map { Double($0) })) }
        }
        for series in chart.allSeries {
            if separate { columns.append((series.name + " X", chart.xCoordinates(for: series))) }
            columns.append((series.name, series.values))
            if plot.kind == .bubble { columns.append(("Size", series.sizes)) }
        }
        var grid = ProtoFields()
        grid.setRepeatedBytes(1, chart.categories.map { Array($0.utf8) })
        grid.setRepeatedBytes(2, columns.map { Array($0.0.utf8) })
        grid.setRepeatedBytes(3, chart.categories.indices.map { index in
            var row = ProtoFields()
            row.setRepeatedBytes(1, columns.map { _, values in
                var entry = ProtoFields()
                if values.indices.contains(index), let value = values[index] { entry.setDouble(1, value) }
                return entry.bytes
            })
            return row.bytes
        })
        info.setBytes(7, grid.bytes)
    }

    private static func bezier(_ outline: CGPath, size: CGSize) -> [UInt8] {
        var elements: [[UInt8]] = []
        func add(_ type: UInt64, _ points: CGPoint...) {
            var element = ProtoFields()
            element.setVarint(1, type)
            element.setRepeatedBytes(2, points.map { point in
                var fields = ProtoFields()
                fields.setFloat(1, Float(point.x))
                fields.setFloat(2, Float(point.y))
                return fields.bytes
            })
            elements.append(element.bytes)
        }
        #if canImport(CoreGraphics)
        outline.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint: add(1, p[0])
            case .addLineToPoint: add(2, p[0])
            case .addQuadCurveToPoint: add(3, p[0], p[1])
            case .addCurveToPoint: add(4, p[0], p[1], p[2])
            case .closeSubpath: add(5)
            @unknown default: break
            }
        }
        #else
        for element in outline.elements {
            switch element {
            case .move(let p): add(1, p)
            case .line(let p): add(2, p)
            case .quadratic(let a, let b): add(3, a, b)
            case .cubic(let a, let b, let c): add(4, a, b, c)
            case .close: add(5)
            }
        }
        #endif
        var result = ProtoFields()
        result.update(2) { $0.setFloat(1, Float(size.width)); $0.setFloat(2, Float(size.height)) }
        result.update(3) { $0.setRepeatedBytes(1, elements) }
        return result.bytes
    }

    static func reference(_ id: UInt64) -> [UInt8] {
        var value = ProtoFields()
        value.setVarint(1, id)
        return value.bytes
    }

    func colorBytes(_ value: DrawingColor, placeholder: RGBAColor? = nil) throws -> [UInt8] {
        guard let resolved = styleContext?.color(value, placeholder: placeholder) else { throw KeynoteSaveError.unsupportedChange }
        var result = ProtoFields()
        result.setVarint(1, 1)
        for (i, component) in [resolved.red, resolved.green, resolved.blue, resolved.alpha].enumerated() {
            result.setFloat(3 + i, Float(component))
        }
        return result.bytes
    }

    mutating func style(_ type: UInt32, parent: UInt64?, properties: ProtoFields, key: Int, owner: UInt64, data: [UInt64] = []) throws -> UInt64 {
        var base = ProtoFields()
        if let parent { base.setBytes(3, Self.reference(parent)) }
        var fields = ProtoFields()
        fields.setBytes(1, base.bytes)
        fields.setBytes(key, properties.bytes)
        let id = try archive.append(type, fields: fields, near: owner, references: [parent].compactMap { $0 }, dataReferences: data)
        try archive.reference(id, from: owner)
        return id
    }

    mutating func fillBytes(_ value: Fill?, data: inout [UInt64], placeholder: RGBAColor? = nil) throws -> [UInt8] {
        var fill = ProtoFields()
        switch value {
        case .solid(let value)?: fill.setBytes(1, try colorBytes(value, placeholder: placeholder))
        case .picture(let path, let effects)?, .tiledPicture(let path, let effects, _)?:
            guard effects == BlipEffects() else { throw KeynoteSaveError.unsupportedChange }
            var image = ProtoFields()
            if case .tiledPicture(_, _, let tile)? = value {
                guard tile == Fill.Tile() else { throw KeynoteSaveError.unsupportedChange }
                image.setVarint(2, 2)
            } else {
                image.setVarint(2, 1)
            }
            let id: UInt64
            if let existing = fillImages[path] {
                id = existing
            } else {
                guard let bytes = importedMedia[path] ?? source.original.data(at: path),
                      let ext = path.split(separator: ".").last else { throw KeynoteSaveError.unsupportedChange }
                id = try archive.insertMedia(bytes, extension: ext.lowercased())
                fillImages[path] = id
            }
            data.append(id)
            image.setBytes(6, Self.reference(id))
            fill.setBytes(3, image.bytes)
        case .gradient(let gradient)?:
            guard !gradient.stops.isEmpty, gradient.path == nil || gradient.path == .circle,
                  gradient.tileRect == .zero, gradient.fillToRect == .center, gradient.flip == nil,
                  !gradient.isScaled, gradient.rotatesWithShape != false else { throw KeynoteSaveError.unsupportedChange }
            var fields = ProtoFields()
            fields.setVarint(1, gradient.path == nil ? 0 : 1)
            fields.setRepeatedBytes(2, try gradient.stops.map { stop in
                var item = ProtoFields()
                item.setBytes(1, try colorBytes(stop.color, placeholder: placeholder))
                item.setFloat(2, Float(stop.position))
                return item.bytes
            })
            fields.setFloat(3, 1)
            if gradient.path == nil {
                fields.update(5) { $0.setFloat(2, Float(-gradient.angle * .pi / 180)) }
            }
            fill.setBytes(2, fields.bytes)
        case .none?: fill.setBytes(1, try colorBytes(.rgb(0, opacity: 0)))
        default: throw KeynoteSaveError.unsupportedChange
        }
        return fill.bytes
    }

    mutating func appearance(_ id: UInt64, from old: SlideShape, to new: SlideShape) throws {
        if old.fill == new.fill && old.line == new.line && old.shadow == new.shadow { return }
        let path: [Int]
        switch archive[id]?.type {
        case KeynoteType.shape: path = []
        case KeynoteType.shapeInfo: path = [1]
        case KeynoteType.placeholder: path = [1, 1]
        default: throw KeynoteSaveError.unsupportedChange
        }
        guard var fields = archive.fields(id) else { throw KeynoteSaveError.unsupportedChange }
        let base = path.reduce(archive[id]?.message) { $0?.message($1) }?.reference(2)
        var properties = ProtoFields()
        var data: [UInt64] = []
        if new.fill != old.fill {
            properties.setBytes(1, try fillBytes(new.fill, data: &data))
        }
        if new.line != old.line {
            let existing: ProtoFields? = KeynoteStyles(archive: archive).resolve(base) { object in
                guard let fields = archive.fields(object.identifier) else { return nil }
                let style = object.type == KeynoteType.textShapeStyle ? fields.nested(1) : fields
                return style?.nested(11)?.nested(2)
            }
            var stroke = existing ?? ProtoFields()
            if let line = new.line, case .solid(let color)? = line.fill {
                guard line.dash == nil || line.dash == "solid" else { throw KeynoteSaveError.unsupportedChange }
                stroke.setBytes(1, try colorBytes(color))
                stroke.setFloat(2, Float(EMU.points(line.width ?? 12700)))
            } else if new.line == nil || new.line?.fill == Fill.none {
                stroke.setFloat(2, 0)
            } else { throw KeynoteSaveError.unsupportedChange }
            properties.setBytes(2, stroke.bytes)
        }
        if new.shadow != old.shadow {
            var shadow = ProtoFields()
            shadow.setBool(6, new.shadow != nil)
            if let value = new.shadow {
                shadow.setBytes(1, try colorBytes(value.color))
                shadow.setFloat(2, Float(360 - value.direction))
                shadow.setFloat(3, Float(EMU.points(value.distance)))
                shadow.setVarint(4, UInt64(max(0, EMU.points(value.blur).rounded())))
            }
            properties.setBytes(4, shadow.bytes)
        }
        let child = try style(KeynoteType.shapeStyle, parent: base, properties: properties, key: 11, owner: id, data: data)
        try Self.update(&fields, path: path) { $0.setBytes(2, Self.reference(child)) }
        try archive.replace(id, with: fields)
    }

    mutating func restyle(_ id: UInt64, fields: ProtoFields, from old: TextBody, to new: TextBody) throws {
        let data = try ProtoMessage(fields.bytes)
        guard data.strings(3).joined() == old.plainText, old.paragraphs.count == new.paragraphs.count else {
            throw KeynoteSaveError.unsupportedChange
        }
        var updated = fields
        var paragraphEntries: [[UInt8]] = []
        var characterEntries: [[UInt8]] = []
        var offset = 0
        func parent(_ field: Int, at index: Int) -> UInt64? {
            data.message(field)?.messages(1).last { ($0.int(1) ?? 0) <= index && (field != 5 || $0.reference(2) != nil) }?.reference(2)
        }
        func entry(_ index: Int, _ style: UInt64?) -> [UInt8] {
            var span = ProtoFields()
            span.setVarint(1, UInt64(index))
            if let style { span.setBytes(2, Self.reference(style)) }
            return span.bytes
        }
        for (before, after) in zip(old.paragraphs, new.paragraphs) {
            var paragraph = parent(5, at: offset)
            if before.properties != after.properties {
                var check = after.properties
                check.alignment = before.properties.alignment
                guard check == before.properties else { throw KeynoteSaveError.unsupportedChange }
                var settings = ProtoFields()
                let alignments: [ParagraphAlignment: UInt64] = [.left: 0, .right: 1, .center: 2, .justified: 3]
                settings.setVarint(1, alignments[after.properties.effectiveAlignment] ?? 0)
                paragraph = try style(KeynoteType.paragraphStyle, parent: paragraph, properties: settings, key: 12, owner: id)
            }
            paragraphEntries.append(entry(offset, paragraph))
            var priorIndex = 0
            var priorEnd = 0
            var local = 0
            for run in after.runs where !run.text.isEmpty {
                let length = run.text.utf16.count
                while priorEnd <= local, priorIndex < before.runs.count {
                    priorEnd += before.runs[priorIndex].text.utf16.count
                    priorIndex += 1
                }
                guard priorIndex > 0, priorEnd >= local + length else { throw KeynoteSaveError.unsupportedChange }
                let original = before.runs[priorIndex - 1].properties
                var character = parent(8, at: offset)
                let value = run.properties
                if original != value {
                    var check = original
                    check.isBold = value.isBold
                    check.isItalic = value.isItalic
                    check.size = value.size
                    check.latinFont = value.latinFont
                    check.fill = value.fill
                    check.underline = value.underline
                    check.strike = value.strike
                    guard check == value else { throw KeynoteSaveError.unsupportedChange }
                    var settings = ProtoFields()
                    if original.isBold != value.isBold { settings.setBool(1, value.isBold == true) }
                    if original.isItalic != value.isItalic { settings.setBool(2, value.isItalic == true) }
                    if let size = value.size { settings.setFloat(3, Float(size) / 100) }
                    if let name = value.latinFont, name != original.latinFont { settings.setBytes(5, Array(name.utf8)) }
                    if value.fill != original.fill {
                        guard case .solid(let color)? = value.fill else { throw KeynoteSaveError.unsupportedChange }
                        settings.setBytes(7, try colorBytes(color))
                    }
                    if value.underline != original.underline { settings.setVarint(11, value.isUnderlined == true ? 1 : 0) }
                    if value.strike != original.strike { settings.setVarint(12, value.isStruckThrough == true ? 1 : 0) }
                    character = try style(KeynoteType.characterStyle, parent: character, properties: settings, key: 11, owner: id)
                }
                characterEntries.append(entry(offset, character))
                local += length
                offset += length
            }
            offset += 1
        }
        updated.update(5) { $0.setRepeatedBytes(1, paragraphEntries) }
        updated.update(8) { $0.setRepeatedBytes(1, characterEntries) }
        try archive.replace(id, with: updated)
    }
}
