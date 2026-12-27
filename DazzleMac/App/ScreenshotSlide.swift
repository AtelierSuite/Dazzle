#if DEBUG && ATELIER_SCREENSHOTS
import DazzleEngine
import Foundation

@MainActor
enum ScreenshotSlide {
    static func stage(_ deck: Deck) {
        let defaults = UserDefaults.standard
        let index = defaults.integer(forKey: "ScreenshotSlide") - 1
        guard deck.presentation.slides.indices.contains(index) else { return }
        let slide = deck.presentation.slides[index]
        deck.state.selectSlide(slide.id)
        let panel = defaults.string(forKey: "ScreenshotPanel")
        let item = slide.shapes.first { shape in
            switch panel {
            case "format": return shape.name == "FestivalCard"
            case "chart":
                if case .chart = shape.kind { return true }
                return false
            default: return false
            }
        }
        if let item { deck.state.selectedShapeIDs = [item.id] }
    }
}
#endif
