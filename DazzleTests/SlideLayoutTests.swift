@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@MainActor
@Suite("Changing a slide's layout")
struct SlideLayoutTests {
    @Test("A slide moved to another layout keeps its text, takes the layout's places and saves")
    func changesLayout() throws {
        var presentation = Presentation.blank
        let state = EditorState()
        state.reconcile(with: presentation)
        let layouts = presentation.resources.orderedLayouts
        let original = try #require(presentation.layout(for: presentation.slides[0]))
        let other = try #require(layouts.first { layout in
            layout.path != original.path && layout.shapes.contains { $0.placeholder?.isFurniture == false }
        })
        let title = try #require(presentation.slides[0].shapes.firstIndex { $0.placeholder != nil })
        presentation.slides[0].shapes[title].text = TextBody(paragraphs: [Paragraph(runs: [TextRun(text: "Kept")])])
        presentation.slides[0].shapes[title].edits.insert(.text)

        state.setLayout(other.path, in: &presentation)
        let slide = presentation.slides[0]
        #expect(slide.layoutPath == other.path)
        #expect(slide.shapes.contains { $0.text?.plainText == "Kept" })
        for template in other.shapes {
            guard let placeholder = template.placeholder, !placeholder.isFurniture else { continue }
            #expect(slide.shapes.contains { $0.placeholder.map { placeholder.matches($0, byIndex: false) } ?? false })
        }

        let saved = try PPTXReader.presentation(from: PPTXWriter.data(from: presentation))
        #expect(saved.layout(for: saved.slides[0])?.name == other.name)
        #expect(saved.slides[0].shapes.contains { $0.text?.plainText == "Kept" })
    }

    @Test("Choosing the layout a slide already has changes nothing")
    func sameLayout() {
        var presentation = Presentation.blank
        let state = EditorState()
        state.reconcile(with: presentation)
        let before = presentation
        state.setLayout(presentation.slides[0].layoutPath, in: &presentation)
        #expect(presentation == before)
    }
}
