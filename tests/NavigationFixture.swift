import AppKit

// Run via script/build_launcher.sh --test-navigation with a temporary library.
@MainActor
enum NavigationFixture {
    static func run(setup: NSWindow, title: NSTextField, mode: NSPopUpButton, back: NSMenuItem) {
        let open = setup.contentView!.subviews.compactMap { $0 as? NSButton }.first { $0.title == "Meetings…" }!
        title.stringValue = "Navigation fixture"
        mode.selectItem(at: 1)
        var originalLibrary: NSWindow?
        for route in ["button", "shortcut", "close", "button"] {
            open.performClick(nil)
            guard let library = NSApp.windows.first(where: { $0.title == "Meetings" && $0.isVisible }) else {
                fatalError("Meetings did not open")
            }
            if let originalLibrary { precondition(originalLibrary === library) }
            originalLibrary = library
            precondition(!setup.isVisible)
            let button = library.toolbar!.items.compactMap { $0.view as? NSButton }.first!
            precondition(button.title == "Back to Recorder" && button.isEnabled)
            precondition(library.toolbar!.isVisible && button.window === library && !button.isHiddenOrHasHiddenAncestor)
            precondition(button.frame.width > 80 && button.frame.height > 10)
            switch route {
            case "button": button.performClick(nil)
            case "shortcut":
                precondition(back.keyEquivalent == "[" && back.keyEquivalentModifierMask == .command)
                precondition(NSApp.sendAction(back.action!, to: back.target, from: back))
            default: library.performClose(nil)
            }
            precondition(!library.isVisible && setup.isVisible && back.target == nil)
            precondition(title.stringValue == "Navigation fixture" && mode.indexOfSelectedItem == 1)
            print("Passed navigation via \(route)")
        }
    }
}
