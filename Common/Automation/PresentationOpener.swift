import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

@MainActor
enum PresentationOpener {
    #if canImport(UIKit)
    private static func documentController(in controller: UIViewController?) -> UIDocumentViewController? {
        guard let controller else { return nil }
        if let found = controller as? UIDocumentViewController { return found }
        return controller.children.lazy.compactMap { documentController(in: $0) }.first
    }
    #endif

    static func open(_ url: URL) async throws {
        #if canImport(UIKit)
        // A document group opens whatever its browser reports picked.
        let documentController = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .compactMap { documentController(in: $0.rootViewController) }
            .first
        guard let browser = documentController?.launchOptions.browserViewController,
              let delegate = browser.delegate else { throw PresentationLibrary.Failure.cannotOpen }
        delegate.documentBrowser?(browser, didPickDocumentsAt: [url])
        #else
        _ = try await NSDocumentController.shared.openDocument(withContentsOf: url, display: true)
        #endif
    }
}
