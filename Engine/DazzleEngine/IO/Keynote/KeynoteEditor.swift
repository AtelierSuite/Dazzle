#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

public struct KeynoteEditor {
    private let source: KeynoteSource
    private var importedMedia: [String: Data] = [:]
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
                      let origin = source.slides[before.id], slide.notes == before.notes, slide.transition == before.transition,
                      slide.layoutPath == before.layoutPath, !slide.areCommentsModified,
                      slide.animations.elementsEqual(before.animations, by: { a, b in
                          a.shapeID == b.shapeID && a.effect == b.effect && a.duration == b.duration &&
                              a.trigger == b.trigger && a.delay == b.delay && a.source == b.source
                      }),
                      slide.autoAdvanceAfter == before.autoAdvanceAfter, slide.advancesOnClick == before.advancesOnClick,
                      slide.background == before.background, slide.shapes.count == before.shapes.count else {
                    throw KeynoteSaveError.unsupportedChange
                }
                var copies: [UInt64: UInt64] = [:]
                let node = try duplicate(origin.node, mapping: &copies)
                try edit(node) { $0.setBool(4, slide.isHidden) }
                for (new, old) in zip(slide.shapes, before.shapes) {
                    guard new.shapeID == old.shapeID, new.geometry == old.geometry, new.source == old.source,
                          new.edits.subtracting(old.edits).isSubset(of: [.text, .transform, .fill, .line, .effects]),
                          new.effects == old.effects, new.reflection == old.reflection else {
                        throw KeynoteSaveError.unsupportedChange
                    }
                    if new.text != old.text {
                        guard let storage = origin.textStorages[old.shapeID].flatMap({ copies[$0] }),
                              let previous = old.text, let current = new.text else { throw KeynoteSaveError.unsupportedChange }
                        try editText(storage, from: previous, to: current)
                    }
                    if let child = origin.drawables[old.shapeID].flatMap({ copies[$0] }) {
                        if new.frame != old.frame || new.rotation != old.rotation { try transform(child, from: old, to: new) }
                        try appearance(child, from: old, to: new)
                    }
                }
                order.append(node)
            }
        }
        if presentation.slides.map(\.id) != original.slides.map(\.id) { try reorder(order) }
    }

    private mutating func newSlide(_ slide: Slide) throws -> UInt64 {
        guard let reference = source.original.slides.first(where: { $0.layoutPath == slide.layoutPath }),
              let origin = source.slides[reference.id], let template = archive[origin.slide]?.message.reference(17),
              slide.notes.isEmpty, slide.comments.isEmpty, slide.animations.isEmpty, slide.transition == nil,
              slide.autoAdvanceAfter == nil, slide.background == nil else { throw KeynoteSaveError.unsupportedChange }
        var fields = ProtoFields()
        fields.setBytes(17, Self.reference(template))
        let id = try archive.append(KeynoteType.slide, fields: fields, near: origin.slide, references: [template])
        let target = KeynoteSlideOrigin(node: origin.node, slide: id, drawables: [:], textStorages: [:], notesStorage: nil)
        var drawables: [[UInt8]] = []
        for shape in slide.shapes {
            if shape.placeholder != nil && shape.text?.isEmpty == true { continue }
            let child = try insert(shape, original: reference, origin: target)
            try archive.reference(child, from: id)
            drawables.append(Self.reference(child))
        }
        fields.setRepeatedBytes(7, drawables)
        fields.setRepeatedBytes(42, drawables)
        try archive.replace(id, with: fields)
        var node = ProtoFields()
        node.setBytes(2, Self.reference(id))
        node.setBool(4, slide.isHidden)
        return try archive.append(KeynoteType.slideNode, fields: node, near: origin.node, references: [id])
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
        case KeynoteType.group: keys = [2]
        case KeynoteType.shapeInfo: keys = [4, 3, 2]
        case KeynoteType.note, 153, 8: keys = [1]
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

        let originalIDs = Set(before.shapes.map(\.shapeID))
        let existing = slide.shapes.filter { originalIDs.contains($0.shapeID) }
        let added = slide.shapes.filter { !originalIDs.contains($0.shapeID) }
        guard existing + added == slide.shapes else { throw KeynoteSaveError.unsupportedChange }
        for shape in added {
            let child = try insert(shape, original: before, origin: origin)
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
        try apply(existing, before: kept, origin: origin)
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
    mutating func insert(_ shape: SlideShape, original: Slide, origin: KeynoteSlideOrigin) throws -> UInt64 {
        guard shape.link == nil, shape.effects.isEmpty, shape.reflection == nil, shape.scene3D == nil, shape.shape3D == nil,
              !shape.flipsHorizontally, !shape.flipsVertically else { throw KeynoteSaveError.unsupportedChange }
        if let source = shape.source, let old = original.shapes.first(where: { $0.source == source }),
           let drawable = origin.drawables[old.shapeID] {
            guard shape.text == old.text, shape.kind == old.kind, shape.geometry == old.geometry else {
                throw KeynoteSaveError.unsupportedChange
            }
            var copies: [UInt64: UInt64] = [:]
            let copy = try duplicate(drawable, mapping: &copies)
            try transform(copy, from: old, to: shape)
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
        var fields = ProtoFields()
        if case .picture(let picture) = shape.kind, picture.media == nil, let path = picture.imagePath,
           picture.cropTop == 0, picture.cropBottom == 0, picture.cropLeft == 0, picture.cropRight == 0,
           let bytes = importedMedia[path], let ext = path.split(separator: ".").last {
            let data = try archive.insertImage(bytes, extension: ext.lowercased())
            fields.setBytes(1, drawable.bytes)
            fields.setBytes(11, Self.reference(data))
            return try archive.append(KeynoteType.image, fields: fields, near: origin.slide, dataReferences: [data])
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
            var storage = ProtoFields()
            storage.setBytes(3, Array(text.plainText.utf8))
            let id = try archive.append(KeynoteType.storage, fields: storage, near: origin.slide)
            fields.setBytes(4, Self.reference(id))
            references.append(id)
            var plain = text
            for i in plain.paragraphs.indices {
                plain.paragraphs[i].properties = ParagraphProperties()
                for j in plain.paragraphs[i].runs.indices { plain.paragraphs[i].runs[j].properties = RunProperties() }
            }
            if !text.plainText.isEmpty { try restyle(id, fields: storage, from: plain, to: text) }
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
        if new.fill != old.fill {
            var fill = ProtoFields()
            switch new.fill {
            case .solid(let value)?: fill.setBytes(1, try Self.color(value))
            case .gradient(let gradient)?:
                guard !gradient.stops.isEmpty, gradient.path == nil || gradient.path == .circle,
                      gradient.tileRect == .zero, gradient.fillToRect == .center, gradient.flip == nil,
                      !gradient.isScaled, gradient.rotatesWithShape != false else { throw KeynoteSaveError.unsupportedChange }
                var fields = ProtoFields()
                fields.setVarint(1, gradient.path == nil ? 0 : 1)
                fields.setRepeatedBytes(2, try gradient.stops.map { stop in
                    var item = ProtoFields()
                    item.setBytes(1, try Self.color(stop.color))
                    item.setFloat(2, Float(stop.position))
                    return item.bytes
                })
                fields.setFloat(3, 1)
                if gradient.path == nil {
                    fields.update(5) { $0.setFloat(2, Float(-gradient.angle * .pi / 180)) }
                }
                fill.setBytes(2, fields.bytes)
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
