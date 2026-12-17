import AppKit

// Run via script/build_launcher.sh --test-navigation with a temporary library.
@MainActor
enum NavigationFixture {
    static func settings(_ model: CompanionSettings, window: NSWindow, setup: NSWindow) {
        precondition(window.isVisible && setup.isVisible)
        let fixture = ProcessInfo.processInfo.environment["MEETING_FIXTURE_RENDER"]
        func check(_ window: NSWindow, name: String) {
            let view = window.contentView!
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            precondition(view.bounds.width >= 460 && view.bounds.height >= 450)
            if let folder = fixture, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let destination = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
                try! bitmap.representation(using: .png, properties: [:])!.write(to: destination)
            }
        }
        check(setup, name: "recorder")
        for panel in CompanionSettings.Panel.allCases {
            model.panel = panel
            RunLoop.current.run(until: Date().addingTimeInterval(0.28))
            check(window, name: panel.rawValue)
            print("Passed Settings panel \(panel.rawValue)")
        }
        precondition(model.service.cache.path == CommandLine.arguments[1])
        precondition(model.service.plugin.path == CommandLine.arguments[2])
        precondition(!FileManager.default.fileExists(atPath: model.service.cache.appendingPathComponent("recorder.json").path))
    }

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
