import DazzleEngine
import Foundation

extension DeckAutomation {
    @discardableResult
    static func replace(_ text: String, with replacement: String, matchesCase: Bool = false,
                        in presentation: inout Presentation) throws -> Int {
        guard !text.isEmpty else { throw Failure.emptyText }
        let matches = presentation.matches(for: FindQuery(text: text, matchesCase: matchesCase))
        guard !matches.isEmpty else { throw Failure.nothingFound(text) }
        presentation.replace(matches, with: replacement)
        return matches.count
    }

    static func setNotes(_ notes: String, ofSlide number: Int, in presentation: inout Presentation) throws {
        let index = try index(ofSlide: number, in: presentation)
        presentation.slides[index].notes = notes
        presentation.slides[index].areNotesModified = true
    }

    static func deleteSlide(_ number: Int, in presentation: inout Presentation) throws {
        let index = try index(ofSlide: number, in: presentation)
        guard presentation.slides.count > 1 else { throw Failure.lastSlide }
        presentation.slides.remove(at: index)
        presentation.isStructureModified = true
        presentation.settleSections()
    }

    static func layout(forTitle hasTitle: Bool, hasBody: Bool, in presentation: Presentation) -> SlideLayout? {
        let layouts = presentation.resources.orderedLayouts
        func hasPlaceholder(_ layout: SlideLayout, _ test: (Placeholder) -> Bool) -> Bool {
            layout.shapes.contains { $0.placeholder.map(test) ?? false }
        }
        let isBody: (Placeholder) -> Bool = { $0.type == nil || $0.type == "body" || $0.type == "obj" }
        let titled = layouts.filter { hasPlaceholder($0) { $0.type == "title" } }
        if hasBody {
            return titled.first { hasPlaceholder($0, isBody) && $0.shapes.filter { $0.placeholder.map(isBody) ?? false }.count == 1 }
                ?? titled.first { hasPlaceholder($0, isBody) }
                ?? layouts.first { hasPlaceholder($0, isBody) }
                ?? layouts.first
        }
        if hasTitle {
            return titled.first { !hasPlaceholder($0, isBody) && !hasPlaceholder($0) { $0.type == "subTitle" } }
                ?? titled.first
                ?? layouts.first
        }
        return layouts.first { !$0.shapes.contains { $0.placeholder.map { !$0.isFurniture } ?? false } } ?? layouts.first
    }

    @discardableResult
    static func addSlide(title: String?, points: [String], notes: String?, after: Int? = nil, using chosen: SlideLayout? = nil,
                         in presentation: inout Presentation) throws -> Int {
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let points = points.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let position: Int
        if let after {
            guard after >= 0, after <= presentation.slides.count else {
                throw Failure.noSuchSlide(after, count: presentation.slides.count)
            }
            position = after
        } else {
            position = presentation.slides.count
        }
        guard let layout = chosen ?? layout(forTitle: title != nil, hasBody: !points.isEmpty, in: presentation) else {
            throw Failure.noSuchSlide(position + 1, count: presentation.slides.count)
        }
        var slide = Slide(layoutPath: layout.path)
        slide.relationships = [Relationship(
            id: "rId1", type: OOXML.RelationshipType.slideLayout,
            target: "../slideLayouts/" + (layout.path as NSString).lastPathComponent
        )]
        var nextID = 2
        var titleFilled = false
        var bodyFilled = false
        for template in layout.shapes {
            guard let placeholder = template.placeholder, !placeholder.isFurniture else { continue }
            var shape = SlideShape(shapeID: nextID, name: template.name, kind: .shape, frame: template.frame, hasOwnFrame: false)
            shape.placeholder = placeholder
            var body = TextBody(paragraphs: [Paragraph(runs: [])])
            if placeholder.isTitle, !titleFilled, let title {
                body.setPlainText(title)
                titleFilled = true
            } else if !placeholder.isTitle, placeholder.type != "pic", !bodyFilled, !points.isEmpty {
                body.setPlainText(points.joined(separator: "\n"))
                bodyFilled = true
            }
            shape.text = body
            slide.shapes.append(shape)
            nextID += 1
        }
        if let notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            slide.notes = notes
            slide.areNotesModified = true
        }
        slide.isModified = true
        presentation.slides.insert(slide, at: position)
        presentation.isStructureModified = true
        presentation.settleSections()
        return position + 1
    }

    static func presentation(title: String, subtitle: String?, slides drafts: [(title: String, points: [String], notes: String)],
                             from template: Presentation = .blank) throws -> Presentation {
        var presentation = template
        if let first = presentation.slides.indices.first {
            for index in presentation.slides[first].shapes.indices {
                guard let placeholder = presentation.slides[first].shapes[index].placeholder else { continue }
                var body = presentation.slides[first].shapes[index].text ?? TextBody(paragraphs: [Paragraph(runs: [])])
                if placeholder.isTitle {
                    body.setPlainText(title)
                } else if placeholder.type == "subTitle", let subtitle = subtitle?.nilIfEmpty {
                    body.setPlainText(subtitle)
                } else {
                    continue
                }
                presentation.slides[first].shapes[index].text = body
                presentation.slides[first].shapes[index].edits.insert(.text)
                presentation.slides[first].isModified = true
            }
        }
        for draft in drafts {
            try addSlide(title: draft.title, points: draft.points, notes: draft.notes, in: &presentation)
        }
        presentation.properties.title = title
        presentation.arePropertiesModified = true
        return presentation
    }
}
