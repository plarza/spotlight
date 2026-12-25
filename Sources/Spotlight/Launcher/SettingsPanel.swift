import AppKit
import AzaSystem
import SwiftUI
import UniformTypeIdentifiers

/// The settings page in a window of its own: AzaUI's, with Spotlight's groups.
enum SettingsPanel {
    private static var window: NSWindow?
    static let place = Place()

    /// Where the page is to open.
    @Observable final class Place { var path: [String] = [] }

    static func show(_ section: SettingsSection? = nil) {
        let window = window ?? make()
        self.window = window
        place.path = section.map { [$0.rawValue] } ?? []
        LoginItem.shared.refresh()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    static func make() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 896, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Spotlight Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 480, height: 384)
        window.contentView = NSHostingView(rootView: SettingsRoot(place: place).azaSystem(accent: accent))
        window.center()
        window.setFrameAutosaveName("Settings")
        if NSApp.mainMenu == nil { NSApp.mainMenu = menu() }
        return window
    }

    /// Spotlight's own accent, until another is picked.
    static let accent = "0A84FF"

    /// A menu nobody sees, for the keys a window is expected to have.
    private static func menu() -> NSMenu {
        func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem { NSMenuItem(title: title, action: action, keyEquivalent: key) }
        let main = NSMenu()
        for (title, items) in [("Spotlight", [item("Quit Spotlight", #selector(NSApplication.terminate), "q")]),
                               ("Edit", [item("Undo", Selector(("undo:")), "z"), item("Redo", Selector(("redo:")), "Z"), item("Cut", #selector(NSText.cut), "x"),
                                         item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste), "v"), item("Select All", #selector(NSText.selectAll), "a")]),
                               ("Window", [item("Close", #selector(NSWindow.performClose), "w"), item("Minimise", #selector(NSWindow.performMiniaturize), "m")])] {
            let holder = NSMenuItem(), menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        return main
    }

    /// Files or folders picked in macOS's own panel; none if it was closed.
    static func pick(folders: Bool = false, types: [UTType] = [], in folder: String? = nil) async -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folders
        panel.canChooseFiles = !folders
        panel.allowsMultipleSelection = true
        if !types.isEmpty { panel.allowedContentTypes = types }
        if let folder { panel.directoryURL = URL(fileURLWithPath: folder) }
        guard let window else { return [] }
        return await panel.beginSheetModal(for: window) == .OK ? panel.urls : []
    }
}

struct SettingsRoot: View {
    @Bindable var place: SettingsPanel.Place

    var body: some View {
        SettingsPage { Settings.groups }
            .storage { Settings.rows(Settings.bySection[.storage] ?? []) }
            .about { Settings.rows(Settings.bySection[.about] ?? []) }
            .opens($place.path)
    }
}
