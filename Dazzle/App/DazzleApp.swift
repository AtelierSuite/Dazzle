import DazzleEngine
import SwiftUI
import UIKit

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
                            .font(.custom(design == .paper ? "Georgia" : design == .midnight ? "Avenir Next" : "Arial", size: 26))
                            .frame(maxWidth: .infinity, minHeight: 78)
                            .foregroundStyle(design == .midnight ? Color.white : .black)
                            .background(design == .midnight ? Color(red: 0.067, green: 0.114, blue: 0.22) :
                                design == .paper ? Color(red: 0.99, green: 0.96, blue: 0.9) : .white, in: .rect(cornerRadius: 10))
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

struct DeckCommandContext {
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
                command("Menu.Insert.TextBox") { $0.insertTextBox(in: &$1) }
                Menu("Menu.Insert.Shape") {
                    ForEach(ShapeChoice.all, id: \.preset) { choice in
                        Button(choice.label) { deck.state.insertShape(choice.preset, in: &deck.presentation) }
                    }
                }
                Menu("Menu.Insert.Table") {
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
                command("Format.Indent", "]") { $0.changeIndent(by: 1, in: &$1) }
                command("Format.Outdent", "[") { $0.changeIndent(by: -1, in: &$1) }
            }
        }
        CommandMenu("ActionBar.Arrange") {
            if deck?.state.selectedShapeID != nil {
                command("Arrange.Front", "f", [.command, .shift]) { $0.arrangeSelectedShape(.front, in: &$1) }
                command("Arrange.Forward", "f", [.command, .shift, .option]) { $0.arrangeSelectedShape(.forward, in: &$1) }
                command("Arrange.Backward", "b", [.command, .shift, .option]) { $0.arrangeSelectedShape(.backward, in: &$1) }
                command("Arrange.Back", "b", [.command, .shift]) { $0.arrangeSelectedShape(.back, in: &$1) }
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
                command("Slide.Menu.Duplicate") { $0.duplicateSlides(at: slide.id, in: &$1) }
                command("Slide.Menu.Delete") { $0.deleteSlides(at: slide.id, in: &$1) }
                command(slide.isHidden ? "Slide.Menu.Show" : "Slide.Menu.Hide") { $0.toggleSlidesHidden(at: slide.id, in: &$1) }
                Button("Menu.Slide.Previous") { deck.step(false) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Menu.Slide.Next") { deck.step(true) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
            }
        }
        CommandMenu("Menu.Play") {
            if let deck, !deck.presentation.isInMasterView {
                Button("Toolbar.PlayFromCurrent") { deck.play(deck.state.selectedIndex(in: deck.presentation)) }
                    .keyboardShortcut("p", modifiers: [.command, .option])
                Button("Toolbar.PlayFromStart") { deck.play(0) }
                Button("Play.Rehearse") { deck.rehearse() }
                Button("Menu.Play.PreviewAnimations") { deck.state.previewAnimations(in: deck.presentation) }
            }
        }
    }
}
