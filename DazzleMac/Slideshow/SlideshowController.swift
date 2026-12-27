import AppKit
import DazzleEngine

/// Plays a presentation: the slides fill a screen for the audience, and
/// with a second display connected, the presenter gets the slide now and
/// next, the notes and the time on the screen the editor is on.
///
/// The show itself — where it is, what has been built, the media — is the
/// shared `PresentationSession`; this puts it on screen.
@MainActor
final class SlideshowController: NSObject, NSWindowDelegate {
    static let shared = SlideshowController()

    private let session = PresentationSession.shared
    private var clockTimer: Timer?
    private var audienceWindow: NSWindow?
    private var presenterWindow: NSWindow?
    private weak var editorWindow: NSWindow?
    private weak var deck: Deck?
    private var observing: Observing?
    private var macroAlert: NSAlert?
    private var previousOptions: NSApplication.PresentationOptions = []

    var isPresenting: Bool { session.isPresenting }
    var ownerID: UUID? { session.ownerID }

    func start(deck: Deck, title: String, from index: Int, customShow: CustomShow.ID? = nil, editorWindow: NSWindow?, rehearse: Bool = false) {
        guard !session.isPresenting else { return }
        session.start(deck.presentation, title: title, fromSlide: index, customShow: customShow, owner: deck.id, rehearse: rehearse)
        guard session.isPresenting else { return }
        self.deck = deck
        self.editorWindow = editorWindow

        let editorScreen = editorWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let audienceScreen = NSScreen.screens.first { $0 != editorScreen } ?? editorScreen
        guard let audienceScreen else { return }

        let audience = SlideshowWindow(screen: audienceScreen)
        audience.contentView = SlideshowView(session: session, role: .audience)
        audienceWindow = audience

        if audienceScreen != editorScreen, let editorScreen {
            let presenter = PresenterWindowController.makeWindow(session: session, screen: editorScreen)
            presenter.delegate = self
            presenterWindow = presenter
            presenter.makeKeyAndOrderFront(nil)
            audience.orderFront(nil)
        } else {
            audience.makeKeyAndOrderFront(nil)
            if rehearse, let start = session.startedAt, let view = audience.contentView {
                let clock = NSTextField(labelWithString: "0:00")
                clock.font = .monospacedDigitSystemFont(ofSize: 20, weight: .medium)
                clock.textColor = .white
                clock.backgroundColor = .black
                clock.drawsBackground = true
                clock.frame = CGRect(x: 16, y: 16, width: 100, height: 28)
                view.addSubview(clock)
                clockTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak clock] _ in
                    MainActor.assumeIsolated {
                        let seconds = Int(-start.timeIntervalSinceNow)
                        clock?.stringValue = String(format: "%d:%02d", seconds / 60, seconds % 60)
                    }
                }
            }
        }
        // The screen with the menu bar shows nothing but the slides.
        if audienceScreen == NSScreen.screens.first || presenterWindow != nil {
            previousOptions = NSApp.presentationOptions
            NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableAppleMenu]
        }
        NSCursor.setHiddenUntilMouseMoves(true)
        observing = Observing { [weak self] in
            guard let self else { return }
            let (prompt, failure) = (self.session.macroPrompt, self.session.macroFailure)
            if !self.session.isPresenting {
                self.tearDown()
            } else if let prompt {
                self.ask(prompt)
            } else if let failure {
                self.report(failure)
            }
        }
    }

    private func ask(_ prompt: MacroPrompt) {
        guard macroAlert == nil, let window = presenterWindow ?? audienceWindow else { return }
        let alert = NSAlert()
        alert.messageText = prompt.title.isEmpty ? prompt.text : prompt.title
        alert.informativeText = prompt.title.isEmpty ? "" : prompt.text
        for button in prompt.buttons {
            let added = alert.addButton(withTitle: button.title)
            if button == .cancel { added.keyEquivalent = "\u{1b}" }
        }
        var field: NSTextField?
        if let text = prompt.defaultText {
            let input = NSTextField(string: text)
            input.frame = CGRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = input
            alert.window.initialFirstResponder = input
            field = input
        }
        show(alert, on: window) { [weak self] index in
            guard let self, prompt.buttons.indices.contains(index) else { return }
            let button = prompt.buttons[index]
            if button == .ok, let link = prompt.link { NSWorkspace.shared.open(link) }
            session.answerMacro(button: button.rawValue, text: button == .ok ? field?.stringValue : nil)
        }
    }

    private func report(_ failure: String) {
        guard macroAlert == nil, let window = presenterWindow ?? audienceWindow else { return }
        let alert = NSAlert()
        alert.messageText = MacroExecutionResult.failureTitle
        alert.informativeText = failure
        show(alert, on: window) { [weak self] _ in self?.session.dismissMacroFailure() }
    }

    private func show(_ alert: NSAlert, on window: NSWindow, then finish: @escaping (Int) -> Void) {
        macroAlert = alert
        NSCursor.setHiddenUntilMouseMoves(false)
        alert.beginSheetModal(for: window) { [weak self] response in
            self?.macroAlert = nil
            finish(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === presenterWindow { end() }
    }

    func end() {
        session.end()
    }

    private func tearDown() {
        clockTimer?.invalidate()
        clockTimer = nil
        observing?.cancel()
        observing = nil
        if let sheet = macroAlert?.window { sheet.sheetParent?.endSheet(sheet) }
        macroAlert = nil
        audienceWindow?.orderOut(nil)
        presenterWindow?.orderOut(nil)
        audienceWindow = nil
        presenterWindow = nil
        NSApp.presentationOptions = previousOptions
        previousOptions = []
        // The editor picks up where the presenter left off.
        if let deck, let id = session.lastShownSlideID, deck.presentation.index(of: id) != nil {
            deck.state.selectSlide(id)
        }
        editorWindow?.makeKeyAndOrderFront(nil)
        let timings = session.timings
        if !timings.isEmpty, let deck, let editorWindow {
            let alert = NSAlert()
            alert.messageText = String(localized: "Play.KeepTimings")
            alert.addButton(withTitle: String(localized: "Play.Keep"))
            alert.addButton(withTitle: String(localized: "Common.Cancel"))
            alert.beginSheetModal(for: editorWindow) { response in
                if response == .alertFirstButtonReturn { deck.edit { deck.state.applyTimings(timings, in: &$0) } }
            }
        }
    }
}

/// A borderless window covering a screen.
final class SlideshowWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        setFrame(screen.frame, display: true)
        backgroundColor = .black
        isReleasedWhenClosed = false
        collectionBehavior = [.fullScreenAuxiliary, .canJoinAllSpaces]
        level = .mainMenu + 1
        acceptsMouseMovedEvents = true
        setAccessibilityIdentifier("slideshow")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

/// What a key does in a slideshow: arrows, space and return step through,
/// as presentation clickers send; B and . black the screen; Escape ends.
@MainActor
enum SlideshowKeys {
    static func handle(_ event: NSEvent, in session: PresentationSession) -> Bool {
        switch event.specialKey {
        case .rightArrow?, .downArrow?, .carriageReturn?, .enter?, .pageDown?:
            session.next()
        case .leftArrow?, .upArrow?, .pageUp?, .delete?:
            session.previous()
        case .home?:
            session.go(toPosition: 0)
        case .end?:
            session.go(toPosition: session.slideCount - 1)
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case " ", "n": session.next()
            case "l": session.tool = session.tool == .laser ? .off : .laser
            case "d": session.tool = session.tool == .pen ? .off : .pen
            case "e": session.clearMarks()
            case "c": session.showsCamera.toggle()
            case "p": session.previous()
            case "b", ".", "w": session.toggleBlank()
            case "\u{1b}", "q": session.end()
            default: return false
            }
        }
        NSCursor.setHiddenUntilMouseMoves(true)
        return true
    }
}
