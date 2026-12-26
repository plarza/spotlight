import AppKit
import Carbon.HIToolbox
import SwiftUI

/// The launcher: one search for everything Spotlight knows. Opens over
/// whatever you are doing without taking it out of the front, so pasting
/// and window commands act on the app you were in.
final class Launcher: Feature {
    static let shared = Launcher()
    let setting = Pref.launcher
    let needsAccessibility = false

    let model = LauncherModel()
    private lazy var panel = LauncherPanel(model: model)
    private var monitor: Any?
    private lazy var drag = DragOut(panel: panel, model: model)
    private var resignObserver: NSObjectProtocol?

    static let commands: [Command] = [
        Command(id: "launcher.open", title: "Open launcher", group: "Launcher", symbol: "magnifyingglass",
                keywords: ["search", "spotlight"], defaultShortcut: Shortcut(key: UInt16(kVK_Space), [.command]),
                setting: Pref.launcher, needsAccessibility: false, run: { shared.toggle() }),
        Command(id: "launcher.clipboard", title: "Clipboard history", group: "Launcher", symbol: "doc.on.clipboard",
                keywords: ["paste", "copied", "pasteboard", "history"], defaultShortcut: Shortcut(key: UInt16(kVK_ANSI_V), [.command, .control]),
                setting: Pref.clipboard, needsAccessibility: false, run: { shared.open(ClipboardScreen()) }),
        Command(id: "launcher.emoji", title: "Emoji and symbols", group: "Launcher", symbol: "face.smiling",
                keywords: ["emoji", "emoticon", "smiley", "symbols", "character"],
                defaultShortcut: Shortcut(key: UInt16(kVK_Space), [.command, .control]),
                setting: Pref.emoji, needsAccessibility: false, run: { shared.open(EmojiScreen()) }),
        Command(id: "launcher.files", title: "Search files", group: "Launcher", symbol: "doc.text.magnifyingglass",
                keywords: ["find", "file", "folder", "documents"], setting: Pref.files, needsAccessibility: false,
                run: { shared.open(FilesScreen()) }),
        Command(id: "launcher.selection", title: "Look up selection", group: "Launcher", symbol: "text.cursor",
                keywords: ["selected text", "translate", "convert", "look up"], defaultShortcut: Shortcut(key: UInt16(kVK_Space), [.command, .shift]),
                setting: Pref.selection, run: { SelectionScreen.open() }),
        Command(id: "launcher.menus", title: "Search app menus", group: "Launcher", symbol: "filemenu.and.selection",
                keywords: ["menu bar", "commands", "menu items"], setting: Pref.menus, run: { shared.open(MenuScreen()) }),
        Command(id: "launcher.apps", title: "All applications", group: "Launcher", symbol: "square.grid.3x3",
                keywords: ["launchpad", "apps", "grid"], needsAccessibility: false, run: { shared.open(AppsScreen()) }),
        Command(id: "launcher.actions", title: "All actions", group: "Launcher", symbol: "square.stack.3d.up",
                keywords: ["commands", "shortcuts"], needsAccessibility: false, run: { shared.open(ActionsScreen()) }),
        Command(id: "launcher.define", title: "Define word", group: "Launcher", symbol: "character.book.closed",
                keywords: ["dictionary", "meaning", "definition", "thesaurus"], setting: Pref.dictionary, needsAccessibility: false,
                run: { shared.open(query: "define ") }),
        Command(id: "launcher.translate", title: "Translate", group: "Launcher", symbol: "character.bubble",
                keywords: ["translation", "language"], setting: Pref.translate, needsAccessibility: false, run: { shared.open(query: "translate ") }),
        Command(id: "everything.open", title: "Search everything", group: "Launcher", symbol: "sparkle.magnifyingglass", keywords: ["find", "recall", "meaning", "memory", "remember"], needsAccessibility: false, run: { shared.open(EverythingScreen()) }),
        Command(id: "agenda.open", title: "Upcoming", group: "Launcher", symbol: "calendar", keywords: ["calendar", "agenda", "events", "reminders", "schedule", "today"], setting: Pref.agenda, needsAccessibility: false, run: { shared.open(AgendaScreen()) }),
        Command(id: "agenda.undo", title: "Undo last event or reminder", group: "System", symbol: "arrow.uturn.backward", keywords: ["remove", "take back"], setting: Pref.agenda, needsAccessibility: false, run: { Added.shared.undo() }),
        Command(id: "launcher.uninstall", title: "Uninstall app", group: "Launcher", symbol: "trash",
                keywords: ["remove", "delete app", "cleaner", "appcleaner"], setting: Pref.uninstaller, needsAccessibility: false,
                run: { shared.open(query: "uninstall ") }),
    ]

    var isVisible: Bool { panel.isVisible }

    func start() { setUp() }

    /// Ready to show, whether or not the launcher is switched on: settings
    /// live in it too.
    private func setUp() {
        guard !isSetUp else { return }
        isSetUp = true
        AppCatalog.shared.start()
        LoginItem.shared.refresh()
        // The first opening finds everything read.
        Task { await SettingsPanes.warm(); RootScreen.shared.prepare() }
        // macOS opens its dictionaries at the first word looked up: that is this one.
        if Pref.dictionary.value { Task(priority: .utility) { await Definitions.look(up: ["word"], suggesting: nil) } }
        // Light and dark have icons of their own: drawn as it changes, not as the launcher next opens.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main) { _ in Icons.refresh() }
        if Pref.translate.value { Task(priority: .utility) { await Translator.learn() } }
        EmojiCatalog.warm()
        Memory.giveBack(after: 16)
        Rates.shared.refreshIfNeeded()
        _ = panel  // Built now: the first render of a SwiftUI panel is slow.
        model.onClose = { [weak self] in self?.close() }
        model.onResize = { [weak self] in self?.fit() }
        model.onShowActions = { [weak self] in self?.showActionsMenu() }
    }
    private var isSetUp = false

    /// Spotlight's settings: all of them, or one section's.
    func openSettings(_ section: SettingsSection? = nil) {
        setUp()
        let screen = SettingsScreen(section)
        if panel.isVisible { return model.push(screen) }
        // Esc goes back to the search.
        model.reset(to: [RootScreen.shared, screen])
        show()
    }

    func stop() { close() }

    // MARK: Showing

    func toggle() {
        setUp()
        if !panel.isVisible { return open(RootScreen.shared) }
        // Showing but without the keyboard (another panel took it): take it back.
        if panel.isKeyWindow { close() } else { panel.makeKeyAndOrderFront(nil); panel.focusField() }
    }

    /// Opens on a screen. Already open: the screen opens on top.
    func open(_ screen: Screen) {
        if panel.isVisible {
            if model.stack.last === screen { return close() }
            model.push(screen)
        } else {
            model.reset(to: [screen])
            show()
        }
    }

    /// Opens the root search with text typed in.
    func open(query: String) {
        if !panel.isVisible {
            model.reset(to: [RootScreen.shared])
            show()
        } else if model.stack.count > 1 {
            model.reset(to: [RootScreen.shared])
        }
        model.setQuery(query)
    }

    private func show() {
        RootScreen.shared.prepare()
        Menus.shared.opening()
        FileIndex.shared.opening()
        RecallFeature.shared.opening()
        LoginItem.shared.refresh()
        if Pref.translate.value { Translator.wake() }
        Upcoming.shared.look()
        Icons.refresh()
        Rates.shared.refreshIfNeeded()
        model.search(select: .first)
        let screen = NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]
        panel.place(on: screen)
        panel.makeKeyAndOrderFront(nil)
        panel.focusField()
        model.opened()
        Overlay.isPresenting = true
        installMonitor()
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        Overlay.isPresenting = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        model.closed()
        Memory.giveBack()
    }

    private func fit() {
        guard panel.isVisible else { return }
        // If a change of layout took the keyboard from the field, give it back.
        Task { [weak self] in
            guard let self, self.panel.isVisible, !self.model.isRecordingShortcut else { return }
            if !(self.panel.firstResponder is NSText) { self.panel.focusField() }
        }
    }

    /// ⌘A, ⌘C, ⌘V, ⌘X, ⌘Z and ⇧⌘Z in the search field. A menu-bar app has
    /// no Edit menu, which is how these reach a text field in other apps.
    private func editKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(Shortcut.modifierMask)
        guard flags == .command || flags == [.command, .shift],
              let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let actions: [String: Selector] = [
            "a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)), "v": #selector(NSText.paste(_:)),
            "x": #selector(NSText.cut(_:)), "z": flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:")),
        ]
        guard let action = actions[key], flags == .command || key == "z" else { return false }
        return NSApp.sendAction(action, to: nil, from: panel)
    }

    // MARK: Actions menu

    /// The selection's actions as a real menu, under the ⋯ button: native
    /// keyboard navigation, and each action's shortcut shown the macOS way.
    private func showActionsMenu() {
        guard let item = model.selected, let view = panel.contentView else { return }
        let menu = Self.menu(for: item) { [weak self] action in self?.model.run(action, on: item) }
        // Under the ⋯ button, at the panel's top right.
        let glassRight = LauncherModel.margin + LauncherView.width
        let below = LauncherModel.windowHeight - LauncherModel.margin - LauncherModel.fieldHeight + 4
        menu.popUp(positioning: nil, at: view.convert(NSPoint(x: glassRight - 40, y: below), from: nil), in: view)
    }

    /// The same for what is under the pointer. False where there is nothing, so a text field keeps its own menu.
    private func showMenu(at event: NSEvent) -> Bool {
        guard let view = panel.contentView, let item = model.pressed(), !item.actions.isEmpty else { return false }
        Self.menu(for: item) { [weak self] action in self?.model.run(action, on: item) }.popUp(positioning: nil, at: view.convert(event.locationInWindow, from: nil), in: view)
        return true
    }

    static func menu(for item: Item, run: @escaping @MainActor (LauncherAction) -> Void) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, action) in item.actions.enumerated() {
            let entry = ClosureMenuItem(title: action.title) { run(action) }
            entry.image = NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil)
            if let inside = action.inside?() {
                guard !inside.isEmpty else { continue }
                entry.submenu = NSMenu()
                entry.submenu?.autoenablesItems = false
                for one in inside {
                    let choice = ClosureMenuItem(title: one.title) { run(one) }
                    choice.image = one.picture ?? NSImage(systemSymbolName: one.symbol, accessibilityDescription: nil)
                    entry.submenu?.addItem(choice)
                }
            }
            if action.isDestructive {
                entry.attributedTitle = NSAttributedString(string: action.title, attributes: [.foregroundColor: NSColor.systemRed])
            }
            if index == 0 {
                entry.keyEquivalent = "\r"
                entry.keyEquivalentModifierMask = []
            } else if let key = action.key, let equivalent = Self.menuKey(key.keyCode) {
                entry.keyEquivalent = equivalent
                entry.keyEquivalentModifierMask = key.modifiers
            }
            menu.addItem(entry)
            // The everyday actions, then the rest.
            if index == 1, item.actions.count > 3 { menu.addItem(.separator()) }
        }
        return menu
    }

    /// The character a menu shows for a key.
    private static func menuKey(_ code: UInt16) -> String? {
        let special: [Int: Int] = [
            kVK_Return: 0x0D, kVK_Delete: 0x08, kVK_ForwardDelete: 0x7F, kVK_Tab: 0x09, kVK_Escape: 0x1B,
            kVK_UpArrow: NSUpArrowFunctionKey, kVK_DownArrow: NSDownArrowFunctionKey,
            kVK_LeftArrow: NSLeftArrowFunctionKey, kVK_RightArrow: NSRightArrowFunctionKey,
        ]
        if let scalar = special[Int(code)].flatMap(UnicodeScalar.init) { return String(Character(scalar)) }
        let name = Shortcut.keyName(code)
        return name.count == 1 ? name.lowercased() : nil
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .rightMouseDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            if event.type == .scrollWheel { self.model.wheeled = true; return event }
            if event.type == .rightMouseDown || event.type == .leftMouseDown && event.modifierFlags.contains(.control) { return self.showMenu(at: event) ? nil : event }
            if event.type != .keyDown { return self.drag.heard(event) ? nil : event }
            // A form's own fields have their own keys: only the way out is the launcher's.
            if self.model.layout == .editor, !self.panel.isInField { return event.keyCode == UInt16(kVK_Escape) ? { self.model.pop(); return nil }() : event }
            if self.editKey(event) { return nil }
            return self.model.handle(event) ? nil : event
        }
        // A click anywhere else closes it, as macOS's Spotlight does.
        resignObserver = NotificationCenter.default.observe(NSWindow.didResignKeyNotification, object: panel) { [weak self] _ in
            guard let self, !self.model.isRecordingShortcut, !self.drag.isDragging, NSApp.modalWindow == nil else { return }
            self.close()
        }
    }
}

/// The launcher's window: floats over everything, takes the keyboard, and
/// leaves the app you were in at the front.
final class LauncherPanel: NSPanel {
    /// The glass and the clear room around it for its shadow. The window
    /// never changes size: the glass grows inside it, and the clear part
    /// lets clicks through to what is behind.
    static let width: CGFloat = LauncherView.width + 2 * LauncherModel.margin
    private let field: SearchFieldController

    init(model: LauncherModel) {
        field = SearchFieldController(model: model)
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: LauncherModel.windowHeight),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        level = .modalPanel
        isOpaque = false
        backgroundColor = .clear
        // The glass draws its own shadow.
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let host = NSHostingView(rootView: LauncherView(model: model, field: field))
        host.sizingOptions = []
        contentView = host
    }

    /// Off while a test presses its buttons: a click would hand it the Mac's keyboard.
    var takesKeys = true
    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }

    /// Where macOS's Spotlight sits: a little under a quarter of the way down the
    /// screen, growing downwards from there.
    func place(on screen: NSScreen) {
        let frame = screen.visibleFrame
        let height = LauncherModel.windowHeight
        let top = frame.maxY - frame.height * 0.2 + LauncherModel.margin
        setFrame(NSRect(x: frame.midX - Self.width / 2, y: top - height, width: Self.width, height: height), display: true)
    }

    func focusField() { field.focus(in: self) }
    /// Whether the search field has the keyboard, not a field of the screen's own.
    var isInField: Bool { (firstResponder as? NSText).map { $0 === field.field.currentEditor() } ?? true }
}

/// Anything of Spotlight's that is up and in use: the launcher, the switcher,
/// a capture. Focus follows mouse leaves the keyboard alone meanwhile.
enum Overlay {
    static var isPresenting = false
}

/// Memory made ready and used once stays with the app until macOS is short of it. This hands it back while nothing happens.
enum Memory {
    private static var task: Task<Void, Never>?
    static func giveBack(after seconds: Double = 2) {
        task?.cancel()
        task = Task {
            guard (try? await Task.sleep(for: .seconds(seconds), tolerance: .seconds(1))) != nil, !Overlay.isPresenting else { return }
            await free()
        }
    }
    @concurrent private static func free() async { malloc_zone_pressure_relief(nil, 0) }
}
