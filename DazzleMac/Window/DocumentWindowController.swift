import AppIntents
import AppKit
import DazzleEngine

/// A presentation's window: the navigator, the slide and its notes, the
/// inspector, and the toolbar. The editor's commands end here, from the
/// menu bar, the toolbar and the context menus.
@MainActor
final class DocumentWindowController: NSWindowController, NSWindowDelegate {
    let deck: Deck
    let split: EditorSplitViewController
    private var observing: [Observing] = []
    private var resignObserver: NSObjectProtocol?
    /// The alert on screen for the editor's error message, if any.
    private var isShowingError = false
    lazy var finder = FindController(deck: deck)
    /// The Header & Footer sheet, while it is open.
    var headerFooter: HeaderFooterSheet?
    /// The Custom Shows sheet, while it is open.
    var customShows: CustomShowsSheet?
    var propertiesSheet: PropertiesSheet?
    /// The Theme Colours & Fonts sheet, while it is open.
    var themeSheet: ThemeSheet?

    var canvas: CanvasViewController { split.editor.canvas }
    var presentationDocument: PresentationDocument? { document as? PresentationDocument }

    /// What exports and the slideshow are named after.
    var name: String { presentationDocument?.name ?? String(localized: "Document.DefaultName") }

    init(document: PresentationDocument) {
        deck = document.deck
        #if DEBUG && ATELIER_SCREENSHOTS
        ScreenshotSlide.stage(deck)
        #endif
        split = EditorSplitViewController(deck: deck)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: true
        )
        window.contentViewController = split
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.minSize = NSSize(width: 720, height: 480)
        window.toolbarStyle = .unified
        window.tabbingMode = .preferred
        super.init(window: window)
        window.delegate = self
        shouldCascadeWindows = true
        window.setFrameAutosaveName("PresentationWindow")
        let toolbar = NSToolbar(identifier: "PresentationToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar
        #if DEBUG && ATELIER_SCREENSHOTS
        Task { @MainActor [weak self] in
            if let self { ScreenshotSlide.arrange(self) }
        }
        #endif
        observing.append(Observing { [weak self] in self?.showErrorIfAny() })
        observing.append(Observing { [weak self] in self?.updateToolbar() })
        observing.append(Observing { [weak self] in self?.showSlide() })
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rememberPresentation(isCurrent: nil) }
        }
    }

    override var document: AnyObject? {
        didSet { if document != nil { rememberPresentation(isCurrent: nil) } }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not built from a nib") }

    // MARK: - NSWindowDelegate

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        document?.undoManager
    }

    func windowDidBecomeKey(_ notification: Notification) {
        #if !(DEBUG && ATELIER_SCREENSHOTS)
        if let document = presentationDocument, document.needsDesign, let window {
            document.needsDesign = false
            let alert = NSAlert()
            alert.messageText = String(localized: "Panel.Theme.Title")
            let design = NSPopUpButton()
            design.addItems(withTitles: PresentationTemplate.Design.allCases.map(\.rawValue))
            let size = NSPopUpButton()
            size.addItems(withTitles: [String(localized: "SlideSize.Widescreen"), String(localized: "SlideSize.Standard")])
            let controls = NSStackView(views: [design, size])
            controls.orientation = .vertical
            controls.frame.size = controls.fittingSize
            alert.accessoryView = controls
            alert.addButton(withTitle: String(localized: "Common.Done"))
            alert.beginSheetModal(for: window) { [weak self] _ in
                guard let self, let choice = design.titleOfSelectedItem.flatMap(PresentationTemplate.Design.init(rawValue:)) else { return }
                do {
                    let presentation = try choice.make(standard: size.indexOfSelectedItem == 1)
                    deck.edit { $0 = presentation }
                } catch { deck.state.errorMessage = error.localizedDescription }
            }
        }
        guard let url = presentationDocument?.fileURL else { return }
        identify(url)
        PresentationLibrary.makeCurrent(url, showing: currentSlide)
        #endif
    }

    func windowDidMiniaturize(_ notification: Notification) {
        #if !(DEBUG && ATELIER_SCREENSHOTS)
        if let url = presentationDocument?.fileURL { PresentationLibrary.resignCurrent(url) }
        #endif
    }

    func windowWillClose(_ notification: Notification) {
        rememberPresentation(isCurrent: false)
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        observing.forEach { $0.cancel() }
        finder.close()
        if SlideshowController.shared.ownerID == deck.id { SlideshowController.shared.end() }
    }

    // MARK: - Siri

    private var currentSlide: Int { deck.state.selectedIndex(in: deck.presentation) + 1 }

    private func rememberPresentation(isCurrent: Bool?) {
        #if !(DEBUG && ATELIER_SCREENSHOTS)
        guard let url = presentationDocument?.fileURL else { return }
        identify(url)
        PresentationLibrary.remember(deck.presentation, at: url, isCurrent: isCurrent, showing: currentSlide)
        #endif
    }

    private func identify(_ url: URL) {
        guard #available(macOS 27.3, *) else { return }
        window?.contentView?.appEntityIdentifier = PresentationEntity.entityIdentifier(for: url)
    }

    private func showSlide() {
        #if !(DEBUG && ATELIER_SCREENSHOTS)
        let number = currentSlide
        guard window?.isKeyWindow == true, let url = presentationDocument?.fileURL else { return }
        PresentationLibrary.show(slide: number, in: url)
        #endif
    }

    // MARK: - Errors

    private func showErrorIfAny() {
        guard let message = deck.state.errorMessage, !isShowingError, let window else { return }
        isShowingError = true
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "Alert.Error.Title")
        alert.informativeText = message
        let copy = deck.conversion
        if copy != nil {
            alert.addButton(withTitle: String(localized: "Keynote.Copy"))
            alert.addButton(withTitle: String(localized: "Common.Cancel"))
        } else {
            alert.addButton(withTitle: String(localized: "Common.OK"))
        }
        alert.beginSheetModal(for: window) { [weak self] result in
            self?.deck.conversion = nil
            if let copy, result == .alertFirstButtonReturn {
                let document = PresentationDocument()
                document.needsDesign = false
                document.deck.presentation = copy
                document.deck.state.reconcile(with: copy)
                NSDocumentController.shared.addDocument(document)
                document.makeWindowControllers()
                document.showWindows()
                document.updateChangeCount(.changeDone)
            }
            self?.isShowingError = false
            self?.deck.state.errorMessage = nil
        }
    }

    // MARK: - Toolbar

    private var unsupportedItem: NSToolbarItem?

    private func updateToolbar() {
        fontSubstitutions = deck.presentation.fontSubstitutions
        unsupportedItem?.isHidden = deck.presentation.unsupportedFeatures.isEmpty && fontSubstitutions.isEmpty
        // Says the masters and layouts are what is being edited, and which.
        if deck.presentation.isInMasterView {
            let name = deck.selectedSlide.flatMap { $0.role == .master ? nil : $0.layoutName }
            window?.subtitle = [String(localized: "MasterView.Title"), name].compactMap(\.self).joined(separator: " — ")
        } else {
            window?.subtitle = ""
        }
    }

    /// The deck's fonts this Mac draws in others, as of the last change.
    private var fontSubstitutions: [FontSubstitution] = []

    @objc func showUnsupportedFeatures(_ sender: Any?) {
        let report = deck.presentation.unsupportedFeatures
        var lines: [String] = []
        if !report.omissions.isEmpty { lines += [String(localized: "Notice.Omitted.Intro"), report.omissionMessage] }
        if !report.features.isEmpty { lines += [String(localized: "Notice.UnsupportedFeatures.Intro"), report.noticeMessage] }
        if !fontSubstitutions.isEmpty { lines += [String(localized: "Notice.Fonts.Intro"), fontSubstitutions.noticeMessage] }
        let label = NSTextField(wrappingLabelWithString: lines.joined(separator: "\n\n"))
        label.textColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: report.isEmpty
            ? String(localized: "Notice.Fonts.Title") : String(localized: "Notice.UnsupportedFeatures.Title"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let stack = NSStackView(views: [title, label])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        label.preferredMaxLayoutWidth = 320
        let controller = NSViewController()
        controller.view = stack
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        if let view = (sender as? NSToolbarItem)?.view ?? window?.contentView {
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        }
    }
}

// MARK: - NSToolbarDelegate

extension NSToolbarItem.Identifier {
    static let newSlide = Self("newSlide")
    static let play = Self("play")
    static let insertTextBox = Self("insertTextBox")
    static let sharePresentation = Self("sharePresentation")
    static let insertShape = Self("insertShape")
    static let insertTable = Self("insertTable")
    static let insertChart = Self("insertChart")
    static let insertMedia = Self("insertMedia")
    static let unsupportedFeatures = Self("unsupportedFeatures")
    static let notes = Self("notes")
    static let zoom = Self("zoom")
}

extension DocumentWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            .toggleSidebar, .sidebarTrackingSeparator, .newSlide, .play, .flexibleSpace,
            .insertTextBox, .insertShape, .insertTable, .insertChart, .insertMedia, .flexibleSpace,
            .sharePresentation, .unsupportedFeatures, .notes, .inspectorTrackingSeparator, .toggleInspector,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.zoom, .space]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case .newSlide:
            let item = menuItem(identifier, "Slide.New", "plus.rectangle.on.rectangle", #selector(newSlide(_:)))
            item.menu.delegate = LayoutMenuFiller.shared
            return item
        case .play:
            let item = menuItem(identifier, "Toolbar.Play", "play.fill", #selector(playSlideshow(_:)))
            item.menu.addItem(NSMenuItem(title: String(localized: "Toolbar.PlayFromCurrent"), action: #selector(playSlideshow(_:)),
                                         keyEquivalent: ""))
            item.menu.addItem(NSMenuItem(title: String(localized: "Toolbar.PlayFromStart"), action: #selector(playFromBeginning(_:)),
                                         keyEquivalent: ""))
            item.menu.addItem(CustomShowMenuFiller.item())
            return item
        case .sharePresentation:
            return button(identifier, "Toolbar.Share", "square.and.arrow.up", #selector(sharePresentation(_:)))
        case .insertTextBox:
            return button(identifier, "Menu.Insert.TextBox", "character.textbox", #selector(insertTextBox(_:)))
        case .insertShape:
            let item = menuItem(identifier, "Menu.Insert.Shape", "square.on.circle", nil)
            for choice in ShapeChoice.all {
                let entry = NSMenuItem(title: choice.label, action: #selector(insertShape(_:)), keyEquivalent: "")
                entry.representedObject = choice.preset
                entry.image = NSImage(systemSymbolName: choice.symbol, accessibilityDescription: nil)
                item.menu.addItem(entry)
            }
            return item
        case .insertTable:
            return button(identifier, "Menu.Insert.Table", "tablecells", #selector(chooseTableSize(_:)))
        case .insertChart:
            let item = menuItem(identifier, "Menu.Insert.Chart", "chart.bar", nil)
            for kind in Chart.Kind.insertable {
                let entry = NSMenuItem(title: kind.label, action: #selector(insertChart(_:)), keyEquivalent: "")
                entry.representedObject = kind.rawValue
                entry.image = NSImage(systemSymbolName: kind.symbol, accessibilityDescription: nil)
                item.menu.addItem(entry)
            }
            return item
        case .insertMedia:
            return button(identifier, "Mac.Toolbar.Media", "photo", #selector(insertMedia(_:)))
        case .unsupportedFeatures:
            let item = button(identifier, "Toolbar.UnsupportedFeatures", "exclamationmark.triangle", #selector(showUnsupportedFeatures(_:)))
            fontSubstitutions = deck.presentation.fontSubstitutions
            item.isHidden = deck.presentation.unsupportedFeatures.isEmpty && fontSubstitutions.isEmpty
            unsupportedItem = item
            return item
        case .notes:
            return button(identifier, "ActionBar.Notes", "note.text", #selector(toggleNotes(_:)))
        case .zoom:
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier,
                images: ["minus.magnifyingglass", "plus.magnifyingglass"].compactMap {
                    NSImage(systemSymbolName: $0, accessibilityDescription: nil)
                },
                selectionMode: .momentary,
                labels: [String(localized: "Menu.View.ZoomOut"), String(localized: "Menu.View.ZoomIn")],
                target: self, action: #selector(zoomGroup(_:))
            )
            group.label = String(localized: "Mac.Toolbar.Zoom")
            return group
        default:
            return nil
        }
    }

    private func button(_ identifier: NSToolbarItem.Identifier, _ label: String.LocalizationValue, _ symbol: String,
                        _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = String(localized: label)
        item.toolTip = item.label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.label)
        item.action = action
        item.isBordered = true
        return item
    }

    private func menuItem(_ identifier: NSToolbarItem.Identifier, _ label: String.LocalizationValue, _ symbol: String,
                          _ action: Selector?) -> NSMenuToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: identifier)
        item.label = String(localized: label)
        item.toolTip = item.label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.label)
        item.menu = NSMenu()
        if let action {
            item.action = action
        } else {
            item.showsIndicator = true
        }
        return item
    }

    @objc private func zoomGroup(_ sender: NSToolbarItemGroup) {
        if sender.selectedIndex == 0 { canvas.zoomOut() } else { canvas.zoomIn() }
    }
}
