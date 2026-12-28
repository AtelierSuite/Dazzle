import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let sourceCode = URL(string: "https://github.com/AtelierSuite/Dazzle")!

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG && ATELIER_SCREENSHOTS && os(macOS)
        ScreenshotWindow.listen()
        #endif
        NSApp.mainMenu = MainMenu.make()
    }

    #if DEBUG && ATELIER_SCREENSHOTS
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool { false }
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if !(DEBUG && ATELIER_SCREENSHOTS)
        MCPServerManager.shared.startIfEnabled()
        #endif
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.showWindow(sender)
    }

    @objc func showSourceCode(_ sender: Any?) {
        NSWorkspace.shared.open(Self.sourceCode)
    }
}
