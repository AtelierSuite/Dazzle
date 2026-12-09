#if canImport(CoreGraphics)
import CoreGraphics
#endif
import DazzleEngine
import Foundation

/// What a screen reader is told about the shapes on a slide, the same on every platform.
extension SlideShape {
    /// What the shape is: a picture, a table, a text box…
    var accessibilityKind: String {
        switch kind {
        case .picture(let picture): picture.standInLabel
        case .table: String(localized: "Menu.Insert.Table")
        case .chart: String(localized: "Menu.Insert.Chart")
        case .diagram: "SmartArt"
        case .group: String(localized: "Accessibility.Kind.Group")
        case .connector: String(localized: "Accessibility.Kind.Line")
        case .unsupported(let label): label
        case .shape: isTextBox || placeholder != nil ? String(localized: "Menu.Insert.TextBox") : String(localized: "Menu.Insert.Shape")
        }
    }

    /// What the shape says or shows: its description, or else its text, or else its name.
    var accessibilityLabel: String {
        if let description = altText?.trimmingCharacters(in: .whitespacesAndNewlines), !description.isEmpty { return description }
        let text = accessibilityText
        return text.isEmpty ? name : text
    }

    private var accessibilityText: String {
        switch kind {
        case .group(let group): group.children.filter { !$0.isHidden }.map(\.accessibilityText).filter { !$0.isEmpty }.joined(separator: ", ")
        case .diagram(let members): members.map(\.accessibilityText).filter { !$0.isEmpty }.joined(separator: ", ")
        case .table(let table):
            table.rows.flatMap(\.cells).compactMap { $0.text?.plainText.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }.joined(separator: ", ")
        case .chart(let chart?): chart.title ?? ""
        default: text?.plainText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
    }
}

extension Slide {
    /// Everything on the slide as it is read out, in reading order: back to front, as PowerPoint reads it.
    var accessibilitySummary: String {
        shapes.filter { !$0.isHidden }.map { "\($0.accessibilityLabel), \($0.accessibilityKind)" }.joined(separator: ". ")
    }
}

/// Moving and resizing a shape a step at a time, for people who don't drag.
enum ShapeAdjustment: String, CaseIterable, Identifiable {
    case moveLeft, moveRight, moveUp, moveDown, larger, smaller

    var id: String { rawValue }

    var label: String {
        switch self {
        case .moveLeft: String(localized: "Accessibility.Move.Left")
        case .moveRight: String(localized: "Accessibility.Move.Right")
        case .moveUp: String(localized: "Accessibility.Move.Up")
        case .moveDown: String(localized: "Accessibility.Move.Down")
        case .larger: String(localized: "Accessibility.Larger")
        case .smaller: String(localized: "Accessibility.Smaller")
        }
    }

    /// `frame`, in points, after the step: ten points along, or a tenth larger or smaller about its middle.
    func applied(to frame: CGRect) -> CGRect {
        switch self {
        case .moveLeft: frame.offsetBy(dx: -10, dy: 0)
        case .moveRight: frame.offsetBy(dx: 10, dy: 0)
        case .moveUp: frame.offsetBy(dx: 0, dy: -10)
        case .moveDown: frame.offsetBy(dx: 0, dy: 10)
        case .larger: frame.insetBy(dx: -frame.width * 0.05, dy: -frame.height * 0.05)
        case .smaller: frame.insetBy(dx: frame.width * 0.05, dy: frame.height * 0.05)
        }
    }
}

extension EditorState {
    func adjust(_ id: SlideShape.ID, _ adjustment: ShapeAdjustment, in presentation: inout Presentation) {
        guard let shape = selectedSlide(in: presentation)?.shapes.first(where: { $0.id == id }), shape.isEditable else { return }
        setFrames([id: adjustment.applied(to: shape.frame.points)], in: &presentation)
    }
}
