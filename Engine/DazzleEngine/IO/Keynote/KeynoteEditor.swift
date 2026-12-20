#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public struct KeynoteEditor {
    private let source: KeynoteSource
    public private(set) var archive: KeynoteArchive

    /// The archive with every edit made in it, or an error naming what
    /// was changed that Keynote can't be given.
    public static func archive(for presentation: Presentation) throws -> KeynoteArchive {
        guard let source = presentation.keynoteSource else { throw KeynoteSaveError.notFromKeynote }
        guard !source.archive.hasZippedIndex else { throw KeynoteSaveError.olderFormat }
        var editor = KeynoteEditor(source: source, archive: source.archive)
        try editor.apply(presentation)
        return editor.archive
    }

    /// Whether every edit made to a presentation opened from Keynote can be
    /// saved back to it.
    public static func canSave(_ presentation: Presentation) -> Bool {
        (try? archive(for: presentation)) != nil
    }

    private mutating func apply(_ presentation: Presentation) throws {
        let original = source.original
        // Everything outside the slides must be as it was.
        var outside = presentation
        outside.slides = original.slides
        outside.keynoteSource = original.keynoteSource
        outside.isStructureModified = original.isStructureModified
        guard outside == original else { throw KeynoteSaveError.unsupportedChange }

        let originals = Dictionary(original.slides.map { ($0.id, $0) }) { first, _ in first }
        guard !presentation.slides.isEmpty, Set(presentation.slides.map(\.id)).count == presentation.slides.count,
              Set(presentation.slides.map(\.id)).isSubset(of: Set(originals.keys)) else { throw KeynoteSaveError.unsupportedChange }

        for slide in presentation.slides {
            guard let before = originals[slide.id] else { throw KeynoteSaveError.unsupportedChange }
            guard slide != before else { continue }
            guard let origin = source.slides[slide.id] else { throw KeynoteSaveError.unsupportedChange }
            try apply(slide, before: before, origin: origin)
        }
        if presentation.slides.map(\.id) != original.slides.map(\.id) {
            try reorder(presentation.slides.compactMap { source.slides[$0.id]?.node })
        }
    }

    // MARK: - Slides

    private mutating func apply(_ slide: Slide, before: Slide, origin: KeynoteSlideOrigin) throws {
        // Everything but the shapes, notes and visibility must be as it was.
        var rest = slide
        rest.shapes = before.shapes
        rest.hasRemovedShapes = before.hasRemovedShapes
        rest.notes = before.notes
        rest.isHidden = before.isHidden
        rest.isModified = before.isModified
        rest.areNotesModified = before.areNotesModified
        guard rest == before else { throw KeynoteSaveError.unsupportedChange }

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
        try apply(slide.shapes, before: kept, origin: origin)
        if slide.notes != before.notes {
            guard let storage = origin.notesStorage else { throw KeynoteSaveError.unsupportedChange }
            try editNotes(storage, from: before.notes, to: slide.notes)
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
        try edit(show) { show in
            guard var tree = show.nested(3) else { throw KeynoteSaveError.unsupportedChange }
            var references: [UInt64: [UInt8]] = [:]
            for value in tree.all(2) {
                guard let identifier = try? ProtoMessage(value).uint(1) else { throw KeynoteSaveError.unsupportedChange }
                references[identifier] = value
            }
            guard Set(references.keys) == allNodes, Set(nodes).isSubset(of: allNodes) else {
                throw KeynoteSaveError.unsupportedChange
            }
            tree.setRepeatedBytes(2, nodes.compactMap { references[$0] })
            show.setBytes(3, tree.bytes)
        }
    }

    // MARK: - Shapes

    private mutating func apply(_ shapes: [SlideShape], before: [SlideShape], origin: KeynoteSlideOrigin) throws {
        guard shapes.map(\.shapeID) == before.map(\.shapeID) else { throw KeynoteSaveError.unsupportedChange }
        for (shape, old) in zip(shapes, before) where shape != old {
            // Everything but where the shape is and what it says must be as it was.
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
            rest.text = old.text
            rest.textFrame = old.textFrame
            rest.hasOwnFrame = old.hasOwnFrame
            rest.edits = old.edits
            if case .group(let group) = shape.kind, case .group(let oldGroup) = old.kind {
                guard group.childFrame == oldGroup.childFrame else { throw KeynoteSaveError.unsupportedChange }
                try apply(group.children, before: oldGroup.children, origin: origin)
                rest.kind = old.kind
            }
            guard rest == old else { throw KeynoteSaveError.unsupportedChange }

            if shape.frame != old.frame || shape.rotation != old.rotation {
                guard let drawable = origin.drawables[shape.shapeID] else { throw KeynoteSaveError.unsupportedChange }
                try transform(drawable, from: old, to: shape)
            }
            if shape.text != old.text {
                guard let storage = origin.textStorages[shape.shapeID], let from = old.text, let to = shape.text else {
                    throw KeynoteSaveError.unsupportedChange
                }
                try editText(storage, from: from, to: to)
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
        // The path down to each kind's `TSD.DrawableArchive`.
        let path: [Int]
        var resizable = true
        switch object.type {
        case KeynoteType.shape: path = [1]
        case KeynoteType.shapeInfo: path = [1, 1]
        case KeynoteType.placeholder: path = [1, 1, 1]
        case KeynoteType.image:
            path = [1]
            // A masked picture's crop would need resizing with it.
            resizable = !object.message.has(5)
        case KeynoteType.movie: path = [1]
        case KeynoteType.group:
            path = [1]
            resizable = false
        default: throw KeynoteSaveError.unsupportedChange
        }
        let resized = new.frame.width != old.frame.width || new.frame.height != old.frame.height
        guard resizable || !resized else { throw KeynoteSaveError.unsupportedChange }

        try edit(drawable) { fields in
            try Self.update(&fields, path: path) { drawable in
                // A placeholder that takes its frame from its template has none to change.
                guard var geometry = drawable.nested(1), geometry.has(1) else { throw KeynoteSaveError.unsupportedChange }
                let message = geometry.message
                let flags = message.uint(3) ?? 3
                let position = message.message(1)
                let x = (position?.float(1) ?? 0) + EMU.points(new.frame.x - old.frame.x)
                let y = (position?.float(2) ?? 0) + EMU.points(new.frame.y - old.frame.y)
                geometry.update(1) { point in
                    point.setFloat(1, Float(x))
                    point.setFloat(2, Float(y))
                }
                // Text that grows to fit is left to grow from its new place
                // when only its height changed, as Dazzle refits it.
                let growsOnly = flags & 2 == 0 && new.frame.width == old.frame.width
                if resized, !growsOnly {
                    geometry.update(2) { size in
                        size.setFloat(1, Float(EMU.points(new.frame.width)))
                        size.setFloat(2, Float(EMU.points(new.frame.height)))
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

    private mutating func editText(_ storage: UInt64, from old: TextBody, to new: TextBody) throws {
        guard let fields = archive.fields(storage) else { throw KeynoteSaveError.unsupportedChange }
        if old.plainText == new.plainText, old.properties == new.properties, old.listStyle == new.listStyle {
            try restyle(storage, fields: fields, from: old, to: new)
        } else {
            try archive.replace(storage, with: KeynoteTextEdit.edit(fields, from: old, to: new))
        }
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
    static func reference(_ id: UInt64) -> [UInt8] {
        var value = ProtoFields()
        value.setVarint(1, id)
        return value.bytes
    }

    static func color(_ value: DrawingColor) throws -> [UInt8] {
        guard case .rgb(let rgb) = value.base else { throw KeynoteSaveError.unsupportedChange }
        let resolved = value.transforms.reduce(RGBAColor(hex: rgb)) { $0.applying($1) }
        var result = ProtoFields()
        result.setVarint(1, 1)
        for (i, component) in [resolved.red, resolved.green, resolved.blue, resolved.alpha].enumerated() {
            result.setFloat(3 + i, Float(component))
        }
        return result.bytes
    }

    mutating func style(_ type: UInt32, parent: UInt64?, properties: ProtoFields, key: Int, owner: UInt64) throws -> UInt64 {
        var base = ProtoFields()
        if let parent { base.setBytes(3, Self.reference(parent)) }
        var fields = ProtoFields()
        fields.setBytes(1, base.bytes)
        fields.setBytes(key, properties.bytes)
        let id = try archive.append(type, fields: fields, near: owner, references: [parent].compactMap { $0 })
        try archive.reference(id, from: owner)
        return id
    }

    mutating func appearance(_ id: UInt64, from old: SlideShape, to new: SlideShape) throws {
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
        if new.fill != old.fill {
            var fill = ProtoFields()
            switch new.fill {
            case .solid(let value)?: fill.setBytes(1, try Self.color(value))
            case .none?: fill.setBytes(1, try Self.color(.rgb(0, opacity: 0)))
            default: throw KeynoteSaveError.unsupportedChange
            }
            properties.setBytes(1, fill.bytes)
        }
        if new.line != old.line {
            var stroke = ProtoFields()
            if let line = new.line, case .solid(let color)? = line.fill {
                guard line.dash == nil || line.dash == "solid" else { throw KeynoteSaveError.unsupportedChange }
                stroke.setBytes(1, try Self.color(color))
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
                shadow.setBytes(1, try Self.color(value.color))
                shadow.setFloat(2, Float(360 - value.direction))
                shadow.setFloat(3, Float(EMU.points(value.distance)))
                shadow.setVarint(4, UInt64(max(0, EMU.points(value.blur).rounded())))
            }
            properties.setBytes(4, shadow.bytes)
        }
        let child = try style(KeynoteType.shapeStyle, parent: base, properties: properties, key: 11, owner: id)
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
                        settings.setBytes(7, try Self.color(color))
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
