@testable import Dazzle
@testable import DazzleEngine
import Foundation
import Testing

@MainActor
@Suite("What a screen reader is told about shapes")
struct ShapeAccessibilityTests {
    private func deck() -> (Presentation, EditorState) {
        var presentation = Presentation.blank
        let state = EditorState()
        state.reconcile(with: presentation)
        state.insertTextBox(in: &presentation)
        return (presentation, state)
    }

    @Test("A shape is named for its description, then its text, then its name")
    func labels() throws {
        var (presentation, state) = deck()
        let id = try #require(state.selectedShapeID)
        var shape: SlideShape { presentation.slides[0].shapes.first { $0.id == id }! }
        #expect(shape.accessibilityLabel == shape.name)
        #expect(shape.accessibilityKind == String(localized: "Menu.Insert.TextBox"))
        state.setText("Quarterly results", in: &presentation)
        #expect(shape.accessibilityLabel == "Quarterly results")
        state.setAltText("A chart of results", in: &presentation)
        #expect(shape.accessibilityLabel == "A chart of results")
        #expect(presentation.slides[0].accessibilitySummary.contains("A chart of results, " + shape.accessibilityKind))
    }

    @Test("Moving and resizing by steps changes the frame")
    func adjustments() throws {
        #if os(WASI)
        try loadWebTestStrings()
        #endif
        var (presentation, state) = deck()
        let id = try #require(state.selectedShapeID)
        var frame: CGRect { presentation.slides[0].shapes.first { $0.id == id }!.frame.points }
        let start = frame
        state.adjust(id, .moveRight, in: &presentation)
        state.adjust(id, .moveDown, in: &presentation)
        #expect(abs(frame.minX - start.minX - 10) < 0.01 && abs(frame.minY - start.minY - 10) < 0.01)
        state.adjust(id, .larger, in: &presentation)
        #expect(abs(frame.width - start.width * 1.1) < 0.01)
        #expect(abs(frame.midX - start.midX - 10) < 0.01)
        state.adjust(id, .smaller, in: &presentation)
        state.adjust(id, .moveLeft, in: &presentation)
        state.adjust(id, .moveUp, in: &presentation)
        #expect(abs(frame.midX - start.midX) < 0.01 && abs(frame.midY - start.midY) < 0.01)
        #expect(abs(frame.width - start.width * 0.99) < 0.01)
        for adjustment in ShapeAdjustment.allCases { #expect(!adjustment.label.hasPrefix("Accessibility.")) }
    }
}
