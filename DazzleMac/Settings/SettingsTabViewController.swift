import AppKit
import SwiftUI

/// The settings' tabs, with the window sized to the one showing.
final class SettingsTabViewController: NSTabViewController {
    func addPane(_ title: String, symbol: String, _ content: some View) {
        let index = tabViewItems.count
        // The preferred content size only shrinks at the app's next event.
        let host = NSHostingController(rootView: content.onGeometryChange(for: CGSize.self, of: \.size) { [weak self] size in
            // Resizing during layout would move the window's top edge.
            DispatchQueue.main.async {
                guard let self, let window = self.view.window, self.selectedTabViewItemIndex == index else { return }
                self.resize(window, to: size, animated: window.isVisible)
            }
        })
        host.sizingOptions = [.intrinsicContentSize, .preferredContentSize]
        host.title = title
        let item = NSTabViewItem(viewController: host)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        addTabViewItem(item)
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        guard let window = view.window, let pane = tabViewItem?.viewController else { return }
        resize(window, toFit: pane, animated: window.isVisible)
    }

    func resize(_ window: NSWindow, toFit pane: NSViewController, animated: Bool) {
        // The view's own fitting size doesn't shrink with its content.
        let size = pane.preferredContentSize == .zero ? pane.view.fittingSize : pane.preferredContentSize
        resize(window, to: size, animated: animated)
    }

    private func resize(_ window: NSWindow, to size: CGSize, animated: Bool) {
        guard size.width > 0, size.height > 0 else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        let target = NSRect(x: content.minX, y: content.maxY - size.height, width: size.width, height: size.height)
        window.setFrame(window.frameRect(forContentRect: target), display: true, animate: animated)
    }
}
