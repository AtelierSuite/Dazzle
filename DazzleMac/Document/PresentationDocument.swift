import AppKit
import DazzleEngine
import PDFKit
import UniformTypeIdentifiers

/// The app's document: one presentation, opened from PowerPoint or Keynote
/// and saved back as what it was.
final class PresentationDocument: NSDocument {
    /// Filled in once the file is read, or with the built-in template for a
    /// new document.
    var needsDesign = true
    private var opened: Presentation?
    private var _deck: Deck?
    /// What gave access to the file, when it was opened for an agent. Released on closing.
    private var accessed: URL?

    /// Whether AppKit has yet to mark the document as edited for its latest change, as it does once the event is over.
    var isChangeUnmarked = false

    func hold(_ url: URL) {
        accessed?.stopAccessingSecurityScopedResource()
        accessed = url
    }

    override func close() {
        super.close()
        accessed?.stopAccessingSecurityScopedResource()
        accessed = nil
        OpenFiles.set([], for: self)
    }

    deinit { OpenFiles.set([], for: self) }

    override var fileURL: URL? {
        didSet { OpenFiles.set([fileURL].compactMap(\.self), for: self) }
    }

    override class var autosavesInPlace: Bool { true }

    /// The presentation and its editing session.
    @MainActor
    var deck: Deck {
        if let _deck { return _deck }
        let deck = Deck(presentation: opened ?? .blank)
        opened = nil
        deck.attachHistory(to: undoManager)
        deck.onEdit = { [unowned self] in isChangeUnmarked = true }
        _deck = deck
        return deck
    }

    /// The file's name, without its extension, which exports are named after.
    @MainActor
    var name: String {
        (displayName as NSString).deletingPathExtension
    }

    override func makeWindowControllers() {
        MainActor.assumeIsolated {
            addWindowController(DocumentWindowController(document: self))
        }
    }

    // MARK: - Reading

    override func read(from url: URL, ofType typeName: String) throws {
        // Known as open before it's read, so an agent can't change it in between.
        OpenFiles.set([url, fileURL].compactMap(\.self), for: self)
        do {
            try super.read(from: url, ofType: typeName)
        } catch {
            let isOpen = MainActor.assumeIsolated { _deck != nil || opened != nil }
            OpenFiles.set(isOpen ? [fileURL].compactMap(\.self) : [], for: self)
            throw error
        }
    }

    override func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        MainActor.assumeIsolated { needsDesign = false }
        let type = UTType(typeName) ?? .openXMLPresentation
        let presentation: Presentation
        if Self.isKeynote(type) {
            presentation = try KeynoteImporter.presentation(from: fileWrapper)
        } else {
            guard let data = fileWrapper.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            if ProtectedPresentation.requiresPassword(data) {
                try MainActor.assumeIsolated {
                    let alert = NSAlert()
                    alert.messageText = String(localized: "Open.PasswordCopy")
                    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
                    field.placeholderString = String(localized: "Open.PasswordField")
                    alert.accessoryView = field
                    alert.window.initialFirstResponder = field
                    alert.addButton(withTitle: String(localized: "Common.OK"))
                    alert.addButton(withTitle: String(localized: "Common.Cancel"))
                    if alert.runModal() == .alertFirstButtonReturn {
                        let bytes = try ProtectedPresentation.open(data, password: field.stringValue)
                        let copy = PresentationDocument()
                        copy.needsDesign = false
                        copy.opened = try PPTXReader.presentation(from: bytes)
                        NSDocumentController.shared.addDocument(copy)
                        copy.makeWindowControllers()
                        copy.showWindows()
                        copy.updateChangeCount(.changeDone)
                    }
                }
                throw CocoaError(.userCancelled)
            }
            presentation = try PPTXReader.presentation(from: data)
        }
        MainActor.assumeIsolated {
            if let _deck {
                // Reverting: the window stays, showing the file as saved.
                _deck.presentation = presentation
                _deck.state.reconcile(with: presentation)
                undoManager?.removeAllActions()
            } else {
                opened = presentation
            }
        }
    }

    // MARK: - Writing

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        let (presentation, author) = MainActor.assumeIsolated { (deck.presentation, InspectorViewController.authorName) }
        // A Keynote file is written back as Keynote, never as PowerPoint.
        if Self.isKeynote(UTType(typeName) ?? .data) {
            return try KeynoteWriter.fileWrapper(for: presentation)
        }
        return FileWrapper(regularFileWithContents: try PPTXWriter.data(from: presentation.stampedForSaving(by: author)))
    }

    /// Keynote is only offered for a presentation that came from Keynote,
    /// as Dazzle writes Keynote by changing the document it read.
    override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] {
        let types = super.writableTypes(for: saveOperation)
        let fromKeynote = MainActor.assumeIsolated { (_deck?.presentation ?? opened)?.keynoteSource != nil }
        guard !fromKeynote else { return types }
        return types.filter { !Self.isKeynote(UTType($0) ?? .data) }
    }

    nonisolated static func isKeynote(_ type: UTType) -> Bool {
        type.conforms(to: .keynote) || type.conforms(to: .keynotePackage)
    }

    // MARK: - Printing

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        try MainActor.assumeIsolated {
            let presentation = deck.presentation
            let slides = presentation.visibleSlideIndices.map { presentation.slides[$0] }
            let data = SlideExporter.pdf(of: slides, in: presentation, title: name, layout: .slides)
            guard let pdf = PDFDocument(data: data) else { throw CocoaError(.fileWriteUnknown) }
            let info = printInfo.copy() as? NSPrintInfo ?? printInfo
            info.dictionary().addEntries(from: printSettings)
            info.orientation = presentation.slideSize.aspectRatio >= 1 ? .landscape : .portrait
            guard let operation = pdf.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: true) else {
                throw CocoaError(.fileWriteUnknown)
            }
            operation.jobTitle = name
            return operation
        }
    }
}
