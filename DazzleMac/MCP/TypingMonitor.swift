import AppKit

/// Knows where the person has started typing, as opposed to only having put the insertion point there.
@MainActor
final class TypingMonitor {
    private let editors = NSHashTable<NSText>.weakObjects()
    private var observers: [NSObjectProtocol] = []

    init() {
        for (name, isTyping) in [(NSText.didBeginEditingNotification, true), (NSText.didEndEditingNotification, false)] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] notification in
                let editor = notification.object as? NSText
                MainActor.assumeIsolated {
                    guard let editor else { return }
                    if isTyping { self?.editors.add(editor) } else { self?.editors.remove(editor) }
                }
            })
        }
    }

    /// Whether text is being typed in one of `windows`, or in a popover of theirs, and hasn't been left yet.
    func isTyping(in windows: [NSWindow]) -> Bool {
        editors.allObjects.contains { editor in
            guard editor.window?.firstResponder === editor else { return false }
            return sequence(first: editor.window) { $0?.parent }.contains { window in windows.contains { $0 === window } }
        }
    }
}
