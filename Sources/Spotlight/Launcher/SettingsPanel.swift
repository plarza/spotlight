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

/// A global shortcut: click, then press the keys. Recorded where keys enter the system, so one in use can be recorded too.
struct ShortcutRow: View {
    let title: String, detail: String?, symbol: String
    @Binding var keys: KeyShortcut?
    let standard: Shortcut?
    let needsModifier: Bool
    @State private var recorder = ShortcutRecorder()
    @State private var listening = false

    var body: some View {
        Row(title, detail: detail, symbol: symbol, wide: true) {
            HStack(spacing: Space.x8) {
                if !listening, let standard, keys != standard.keys { small("arrow.uturn.backward", "Restore \(standard.description)") { save(standard) } }
                if !listening, keys != nil { small("xmark", "Remove the shortcut") { save(nil) } }
                Button { listening ? stop() : listen() } label: {
                    Token(on: listening) { Text(listening ? "Press the keys" : keys?.text ?? "None") }
                }
                .buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(keys?.text ?? "None")
            }
        }
        .motion(.quick, value: listening).motion(.quick, value: keys).onDisappear(perform: stop)
    }

    private func small(_ symbol: String, _ says: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Image(systemName: symbol).foregroundStyle(Color.quiet).frame(minWidth: 24, minHeight: 24).contentShape(.rect) }.buttonStyle(.plain).help(says).accessibilityLabel(says)
    }

    private func save(_ shortcut: Shortcut?) {
        keys = shortcut?.keys
        Commands.syncShortcuts()
    }

    private func listen() {
        listening = true
        recorder.onCancel = { listening = false }
        recorder.start(needsModifier: needsModifier) { save($0); listening = false }
    }

    private func stop() {
        recorder.stop()
        listening = false
    }
}
