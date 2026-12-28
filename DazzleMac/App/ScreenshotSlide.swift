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
            case "animations": return shape.name == "Open" || shape.name == "開幕"
            case "text":
                return shape.text != nil
            case "chart":
                if case .chart = shape.kind { return true }
                return false
            default: return false
            }
        }
        if let item { deck.state.selectedShapeIDs = [item.id] }
        if panel == "comments" {
            deck.presentation.slides[index].comments = EditorState.festivalComments
            deck.state.presentedPanel = .comments
        } else if panel == "animations" {
            deck.state.presentedPanel = .animations
        }
    }

    static func arrange(_ controller: DocumentWindowController) {
        switch UserDefaults.standard.string(forKey: "ScreenshotPanel") {
        case "notes":
            if !controller.split.editor.areNotesShown { controller.split.editor.toggleNotes() }
        case "theme":
            controller.showTheme(nil)
        default: break
        }
    }
}
#endif
