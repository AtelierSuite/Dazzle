import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let sourceCode = URL(string: "https://github.com/AtelierSuite/Dazzle")!

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MCPServerManager.shared.startIfEnabled()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.showWindow(sender)
    }

    @objc func showSourceCode(_ sender: Any?) {
        NSWorkspace.shared.open(Self.sourceCode)
    }
}
