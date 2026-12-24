import AppKit

final class Application: NSApplication {
    private(set) var isTerminating = false

    override func terminate(_ sender: Any?) {
        isTerminating = true
        defer { isTerminating = false }
        super.terminate(sender)
    }
}

/// The app's document controller, made first so it is the shared one.
final class DocumentController: NSDocumentController {
    /// The Dock, scripts and logging out quit with an Apple event, which AppKit handles before `terminate(_:)`.
    private var isQuitting: Bool {
        (NSApp as? Application)?.isTerminating == true
            || NSAppleEventManager.shared().currentAppleEvent?.eventID == AEEventID(kAEQuitApplication)
    }

    /// AppKit asks this as the app quits, before it saves the documents marked as edited. One changed a moment ago isn't
    /// marked yet, and saving one AppKit is still checking would hang.
    override var hasEditedDocuments: Bool {
        guard isQuitting else { return super.hasEditedDocuments }
        let documents = documents.compactMap { $0 as? PresentationDocument }
        repeat {
            documents.forEach { $0.markLastChange() }
            documents.forEach { $0.waitUntilIdle() }
        } while documents.contains { $0.isChangeUnmarked }
        return super.hasEditedDocuments
    }
}
