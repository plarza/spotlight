import AppKit
import AzaSystem
import SwiftUI
import UniformTypeIdentifiers

/// The settings page in a window of its own: AzaUI's, with Spotlight's groups.
enum SettingsPanel {
    private static var window: NSWindow?
    static let place = Place()

    /// Where the page is to open.
    @Observable final class Place {
        var path: [String] = []
        /// How often it was opened: a row that shows what no setting tells, a permission given meanwhile, reads this and is drawn again.
        var openings = 0
    }

    /// The launcher's own size at its largest: one takes the place of the other.
    static let size = NSSize(width: LauncherView.width, height: LauncherModel.windowHeight - 2 * LauncherModel.margin)

    static func show(_ section: SettingsSection? = nil) {
        let window = ready()
        place.path = section.map { [$0.rawValue] } ?? []
        place.openings += 1
        LoginItem.shared.refresh()
        if !window.isVisible, !window.isMiniaturized {
            window.setContentSize(size)
            let frame = (NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]).visibleFrame
            window.setFrameTopLeftPoint(NSPoint(x: frame.midX - size.width / 2, y: frame.maxY - frame.height * 0.2))
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// The window, made and laid out if it wasn't: done after launch, so the first opening waits for nothing.
    @discardableResult static func ready() -> NSWindow {
        if let window { return window }
        let new = make()
        window = new
        new.contentView?.layoutSubtreeIfNeeded()
        return new
    }

    static func make() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Spotlight Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 480, height: 384)
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
        window.contentView = NSHostingView(rootView: SettingsRoot(place: place).azaSystem(accent: accent))
        if NSApp.mainMenu == nil { NSApp.mainMenu = menu() }
        return window
    }

    static func close() { window?.performClose(nil) }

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
    let place: SettingsPanel.Place

    var body: some View {
        SettingsPage { Settings.groups }
            .storage { Settings.rows(Settings.bySection[.storage] ?? []) }
            .about { Settings.rows(Settings.bySection[.about] ?? []) }
            .opens(Binding { place.path } set: { place.path = $0 })
            .escapes { SettingsPanel.close() }
    }
}
