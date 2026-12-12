import AppIntents
import DazzleEngine
import Foundation
import UniformTypeIdentifiers

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct OpenPresentationIntent: OpenIntent {
    static let title: LocalizedStringResource = "Intent.OpenPresentation.Title"
    static let description = IntentDescription("Intent.OpenPresentation.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Presentation", description: "Intent.Parameter.Presentation.Description")
    var target: PresentationEntity

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let url = PresentationLibrary.location(of: target.id) else {
            throw PresentationLibrary.Failure.unreachable(target.name)
        }
        try await PresentationOpener.open(url)
        return .result()
    }
}

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct GetPresentationContentsIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.GetContents.Title"
    static let description = IntentDescription("Intent.GetContents.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Presentation", description: "Intent.Parameter.Presentation.Description")
    var presentation: PresentationEntity?

    @Parameter(title: "Intent.Parameter.Slides", description: "Intent.Parameter.Slides.Description")
    var slides: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.GetContents.Summary \(\.$presentation)") {
            \.$slides
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let target = try PresentationEntity.target(presentation, else: $presentation.needsValueError("Intent.Presentation.Which"))
        let deck = try target.open()
        let numbers = try DeckAutomation.slideNumbers(slides, in: deck)
        let heading = String(format: String(localized: "Automation.Content.Presentation"), target.name, deck.slides.count)
        return .result(value: heading + "\n\n" + DeckAutomation.contents(of: deck, slides: numbers))
    }
}

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct FindInPresentationIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.FindInPresentation.Title"
    static let description = IntentDescription("Intent.FindInPresentation.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Text", description: "Intent.Parameter.FindText.Description")
    var text: String

    @Parameter(title: "Intent.Parameter.Presentation", description: "Intent.Parameter.Presentation.Description")
    var presentation: PresentationEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.FindInPresentation.Summary \(\.$text) \(\.$presentation)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        let target = try PresentationEntity.target(presentation, else: $presentation.needsValueError("Intent.Presentation.Which"))
        return .result(value: DeckAutomation.find(text, in: try target.open()))
    }
}

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct GetSlideImageIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.GetSlideImage.Title"
    static let description = IntentDescription("Intent.GetSlideImage.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Presentation", description: "Intent.Parameter.Presentation.Description")
    var presentation: PresentationEntity?

    @Parameter(title: "Intent.Parameter.Slide", description: "Intent.Parameter.Slide.Description")
    var slide: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.GetSlideImage.Summary \(\.$slide) \(\.$presentation)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let target = try PresentationEntity.target(presentation, else: $presentation.needsValueError("Intent.Presentation.Which"))
        let deck = try target.open()
        let number = target.slide(slide) ?? 1
        let index = try DeckAutomation.index(ofSlide: number, in: deck)
        guard let data = SlideExporter.image(of: deck.slides[index], in: deck, width: 1600, format: .png) else {
            throw PresentationLibrary.Failure.unreachable(target.name)
        }
        return .result(value: IntentFile(data: data, filename: "\(target.name) \(number).png", type: .png))
    }
}

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct AddSlideIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.AddSlide.Title"
    static let description = IntentDescription("Intent.AddSlide.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Presentation", description: "Intent.Parameter.Presentation.Description")
    var presentation: PresentationEntity?

    @Parameter(title: "Intent.Parameter.SlideTitle", description: "Intent.Parameter.SlideTitle.Description")
    var slideTitle: String?

    @Parameter(title: "Intent.Parameter.Points", description: "Intent.Parameter.Points.Description")
    var points: [String]?

    @Parameter(title: "Intent.Parameter.Notes", description: "Intent.Parameter.NewNotes.Description")
    var notes: String?

    @Parameter(title: "Intent.Parameter.After", description: "Intent.Parameter.After.Description")
    var after: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.AddSlide.Summary \(\.$slideTitle) \(\.$presentation)") {
            \.$points
            \.$notes
            \.$after
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let target = try PresentationEntity.target(presentation, else: $presentation.needsValueError("Intent.Presentation.Which"))
        let number = try target.change { deck in
            try DeckAutomation.addSlide(title: slideTitle, points: points ?? [], notes: notes, after: after, in: &deck)
        }
        return .result(value: number, dialog: "Intent.AddSlide.Done \(number) \(target.name)")
    }
}

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct SetSpeakerNotesIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.SetNotes.Title"
    static let description = IntentDescription("Intent.SetNotes.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Presentation", description: "Intent.Parameter.Presentation.Description")
    var presentation: PresentationEntity?

    @Parameter(title: "Intent.Parameter.Slide", description: "Intent.Parameter.Slide.Description")
    var slide: Int?

    @Parameter(title: "Intent.Parameter.Notes", description: "Intent.Parameter.Notes.Description")
    var notes: String

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.SetNotes.Summary \(\.$slide) \(\.$presentation) \(\.$notes)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try PresentationEntity.target(presentation, else: $presentation.needsValueError("Intent.Presentation.Which"))
        guard let number = target.slide(slide) else { throw $slide.needsValueError("Intent.Slide.Which") }
        let deck = try target.open()
        let existing = deck.slides[try DeckAutomation.index(ofSlide: number, in: deck)].notes
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !existing.isEmpty {
            try await requestConfirmation(actionName: .set, dialog: "Intent.SetNotes.Confirm \(number) \(existing)")
        }
        try target.change { try DeckAutomation.setNotes(notes, ofSlide: number, in: &$0) }
        return .result(dialog: "Intent.SetNotes.Done \(number)")
    }
}

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct ReplaceTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.ReplaceText.Title"
    static let description = IntentDescription("Intent.ReplaceText.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Presentation", description: "Intent.Parameter.Presentation.Description")
    var presentation: PresentationEntity?

    @Parameter(title: "Intent.Parameter.Text", description: "Intent.Parameter.ReplaceText.Description")
    var text: String

    @Parameter(title: "Intent.Parameter.Replacement", description: "Intent.Parameter.Replacement.Description")
    var replacement: String

    @Parameter(title: "Intent.Parameter.MatchCase", description: "Intent.Parameter.MatchCase.Description", default: false)
    var matchesCase: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.ReplaceText.Summary \(\.$text) \(\.$replacement) \(\.$presentation)") {
            \.$matchesCase
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
        let target = try PresentationEntity.target(presentation, else: $presentation.needsValueError("Intent.Presentation.Which"))
        let count = try target.open().matches(for: FindQuery(text: text, matchesCase: matchesCase)).count
        guard count > 0 else { throw DeckAutomation.Failure.nothingFound(text) }
        try await requestConfirmation(actionName: .custom(
            acceptLabel: "Intent.ReplaceText.Accept", acceptAlternatives: [], denyLabel: "Intent.Cancel",
            denyAlternatives: [], destructive: false
        ), dialog: "Intent.ReplaceText.Confirm \(count) \(text) \(replacement)")
        let replaced = try target.change {
            try DeckAutomation.replace(text, with: replacement, matchesCase: matchesCase, in: &$0)
        }
        return .result(value: replaced, dialog: "Intent.ReplaceText.Done \(replaced)")
    }
}

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct DeleteSlideIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.DeleteSlide.Title"
    static let description = IntentDescription("Intent.DeleteSlide.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Presentation", description: "Intent.Parameter.Presentation.Description")
    var presentation: PresentationEntity?

    @Parameter(title: "Intent.Parameter.Slide", description: "Intent.Parameter.Slide.Description")
    var slide: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.DeleteSlide.Summary \(\.$slide) \(\.$presentation)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let target = try PresentationEntity.target(presentation, else: $presentation.needsValueError("Intent.Presentation.Which"))
        guard let number = target.slide(slide) else { throw $slide.needsValueError("Intent.Slide.Which") }
        let deck = try target.open()
        let index = try DeckAutomation.index(ofSlide: number, in: deck)
        let title = deck.slides[index].title ?? DeckAutomation.outline(of: deck)[index]
        try await requestConfirmation(actionName: .custom(
            acceptLabel: "Intent.DeleteSlide.Accept", acceptAlternatives: [], denyLabel: "Intent.Cancel",
            denyAlternatives: [], destructive: true
        ), dialog: "Intent.DeleteSlide.Confirm \(number) \(title)")
        try target.change { try DeckAutomation.deleteSlide(number, in: &$0) }
        return .result(dialog: "Intent.DeleteSlide.Done \(number)")
    }
}

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct CreatePresentationIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.CreatePresentation.Title"
    static let description = IntentDescription("Intent.CreatePresentation.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.PresentationTitle", description: "Intent.Parameter.PresentationTitle.Description")
    var presentationTitle: String

    @Parameter(title: "Intent.Parameter.Subtitle", description: "Intent.Parameter.Subtitle.Description")
    var subtitle: String?

    @Parameter(title: "Intent.Parameter.SlideDrafts", description: "Intent.Parameter.SlideDrafts.Description")
    var slides: [SlideDraft]?

    @Parameter(title: "Intent.Parameter.OpenAfter", description: "Intent.Parameter.OpenAfter.Description", default: true)
    var opensAfterwards: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.CreatePresentation.Summary \(\.$presentationTitle)") {
            \.$subtitle
            \.$slides
            \.$opensAfterwards
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<PresentationEntity> & ProvidesDialog {
        let drafts = (slides ?? []).map { (title: $0.title, points: $0.points, notes: $0.notes) }
        let deck = try DeckAutomation.presentation(title: presentationTitle, subtitle: subtitle, slides: drafts)
        let record = try PresentationLibrary.create(deck, named: presentationTitle)
        if opensAfterwards, let url = PresentationLibrary.location(of: record.id) {
            try? await PresentationOpener.open(url)
        }
        return .result(value: PresentationEntity(record),
                       dialog: "Intent.CreatePresentation.Done \(record.name) \(deck.slides.count)")
    }
}

@available(iOS 27.3, macOS 27.3, *)
enum PresentationExportFormat: String, AppEnum {
    case pdf, powerPoint

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Intent.Format.Type")
    static let caseDisplayRepresentations: [PresentationExportFormat: DisplayRepresentation] = [
        .pdf: DisplayRepresentation(title: "Intent.Format.PDF"),
        .powerPoint: DisplayRepresentation(title: "Intent.Format.PowerPoint"),
    ]
}

@available(iOS 27.3, macOS 27.3, *)
@AppIntent(.tool)
struct ExportPresentationIntent: AppIntent {
    static let title: LocalizedStringResource = "Intent.ExportPresentation.Title"
    static let description = IntentDescription("Intent.ExportPresentation.Description")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Intent.Parameter.Presentation", description: "Intent.Parameter.Presentation.Description")
    var presentation: PresentationEntity?

    @Parameter(title: "Intent.Parameter.Format", description: "Intent.Parameter.Format.Description", default: .pdf)
    var format: PresentationExportFormat

    static var parameterSummary: some ParameterSummary {
        Summary("Intent.ExportPresentation.Summary \(\.$presentation) \(\.$format)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let target = try PresentationEntity.target(presentation, else: $presentation.needsValueError("Intent.Presentation.Which"))
        let deck = try target.open()
        switch format {
        case .pdf:
            let slides = deck.visibleSlideIndices.map { deck.slides[$0] }
            let data = SlideExporter.pdf(of: slides, in: deck, title: target.name)
            return .result(value: IntentFile(data: data, filename: target.name + ".pdf", type: .pdf))
        case .powerPoint:
            let data = try PPTXWriter.data(from: deck)
            return .result(value: IntentFile(data: data, filename: target.name + ".pptx", type: .openXMLPresentation))
        }
    }
}

@available(iOS 27.3, macOS 27.3, *)
@AppEntity(.generable)
struct SlideDraft {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Intent.SlideDraft.Type")
    static let defaultQuery = SlideDraftQuery()

    var id = UUID()

    @Property(title: "Intent.SlideDraft.Title", description: "Intent.SlideDraft.Title.Description")
    var title: String

    @Property(title: "Intent.SlideDraft.Points", description: "Intent.SlideDraft.Points.Description")
    var points: [String]

    @Property(title: "Intent.SlideDraft.Notes", description: "Intent.SlideDraft.Notes.Description")
    var notes: String

    init() {
        title = ""
        points = []
        notes = ""
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }
}

@available(iOS 27.3, macOS 27.3, *)
struct SlideDraftQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [SlideDraft] { [] }
}
