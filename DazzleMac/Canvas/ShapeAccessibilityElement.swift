import AppKit
import DazzleEngine

/// A shape on the canvas as VoiceOver finds it: named for what it says or
/// shows, picked by pressing it, with moving and resizing as its actions.
final class ShapeAccessibilityElement: NSAccessibilityElement {
    let shapeID: SlideShape.ID
    private weak var canvas: SlideCanvasView?

    init(shapeID: SlideShape.ID, canvas: SlideCanvasView) {
        self.shapeID = shapeID
        self.canvas = canvas
        super.init()
        setAccessibilityParent(canvas)
        setAccessibilityRole(.button)
    }

    /// Accessibility asks on the main thread, where the canvas and its deck live.
    private func read<Value: Sendable>(_ value: @MainActor (SlideCanvasView, SlideShape) -> Value) -> Value? {
        let canvas = canvas, shapeID = shapeID
        return MainActor.assumeIsolated {
            guard let canvas, let shape = canvas.deck.selectedSlide?.shapes.first(where: { $0.id == shapeID }) else { return nil }
            return value(canvas, shape)
        }
    }

    override func accessibilityLabel() -> String? { read { $1.accessibilityLabel } }

    override func accessibilityRoleDescription() -> String? { read { $1.accessibilityKind } }

    override func accessibilityValue() -> Any? {
        read { $1.isEditable ? nil : String(localized: "Canvas.Locked") } ?? nil
    }

    override func accessibilityIdentifier() -> String { read { "canvasShape.\($1.shapeID)" } ?? "" }

    override func accessibilityFrame() -> NSRect { read { $0.screenRect(ofSlideRect: $1.boundingBox) } ?? .zero }

    override func isAccessibilitySelected() -> Bool { read { canvas, shape in canvas.deck.state.isSelected(shape.id) } ?? false }

    override func isAccessibilityFocused() -> Bool {
        read { canvas, shape in canvas.window?.firstResponder === canvas && canvas.deck.state.selectedShapeID == shape.id } ?? false
    }

    override func accessibilityPerformPress() -> Bool {
        read { canvas, shape in
            canvas.window?.makeFirstResponder(canvas)
            canvas.deck.state.selectedShapeID = shape.id
            return true
        } ?? false
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard read({ canvas, shape in shape.isEditable && canvas.deck.canEditShapes }) == true else { return nil }
        return ShapeAdjustment.allCases.map { adjustment in
            NSAccessibilityCustomAction(name: adjustment.label) { [weak self] in
                self?.read { canvas, shape in
                    canvas.deck.edit { canvas.deck.state.adjust(shape.id, adjustment, in: &$0) }
                    return true
                } ?? false
            }
        }
    }
}
