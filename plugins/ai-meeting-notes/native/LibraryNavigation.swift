import AppKit

// Keep the library's window delegate in place so closing it still pauses playback.
@MainActor
final class LibraryNavigation: NSObject, NSToolbarDelegate {
    private static let backID = NSToolbarItem.Identifier("meetings.backToRecorder")
    private weak var window: NSWindow?
    private let onReturn: () -> Void

    init(window: NSWindow, onReturn: @escaping () -> Void) {
        self.window = window
        self.onReturn = onReturn
        super.init()
        let toolbar = NSToolbar(identifier: "meetings.navigation")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbarStyle = .unifiedCompact
        window.toolbar = toolbar
        NotificationCenter.default.addObserver(self, selector: #selector(didClose),
                                               name: NSWindow.willCloseNotification, object: window)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.backID, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard id == Self.backID else { return nil }
        let back = NSButton(title: "Back to Recorder", target: self, action: #selector(goBack))
        back.image = NSImage(systemSymbolName: "chevron.backward", accessibilityDescription: nil)
        back.imagePosition = .imageLeading
        back.bezelStyle = .texturedRounded
        back.toolTip = "Back to Recorder (⌘[)"
        back.setAccessibilityLabel(back.title)
        back.sizeToFit()
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = back.title
        item.isNavigational = true
        item.view = back
        return item
    }

    @objc func goBack() {
        guard let window, window.isVisible || window.isMiniaturized else { return }
        window.performClose(nil)
    }

    @objc private func didClose() { onReturn() }
}
