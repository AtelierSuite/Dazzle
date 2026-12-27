import DazzleEngine
import SwiftUI
import UIKit

#if DEBUG && ATELIER_SCREENSHOTS && targetEnvironment(simulator)
@main
struct DazzleApp: App {
    @State private var document: DazzleDocument
    private let source: URL

    init() {
        guard Bundle.main.object(forInfoDictionaryKey: "AtelierScreenshotBuild") as? Bool == true,
              let name = UserDefaults.standard.string(forKey: "ScreenshotDocument"),
              name == (name as NSString).lastPathComponent,
              !name.hasPrefix(".") else { fatalError("Run capture.sh to stage a sample document") }
        let url = URL.cachesDirectory.appending(path: "ScreenshotSamples").appending(path: name)
        source = url
        do {
            let presentation = try PPTXReader.presentation(from: Data(contentsOf: url))
            _document = State(initialValue: DazzleDocument(presentation: presentation))
        } catch {
            fatalError("Cannot read the sample document: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                DeckView(document: $document, fileURL: source)
                    .navigationTitle(source.deletingPathExtension().lastPathComponent)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }
}
#else
@main
struct DazzleApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        DazzleLaunchScene()
        DocumentGroup(newDocument: DazzleDocument()) { configuration in
            if let data = configuration.document.protectedData {
                ProtectedCopyView(data: data, name: configuration.fileURL?.deletingPathExtension().lastPathComponent ?? "Presentation")
            } else if configuration.document.needsDesign {
                NewPresentationView(document: configuration.$document)
            } else {
                DeckView(document: configuration.$document, fileURL: configuration.fileURL)
            }
        }
        .commands { DeckCommands() }
    }
}

private struct NewPresentationView: View {
    @Binding var document: DazzleDocument
    @State private var standardSize = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Picker("SlideSize.Standard", selection: $standardSize) {
                    Text("SlideSize.Widescreen").tag(false)
                    Text("SlideSize.Standard").tag(true)
                }.pickerStyle(.segmented)
                ForEach(PresentationTemplate.Design.allCases, id: \.self) { design in
                    Button {
                        do {
                            document = DazzleDocument(presentation: try design.make(standard: standardSize))
                        } catch { message = error.localizedDescription }
                    } label: {
                        Text(verbatim: design.rawValue)
                            .font(.custom(design.font, size: 26))
                            .frame(maxWidth: .infinity, minHeight: 78)
                            .foregroundStyle(Color(red: design.foreground.red, green: design.foreground.green, blue: design.foreground.blue))
                            .background(Color(red: design.background.red, green: design.background.green, blue: design.background.blue),
                                        in: .rect(cornerRadius: 10))
                    }.listRowBackground(Color.clear)
                }
            }.navigationTitle("Panel.Theme.Title")
        }
        .alert("Alert.Error.Title", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("Common.OK", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }
}
#endif

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        RemoteControlServer.shared.activate()
        return true
    }

    /// A display connected by cable or AirPlay arrives as a scene of its own.
    /// Giving it a delegate is what makes it show the audience's view rather
    /// than mirror the device; every other scene is left to SwiftUI.
    func application(
        _ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowExternalDisplayNonInteractive {
            configuration.delegateClass = ExternalDisplaySceneDelegate.self
        }
        return configuration
    }
}

@Observable
final class DeckMenuState {
    enum Zoom { case zoomIn, zoomOut, fit, actual }
    var zoom: Zoom?
    var navigator = true
    var equation = ""
    var workbook: EmbeddedWorkbook?
    var viewingModel = false
    var recordingNarration = false
    var editingWorkbook = false
    var diagram = DiagramOutline()
    var editingDiagram = false
    var editingEquation = false
    var choosingFile = false
    var choosingReplacement = false
    var isPickingTableSize = false
    var customShows = false
    var renamingLayout = false
    var layoutName = ""
}

struct DeckCommandContext {
    let menu: DeckMenuState
    let playCustomShow: (CustomShow.ID) -> Void
    let state: EditorState
    @Binding var presentation: Presentation
    let play: (Int) -> Void
    let rehearse: () -> Void
    let step: (Bool) -> Void
}

extension FocusedValues {
    @Entry var deckCommands: DeckCommandContext?
}

private struct DeckCommands: Commands {
    @FocusedValue(\.deckCommands) private var deck

    private func command(_ label: LocalizedStringKey, _ key: KeyEquivalent? = nil, _ modifiers: EventModifiers = .command,
                         action: @escaping (EditorState, inout Presentation) -> Void) -> some View {
        Button(label) {
            guard let deck else { return }
            action(deck.state, &deck.presentation)
        }.keyboardShortcut(key.map { KeyboardShortcut($0, modifiers: modifiers) })
    }

    var body: some Commands {
        CommandMenu("Menu.Insert") {
            if let deck, deck.state.selectedSlide(in: deck.presentation)?.canEditShapes == true {
                Button("Menu.Insert.Choose") { deck.menu.choosingFile = true }
                    .keyboardShortcut("v", modifiers: [.command, .shift])
                Button("Model.View") { deck.menu.viewingModel = true }
                command("Play.Camera") { $0.insertShape("dazzleCamera", in: &$1) }
                Button("Record.Narration") { deck.menu.recordingNarration = true }
                Button("Workbook.Title") {
                    deck.menu.workbook = deck.state.selectedWorkbook(in: deck.presentation)
                    deck.menu.editingWorkbook = true
                }
                Button("Insert.Diagram") {
                    deck.menu.diagram = deck.state.selectedDiagram(in: deck.presentation) ?? DiagramOutline()
                    deck.menu.editingDiagram = true
                }
                Button("Insert.Equation") {
                    deck.menu.equation = deck.state.selectedEquation(in: deck.presentation)?.editingText ?? ""
                    deck.menu.editingEquation = true
                }
                Button("ActionBar.Draw") {
                    deck.state.selectedShapeID = nil
                    deck.state.presentedPanel = nil
                    deck.state.isDrawing = true
                }
                command("Menu.Insert.TextBox") { $0.insertTextBox(in: &$1) }
                Menu("Menu.Insert.Shape") {
                    ForEach(ShapeChoice.all, id: \.preset) { choice in
                        Button(choice.label) { deck.state.insertShape(choice.preset, in: &deck.presentation) }
                    }
                }
                Menu("Menu.Insert.Table") {
                    Button("3 × 4") { deck.state.insertTable(rows: 4, columns: 3, in: &deck.presentation) }
                    Button("Table.Other") { deck.menu.isPickingTableSize = true }
                    ForEach(2...5, id: \.self) { size in
                        Button("\(size) × \(size)") { deck.state.insertTable(rows: size, columns: size, in: &deck.presentation) }
                    }
                }
                Menu("Menu.Insert.Chart") {
                    ForEach(Chart.Kind.insertable, id: \.self) { kind in
                        Button(kind.label) { deck.state.insertChart(kind, in: &deck.presentation) }
                    }
                }
            }
        }
        CommandMenu("Menu.Format") {
            if deck?.state.selectedShapeID != nil {
                command("Format.Bold", "b") { $0.toggleBold(in: &$1) }
                command("Format.Italic", "i") { $0.toggleItalic(in: &$1) }
                command("Format.Underline", "u") { $0.toggleUnderline(in: &$1) }
                command("Format.Strikethrough") { $0.toggleStrikethrough(in: &$1) }
                command("Menu.Format.Bigger", "+") { $0.stepFontSize(by: 2, in: &$1) }
                command("Menu.Format.Smaller", "-") { $0.stepFontSize(by: -2, in: &$1) }
                command("Format.Superscript", "=", [.command, .control]) { $0.toggleBaseline(superscript: true, in: &$1) }
                command("Format.Subscript", "-", [.command, .control]) { $0.toggleBaseline(superscript: false, in: &$1) }
                Divider()
                command("Menu.Format.AlignLeft", "{") { $0.setAlignment(.left, in: &$1) }
                command("Menu.Format.Centre", "|") { $0.setAlignment(.center, in: &$1) }
                command("Menu.Format.AlignRight", "}") { $0.setAlignment(.right, in: &$1) }
                command("Menu.Format.Justify") { $0.setAlignment(.justified, in: &$1) }
                command("Format.List.Bullets") { $0.setListStyle($0.listStyle(in: $1) == .bullets ? .none : .bullets, in: &$1) }
                command("Format.List.Numbers") { $0.setListStyle($0.listStyle(in: $1) == .numbers ? .none : .numbers, in: &$1) }
                command("Format.Indent", "]") { $0.changeIndent(by: 1, in: &$1) }
                command("Format.Outdent", "[") { $0.changeIndent(by: -1, in: &$1) }
            }
            if let deck, let shape = deck.state.selectedShape(in: deck.presentation),
               shape.isPicture, shape.isEditable, !deck.state.hasMultipleSelection {
                if shape.rotation == 0 {
                    Button("Picture.Crop") {
                        deck.state.croppingShapeID = deck.state.croppingShapeID == shape.id ? nil : shape.id
                    }
                }
                command("Picture.ResetCrop") { $0.resetCrop(in: &$1) }
                Button("Picture.Replace") { deck.menu.choosingReplacement = true }
            }
            if let deck, deck.state.canEditTheme(in: deck.presentation) {
                Button("Toolbar.Theme") { deck.state.presentedPanel = .theme }
            }
        }
        CommandMenu("ActionBar.Arrange") {
            if deck?.state.selectedShapeID != nil {
                command("Arrange.Front", "f", [.command, .shift]) { $0.arrangeSelectedShape(.front, in: &$1) }
                command("Arrange.Forward", "f", [.command, .shift, .option]) { $0.arrangeSelectedShape(.forward, in: &$1) }
                command("Arrange.Backward", "b", [.command, .shift, .option]) { $0.arrangeSelectedShape(.backward, in: &$1) }
                command("Arrange.Back", "b", [.command, .shift]) { $0.arrangeSelectedShape(.back, in: &$1) }
                if let deck {
                    Menu("Menu.Arrange.AlignObjects") {
                        AlignButtons(presentation: deck.$presentation, state: deck.state)
                    }
                }
                command("Arrange.RotateLeft") { $0.rotateSelectedShape(clockwise: false, in: &$1) }
                command("Arrange.RotateRight") { $0.rotateSelectedShape(clockwise: true, in: &$1) }
                command("Arrange.FlipHorizontal") { $0.flipSelectedShape(horizontally: true, in: &$1) }
                command("Arrange.FlipVertical") { $0.flipSelectedShape(horizontally: false, in: &$1) }
                command("Arrange.Group", "g", [.command, .option]) { $0.groupSelectedShapes(in: &$1) }
                command("Arrange.Ungroup", "g", [.command, .option, .shift]) { $0.ungroupSelectedShape(in: &$1) }
            }
        }
        CommandMenu("Menu.Slide") {
            if let deck, let slide = deck.state.selectedSlide(in: deck.presentation), !deck.presentation.isInMasterView {
                command("Slide.New", "n", [.command, .shift]) { state, presentation in
                    if let layout = presentation.layout(for: slide) ?? presentation.resources.orderedLayouts.first {
                        state.addSlide(using: layout, in: &presentation)
                    }
                }
                Menu("Menu.Slide.NewWithLayout") {
                    ForEach(deck.presentation.resources.orderedLayouts, id: \.path) { layout in
                        Button(layout.name) { deck.state.addSlide(using: layout, in: &deck.presentation) }
                    }
                }
                Button("Toolbar.HeaderFooter") { deck.state.presentedPanel = .headerFooter }
                command("Slide.Menu.Duplicate") { $0.duplicateSlides(at: slide.id, in: &$1) }
                command("Slide.Menu.Delete") { $0.deleteSlides(at: slide.id, in: &$1) }
                    .disabled(deck.state.slideIDs(for: slide.id, in: deck.presentation).count == deck.presentation.slides.count)
                command(slide.isHidden ? "Slide.Menu.Show" : "Slide.Menu.Hide") { $0.toggleSlidesHidden(at: slide.id, in: &$1) }
                command("Slide.Menu.MoveUp") { $0.stepSlides(at: slide.id, forward: false, in: &$1) }
                    .disabled(!deck.state.canStepSlides(at: slide.id, forward: false, in: deck.presentation))
                command("Slide.Menu.MoveDown") { $0.stepSlides(at: slide.id, forward: true, in: &$1) }
                    .disabled(!deck.state.canStepSlides(at: slide.id, forward: true, in: deck.presentation))
                Button("Menu.Slide.Previous") { deck.step(false) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Menu.Slide.Next") { deck.step(true) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
            }
            if let deck, deck.presentation.isInMasterView, let slide = deck.state.selectedSlide(in: deck.presentation) {
                command("MasterView.NewLayout") { $0.addLayout(in: &$1) }
                if slide.role != .master {
                    Button("MasterView.Rename") {
                        deck.menu.layoutName = slide.layoutName ?? ""
                        deck.menu.renamingLayout = true
                    }
                    command("MasterView.Duplicate") { $0.duplicateSlide(slide.id, in: &$1) }
                    command("MasterView.Delete") { $0.deleteSlide(slide.id, in: &$1) }
                        .disabled(!deck.state.canDeleteLayout(slide.id, in: deck.presentation))
                }
            }
        }
        CommandGroup(replacing: .sidebar) {
            if let deck {
                Button("Menu.View.Navigator") { deck.menu.navigator.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .control])
                Button("Menu.View.Inspector") { deck.state.presentedPanel = .format }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button("Menu.View.Notes") { deck.state.presentedPanel = .notes }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                command(deck.presentation.isInMasterView ? "MasterView.Close" : "Toolbar.EditMasters", "m", [.command, .option]) {
                    state, presentation in
                    state.endEditingText()
                    if presentation.isInMasterView { state.leaveMasterView(in: &presentation) }
                    else { state.enterMasterView(in: &presentation) }
                }.disabled(!deck.presentation.isInMasterView && !deck.presentation.canEditMasters)
                Button("Menu.View.ZoomIn") { deck.menu.zoom = .zoomIn }.keyboardShortcut(">")
                Button("Menu.View.ZoomOut") { deck.menu.zoom = .zoomOut }.keyboardShortcut("<")
                Button("Menu.View.ActualSize") { deck.menu.zoom = .actual }.keyboardShortcut("0")
                Button("Menu.View.ZoomToFit") { deck.menu.zoom = .fit }.keyboardShortcut("0", modifiers: [.command, .shift])
            }
        }
        CommandMenu("Menu.Play") {
            if let deck, !deck.presentation.isInMasterView {
                Button("Toolbar.PlayFromCurrent") { deck.play(deck.state.selectedIndex(in: deck.presentation)) }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                Button("Toolbar.PlayFromStart") { deck.play(0) }
                Button("Play.Rehearse") { deck.rehearse() }
                if !deck.presentation.customShows.isEmpty {
                    Menu("Toolbar.PlayCustomShow") {
                        ForEach(deck.presentation.customShows) { show in
                            Button(show.name) { deck.playCustomShow(show.id) }
                        }
                    }
                }
                Button("Menu.Play.CustomShows") { deck.menu.customShows = true }
                Button("Menu.Play.PreviewAnimations") { deck.state.previewAnimations(in: deck.presentation) }
            }
        }
    }
}
