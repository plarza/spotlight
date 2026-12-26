import AppKit
import AzaSystem
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// One of Spotlight's settings: what AzaUI's page shows, and what the launcher adds to find and change it there too.
struct SettingEntry: Identifiable {
    let id: String
    let section: SettingsSection
    /// Its own picture in the launcher, if not its section's: a shortcut shows its command's.
    var icon: ItemIcon?
    /// Where a list is edited in the launcher.
    var screen: (() -> Screen)?
    /// The launcher, once an action has run: what it says, and whether it goes.
    var says: String?
    var after: Outcome = .refresh
    /// The key a shortcut had.
    var standard: Shortcut?
    /// The page to put it on inside its section: "Shortcuts", so thirty of them don't stand between two others.
    var page: String?
    /// As it is now.
    let make: () -> Setting
    /// AzaUI's page has it already: only for the launcher.
    var isOnPage = true
    /// Drawn by Spotlight on the page.
    var drawn: (() -> Setting)?

    var onPage: Setting { (drawn ?? make)() }
}

/// Tells views that a setting changed, wherever it was changed: only those that show that one.
final class PrefChanges {
    static let shared = PrefChanges()
    @Observable final class Watched {
        fileprivate(set) var count = 0
        @ObservationIgnored fileprivate var last: NSObject?
    }
    private var watched: [String: Watched] = [:]
    private var observer: NSObjectProtocol?

    private init() {
        observer = NotificationCenter.default.observe(UserDefaults.didChangeNotification) { [weak self] _ in self?.look() }
    }

    /// Called while a view reads `key`: it is drawn again when that changes.
    func read(_ key: String) {
        if let known = watched[key] { _ = known.count; return }
        let new = Watched()
        new.last = Pref.store.object(forKey: key) as? NSObject
        watched[key] = new
        _ = new.count
    }

    /// macOS says that something changed, not what.
    private func look() {
        for (key, one) in watched {
            let now = Pref.store.object(forKey: key) as? NSObject
            if now != one.last { one.last = now; one.count &+= 1 }
        }
    }
}

extension Pref.Key {
    /// For a control: what is shown follows the setting, also when the launcher or a backup changes it.
    @MainActor var binding: Binding<Value> {
        Binding { PrefChanges.shared.read(key); return value } set: { value = $0 }
    }
}

extension Shortcut {
    init(_ keys: KeyShortcut) { self.init(key: keys.key, NSEvent.ModifierFlags(rawValue: keys.modifiers)) }
    var keys: KeyShortcut { KeyShortcut(key: keyCode, modifiers: modifiers.rawValue, name: Self.keyName(keyCode)) }
}

/// Whether Spotlight opens at login. Asking macOS takes up to a tenth of a second, so it is asked as the launcher opens
/// and not for each row drawn.
@Observable final class LoginItem {
    static let shared = LoginItem()
    private var known = true

    var isOn: Bool {
        get { known }
        set {
            known = newValue
            Task { await Self.set(newValue); refresh() }
        }
    }

    func refresh() { Task { let on = await Self.ask(); if on != known { known = on } } }

    @concurrent private static func ask() async -> Bool { SMAppService.mainApp.status == .enabled }
    @concurrent private static func set(_ on: Bool) async {
        if on { try? SMAppService.mainApp.register() } else { try? await SMAppService.mainApp.unregister() }
    }
}

/// The groups of the settings page, in its order.
enum SettingsSection: String, CaseIterable {
    case launcher = "Launcher", clipboard = "Clipboard", files = "File search", tools = "Answers", emoji = "Emoji"
    case switcher = "Window switcher", windows = "Windows", layout = "Window layout", dock = "Dock", spaces = "Spaces"
    case mouse = "Mouse", capture = "Capture", awake = "Keep awake", shortcuts = "Shortcuts", permissions = "Permissions"
    case general = "General"
    /// AzaUI's own groups, which take a few of ours.
    case storage = "Storage", about = "About"

    /// Its symbol and colour, the way macOS colours settings.
    var look: (symbol: String, tint: NSColor) {
        switch self {
        case .launcher: ("magnifyingglass", .systemBlue)
        case .clipboard: ("doc.on.clipboard", .systemTeal)
        case .files: ("doc.text.magnifyingglass", .systemBlue)
        case .tools: ("function", .systemOrange)
        case .emoji: ("face.smiling", .systemYellow)
        case .switcher: ("square.on.square", .systemIndigo)
        case .windows: ("macwindow", .systemIndigo)
        case .layout: ("rectangle.split.2x1", .systemIndigo)
        case .dock: ("dock.rectangle", .systemPurple)
        case .spaces: ("rectangle.split.3x1", .systemPurple)
        case .mouse: ("computermouse", .systemGray)
        case .capture: ("camera.viewfinder", .systemPink)
        case .awake: ("cup.and.saucer", .systemBrown)
        case .shortcuts: ("command", .systemGray)
        case .permissions: ("lock.shield", .systemGreen)
        case .general: ("gearshape", .systemGray)
        case .storage: ("internaldrive", .systemGray)
        case .about: ("info.circle", .systemGray)
        }
    }

    var icon: ItemIcon { .tile(look.symbol, look.tint) }
}

enum Settings {
    /// Every setting, once: AzaUI's page and the launcher both read this.
    static let all = everything()

    private static func everything() -> [SettingEntry] {
        var list: [SettingEntry] = []
        func add(_ id: String, _ section: SettingsSection, icon: ItemIcon? = nil, screen: (() -> Screen)? = nil, says: String? = nil,
                 after: Outcome = .refresh, _ make: @escaping () -> Setting) {
            list.append(SettingEntry(id: id, section: section, icon: icon, screen: screen, says: says, after: after) { make().id(id) })
        }
        func flag(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ section: SettingsSection, _ key: Pref.Key<Bool>, _ words: String...) {
            add(id, section) { .toggle(title, symbol: symbol, key.binding).detail(detail).words(words) }
        }
        func keys(_ command: String, _ section: SettingsSection, page: String? = nil, title: String? = nil) {
            if let entry = shortcut(command, section, page: page, title: title) { list.append(entry) }
        }

        flag("launcher", "Launcher", "One search for apps, settings, commands and answers", "magnifyingglass", .launcher, Pref.launcher)
        keys("launcher.open", .launcher)
        flag("launcher.recent", "Suggest what you use most", "Under the bar when you press ↓", "clock.arrow.circlepath", .launcher, Pref.launcherShowRecent)
        add("launcher.engine", .launcher) {
            .choice("Search the web with", symbol: "globe", Pref.launcherSearchEngine.binding, SearchEngine.allCases.map(\.rawValue), style: .menu) { SearchEngine(rawValue: $0)?.site.name ?? $0 }
                .detail("Where “Search the web” goes").words("google", "duckduckgo", "kagi", "engine")
        }
        flag("launcher.uninstaller", "Uninstaller", "“uninstall zoom” removes an app with its leftovers", "trash", .launcher, Pref.uninstaller)
        add("launcher.aliases", .launcher, screen: { AliasesScreen() }) {
            let memory = LauncherMemory.shared, names = memory.state.aliases
            return .list("Aliases", Binding { memory.state.aliases.sorted { $0.value < $1.value }.map(\.key) } set: { kept in
                for id in memory.state.aliases.keys where !kept.contains(id) { memory.setAlias(nil, for: id) }
            }, about: { id in .init(name: names[id], detail: AliasesScreen.name(id)) })
                .symbol("character.cursor.ibeam").detail("Short names that find an entry first. Add one in the launcher with ⇧⌘A")
        }
        add("launcher.hidden", .launcher, screen: { HiddenScreen() }) {
            let memory = LauncherMemory.shared
            return .list("Hidden from search", Binding { memory.state.hidden } set: { kept in
                for id in memory.state.hidden where !kept.contains(id) { memory.setHidden(false, id) }
                RootScreen.shared.prepare()
            }, about: { id in .init(name: AliasesScreen.name(id)) }, removes: "Show again").symbol("eye.slash").detail("Entries you hid with ⇧⌘H")
        }
        add("launcher.reset", .launcher, says: "The launcher starts afresh") {
            .action("Forget what the launcher learned", symbol: "arrow.counterclockwise",
                    asks: .init("Forget what the launcher learned?", "What you pick for what you type no longer comes first, until it learns again.", yes: "Forget")) {
                LauncherMemory.shared.forgetAll()
            }.detail("It ranks what you pick for what you type higher").words("ranking", "reset", "history")
        }

        flag("clipboard", "Clipboard history", "Keeps what you copy; never passwords", "doc.on.clipboard", .clipboard, Pref.clipboard)
        keys("launcher.clipboard", .clipboard)
        add("clipboard.limit", .clipboard) {
            .choice("Keep up to", symbol: "number", Pref.clipboardLimit.binding, [100, 250, 500, 1000, 2500, 5000], style: .menu) { "\($0.formatted()) items" }
                .detail("Pinned items are always kept")
        }
        add("clipboard.days", .clipboard) {
            .choice("Keep for", symbol: "calendar", Pref.clipboardDays.binding,
                    [.init(1, "1 day"), .init(7, "1 week"), .init(30, "1 month"), .init(90, "3 months"), .init(365, "1 year"), .init(0, "Forever")], style: .menu)
                .detail("Older items go")
        }
        flag("clipboard.ocr", "Find pictures by their text", "Read on this Mac in the background", "text.viewfinder", .clipboard, Pref.clipboardRecognizeText, "ocr")
        add("clipboard.ignored", .clipboard, screen: { AppListScreen(Pref.clipboardIgnoredApps, title: "Never keep from") }) {
            apps("Never keep from", "Apps whose copies are not kept", "nosign", Pref.clipboardIgnoredApps)
        }
        add("clipboard.clear", .clipboard, says: "Clipboard history cleared") {
            .action("Clear clipboard history", symbol: "trash", red: true,
                    asks: .init("Clear clipboard history?", "Pinned items stay. The rest can’t be brought back.", yes: "Clear")) { ClipboardHistory.shared.clear() }
                .detail("Pinned items stay")
        }

        flag("files", "File search", "A private index of your files", "doc.text.magnifyingglass", .files, Pref.files)
        keys("launcher.files", .files)
        flag("files.launcher", "Show files in the launcher", "From three letters typed", "list.bullet.rectangle", .files, Pref.filesInLauncher)
        add("files.scopes", .files, screen: { FolderListScreen(Pref.filesScopes, title: "Search in") }) {
            .list("Search in", Pref.filesScopes.binding, prompt: "Add a folder", about: { path in
                .init(name: path, picture: Image(nsImage: Icons.ready(path.expandingTilde) ?? NSWorkspace.shared.icon(for: .folder)))
            }, pick: { await SettingsPanel.pick(folders: true).map(\.path.abbreviatingTilde) }).symbol("folder").detail("Folders the index covers")
        }
        add("files.ignored", .files, screen: { StringListScreen(Pref.filesIgnored, title: "Skip", placeholder: "A folder name or ~/path") }) {
            .list("Skip", Pref.filesIgnored.binding, prompt: "A folder’s name or ~/path", clean: { $0.trimmed.nonEmpty })
                .symbol("folder.badge.minus").detail("Folder names or paths left out")
        }
        add("files.rebuild", .files) {
            .action("Rebuild the index", symbol: "arrow.clockwise", value: indexStatus) { FileIndex.shared.rebuild() }
                .detail("It keeps itself up to date; this reads every file again")
        }

        flag("calculator", "Calculator", "Maths, units, money, dates and time zones as you type", "function", .tools, Pref.calculator, "math")
        flag("calculator.rates", "Live exchange rates", "Fetched as Spotlight opens, every six hours at most", "dollarsign.arrow.circlepath", .tools, Pref.calculatorRates, "currency", "crypto")
        flag("dictionary", "Dictionary", "“define serendipity” goes straight to the definition", "character.book.closed", .tools, Pref.dictionary)
        keys("launcher.define", .tools)

        flag("emoji", "Emoji and symbols", "Search emoji by name or feeling", "face.smiling", .emoji, Pref.emoji)
        keys("launcher.emoji", .emoji)
        add("emoji.tone", .emoji) {
            .choice("Skin tone", symbol: "hand.raised", Pref.emojiSkinTone.binding, Array(0..<6), style: .menu) { ["✋", "✋🏻", "✋🏼", "✋🏽", "✋🏾", "✋🏿"][$0] }
                .detail("For emoji that take one")
        }

        flag("switcher", "Window switcher", "Every window on every Space, most recent first", "square.on.square", .switcher, Pref.switcher, "alt tab", "cmd tab", "app switcher")
        list.append(shortcut(key: Pref.shortcutKey(AppSwitcher.commandID), id: "switcher.keys", title: "Window switcher shortcut", detail: "Hold the modifier, press the key to move",
                             symbol: "command", standard: AppSwitcher.defaultShortcut, .switcher))

        flag("quitOnClose", "Quit on close", "Closing an app’s last window quits it", "xmark.circle", .windows, Pref.quitOnClose)
        add("quitOnClose.exceptions", .windows, screen: { AppListScreen(Pref.quitOnCloseExceptions, title: "Keep running") }) {
            apps("Keep running", "Apps that do not quit on close", "infinity", Pref.quitOnCloseExceptions)
        }
        flag("greenButton", "Green button fills the screen", "Instead of going full screen", "arrow.up.left.and.arrow.down.right", .windows, Pref.greenButton, "maximize", "maximise")
        flag("focus", "Focus follows mouse", "The window under the pointer gets the keyboard", "cursorarrow.motionlines", .windows, Pref.focusFollowsMouse)
        add("focus.delay", .windows) { delay("Focus after", "How long the pointer rests first", Pref.focusFollowsMouseDelay, [0.05, 0.1, 0.15, 0.25, 0.4, 0.6]) }
        flag("focus.raise", "Bring focused windows forward", "Raise the window as well", "square.2.layers.3d.top.filled", .windows, Pref.focusFollowsMouseRaise)

        flag("layout", "Window layout", "Halves, thirds, quarters, maximise, displays", "rectangle.split.2x1", .layout, Pref.windowManagement)
        add("layout.gap", .layout) {
            .choice("Gap between windows", symbol: "arrow.left.and.right", Pref.windowGap.binding, [0.0, 4, 8, 12, 16, 24], style: .menu) { "\(Int($0)) pt" }.detail("Room around placed windows")
        }
        for command in WindowManager.commands { keys(command.id, .layout, page: "Layout shortcuts") }

        flag("dockPreview", "Dock preview", "Hover an icon to see its windows", "dock.rectangle", .dock, Pref.dockPreview)
        add("dockPreview.delay", .dock) { delay("Show preview after", "How long you hover first", Pref.dockPreviewDelay, [0.1, 0.25, 0.4, 0.6, 1.0]) }
        flag("dockPreview.keep", "Keep the Dock out while previewing", "An auto-hiding Dock stays", "dock.arrow.up.rectangle", .dock, Pref.dockPreviewKeepDock)
        flag("dockClicks", "Click to hide", "Clicking the app in front hides it", "cursorarrow.click", .dock, Pref.dockClicks)

        flag("spaces", "Instant Space switching", "No slide animation", "rectangle.split.3x1", .spaces, Pref.spaces, "desktop")
        flag("spaces.swipe", "Instant trackpad swipes", "Three- and four-finger swipes too", "hand.draw", .spaces, Pref.spacesSwipe)
        for command in SpaceSwitcher.commands { keys(command.id, .spaces, page: "Space shortcuts") }

        flag("scroll", "Invert mouse scrolling", "The trackpad is left alone", "computermouse", .mouse, Pref.scroll, "natural", "wheel")
        flag("scroll.vertical", "Invert vertically", "Up and down", "arrow.up.and.down", .mouse, Pref.scrollVertical)
        flag("scroll.horizontal", "Invert horizontally", "Left and right", "arrow.left.and.right", .mouse, Pref.scrollHorizontal)
        flag("acceleration", "Turn off mouse acceleration", "Same distance at any speed, at your tracking speed; mice only", "speedometer", .mouse, Pref.mouseAcceleration, "disable")

        flag("screenshot", "Area screenshot", "Saved as WebP and copied", "camera.viewfinder", .capture, Pref.screenshot)
        keys("capture.screenshot", .capture)
        add("screenshot.quality", .capture) {
            .choice("Screenshot quality", symbol: "photo", Pref.screenshotQuality.binding, [101.0, 95, 90, 80, 70], style: .menu) { $0 > 100 ? "Lossless" : "\(Int($0))%" }.detail("WebP compression")
        }
        flag("captureText", "Capture text", "Copies the text in an area of the screen", "text.viewfinder", .capture, Pref.captureText, "ocr")
        keys("capture.text", .capture)
        flag("colorPicker", "Colour picker", "Copies any colour on screen", "eyedropper", .capture, Pref.colorPicker, "color")
        keys("capture.color", .capture)
        add("colorPicker.format", .capture) {
            .choice("Copy colours as", symbol: "number", Pref.colorFormat.binding, [.init("hex", "#FF5733"), .init("rgb", "rgb(255, 87, 51)"), .init("hsl", "hsl(11, 100%, 60%)")], style: .menu)
                .detail("The way picked colours are written").words("color")
        }

        keys("awake.toggle", .awake)
        flag("awake.display", "Keep the display on too", "Not just the Mac", "sun.max", .awake, Pref.keepAwakeDisplay)

        add("shortcuts", .shortcuts, screen: { ShortcutsScreen() }) {
            var groups: [String] = []
            for command in Commands.all where !groups.contains(command.group) { groups.append(command.group) }
            return .page("All shortcuts", symbol: "command", value: count(Commands.all.filter { $0.shortcut != nil }.count, "shortcut")) {
                groups.map { group in SettingGroup(group) { Commands.all.filter { $0.group == group }.compactMap { shortcut($0.id, .shortcuts)?.onPage.id("all." + $0.id) } } }
            }.detail("Every command and its key")
        }

        func standing(_ allowed: () -> Bool) -> String { _ = SettingsPanel.place.openings; return allowed() ? "Allowed" : "Not allowed" }
        func permission(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ allowed: @escaping () -> Bool, _ ask: @escaping () -> Void) {
            add(id, .permissions, after: .close) { .action(title, symbol: symbol, value: standing(allowed)) { ask() }.detail(detail) }
        }
        permission("permission.accessibility", "Accessibility", "Window features, pasting, replacing macOS shortcuts", "accessibility",
                   { Permissions.shared.accessibility }, { Permissions.shared.requestAccessibility() })
        permission("permission.screen", "Screen recording", "Window previews, screenshots, capture text", "rectangle.dashed.badge.record",
                   { Permissions.shared.screenRecording }, { if !Permissions.shared.screenRecording { Permissions.shared.requestScreenRecording() } })
        permission("permission.disk", "Full disk access", "File search", "externaldrive", { Permissions.hasFullDiskAccess }, { Permissions.shared.requestFullDiskAccess() })
        add("permission.relaunch", .permissions, after: .close) {
            .action("Relaunch Spotlight", symbol: "arrow.clockwise") { Permissions.relaunch() }.detail("Screen recording takes effect after a relaunch")
        }

        add("login", .general) {
            .toggle("Open when you sign in", symbol: "power", Binding { LoginItem.shared.isOn } set: { LoginItem.shared.isOn = $0 })
                .detail("Start Spotlight with your Mac").words("startup", "launch", "login")
        }
        flag("music", "Stop Music opening by itself", "Play/pause and headphones no longer open Apple Music", "music.note", .general, Pref.blockMusic,
             "apple music", "itunes", "play pause", "media keys", "airpods", "notunes")
        flag("menuBar", "Show in the menu bar", "Its icon opens the launcher", "menubar.rectangle", .general, Pref.showMenuBarIcon)

        add("clipboard.where", .storage, after: .close) {
            .action("Where the clipboard is kept", symbol: "folder", value: "Show") { NSWorkspace.shared.activateFileViewerSelecting([Store.folder("Clipboard")]) }
                .detail("In a folder on this Mac only you can read; encrypted only by FileVault").words("privacy", "storage", "folder")
        }
        add("backup.export", .storage, says: "Settings exported", after: .close) {
            .action("Export settings", symbol: "square.and.arrow.up") {
                guard let url = Backup.export() else { throw Problem("The file couldn’t be written to Downloads") }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }.detail("Every setting, shortcut and alias, to a file in Downloads").words("backup", "save")
        }
        add("backup.import", .storage, screen: { ImportScreen() }) {
            .action("Import settings", symbol: "square.and.arrow.down") {
                guard let url = await SettingsPanel.pick(types: [.json]).first else { return }
                if let wrong = Backup.importFile(url).problem { throw Problem(wrong) }
            }.detail("From an exported file").words("backup", "restore")
        }
        add("quit", .about, after: .close) { .action("Quit Spotlight", symbol: "power") { NSApp.terminate(nil) }.detail("Everything it holds is handed back") }
        add("version", .about) { .status("Version", symbol: "info.circle", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–").detail("Spotlight").words("about", "build", "update") }
        list[list.count - 1].isOnPage = false
        // A list has no name of its own among other rows: each stands behind one that says what it is.
        for n in list.indices where ["launcher.aliases", "launcher.hidden", "clipboard.ignored", "files.scopes", "files.ignored", "quitOnClose.exceptions"].contains(list[n].id) {
            let make = list[n].make
            list[n].drawn = {
                let setting = make()
                return .page(setting.name, symbol: setting.symbolName, value: setting.valueText == "0" ? "None" : setting.valueText) {
                    SettingGroup(note: setting.line) { setting; if setting.valueText == "0" { Setting.status("None yet") } }
                }.detail(setting.line)
            }
        }
        return list
    }

    static let bySection: [SettingsSection: [SettingEntry]] = Dictionary(grouping: all, by: \.section)

    /// What went wrong, in words for a row.
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    // MARK: Kinds

    static func shortcut(_ id: String, _ section: SettingsSection, page: String? = nil, title: String? = nil) -> SettingEntry? {
        guard let command = Commands.byID[id] else { return nil }
        var entry = shortcut(key: Pref.shortcutKey(id), id: "shortcut." + id, title: title ?? (page == nil && section != .shortcuts ? command.title + " shortcut" : command.title), detail: nil,
                             symbol: command.symbol, standard: command.defaultShortcut, section)
        entry.icon = Items.icon(command)
        entry.page = page
        return entry
    }

    private static func shortcut(key: String, id: String, title: String, detail: String?, symbol: String, standard: Shortcut?, _ section: SettingsSection) -> SettingEntry {
        let keys = Binding<KeyShortcut?> {
            PrefChanges.shared.read(key)
            return (Pref.store.string(forKey: key).map { Shortcut(rawValue: $0) } ?? standard)?.keys
        } set: {
            Pref.store.set($0.map { Shortcut($0).rawValue } ?? "", forKey: key)
            Commands.syncShortcuts()
        }
        return SettingEntry(id: id, section: section, standard: standard) {
            Setting.shortcut(title, symbol: symbol, keys, standard: standard?.keys, held: id == "switcher.keys").detail(detail).words("shortcut", "hotkey", "key").id(id)
        }
    }

    private static func delay(_ title: String, _ detail: String, _ key: Pref.Key<Double>, _ options: [Double]) -> Setting {
        .choice(title, symbol: "timer", key.binding, options, style: .menu) { "\(Int($0 * 1000)) ms" }.detail(detail)
    }

    /// Apps by bundle identifier, picked from Applications.
    private static func apps(_ title: String, _ detail: String, _ symbol: String, _ key: Pref.Key<[String]>) -> Setting {
        .list(title, key.binding, prompt: "Add an app", about: { id in
            let app = AppListScreen.app(id)
            return .init(name: app.name, detail: app.path == nil ? "Not on this Mac" : nil, picture: app.path.flatMap(Icons.ready).map(Image.init(nsImage:)))
        }, pick: { await SettingsPanel.pick(types: [.application], in: "/Applications").compactMap { Bundle(url: $0)?.bundleIdentifier } }).symbol(symbol).detail(detail)
    }

    private static func count(_ n: Int, _ noun: String) -> String { n == 0 ? "None" : "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private static var indexStatus: String {
        switch FileIndex.shared.state {
        case .off: "Off"
        case .needsAccess: "Needs full disk access"
        case .building(let n): n > 0 ? "\(n.formatted()) so far" : "Starting"
        case .ready(let n): "\(n.formatted()) files"
        }
    }

    // MARK: The page

    /// The groups AzaUI's page shows, as they are now.
    static var groups: [SettingGroup] {
        SettingsSection.allCases.filter { $0 != .storage && $0 != .about }.compactMap { section in
            guard let entries = bySection[section] else { return nil }
            return SettingGroup(section.rawValue, symbol: section.look.symbol, value: state(section)) { rows(entries) }
        }
    }

    /// The rows of a section; those of a page of their own behind one row, where the first of them stood.
    static func rows(_ entries: [SettingEntry]) -> [Setting] {
        var out: [Setting] = [], pages: Set<String> = []
        for entry in entries where entry.isOnPage {
            guard let page = entry.page else { out.append(entry.onPage); continue }
            guard pages.insert(page).inserted else { continue }
            let inside = entries.filter { $0.page == page }
            out.append(.page(page, symbol: "command", value: "\(inside.count)") { SettingGroup { inside.map(\.onPage) } })
        }
        return out
    }

    /// On or off, for a section that is a feature.
    static func state(_ section: SettingsSection) -> String? {
        guard let first = bySection[section]?.first, case .toggle(let on) = first.make().handle, section != .general else { return nil }
        return on.wrappedValue ? "On" : "Off"
    }

    // MARK: In the launcher

    /// A setting as a row. `inSearch` adds which section it is in.
    static func item(_ entry: SettingEntry, inSearch: Bool = false) -> Item {
        let setting = entry.make(), detail = setting.line ?? ""
        let subtitle = inSearch ? [entry.section.rawValue, detail].filter { !$0.isEmpty }.joined(separator: " · ") : detail
        var item = Item(id: "setting:" + entry.id, title: setting.name, subtitle: subtitle, icon: entry.icon ?? entry.section.icon,
                        accessory: setting.valueText ?? "", actions: [], learns: inSearch)
        if let screen = entry.screen {
            item.actions = [LauncherAction("Open", symbol: "chevron.right") { .push(screen()) }]
        } else {
            switch setting.handle {
            case .toggle(let on):
                let isOn = on.wrappedValue
                item.toggle = isOn
                item.accessory = ""
                item.actions = [LauncherAction(isOn ? "Turn off" : "Turn on", symbol: isOn ? "poweroff" : "power") { on.wrappedValue = !isOn; return .refresh }]
            case .choice:
                item.actions = [LauncherAction("Choose…", symbol: "list.bullet") { .push(ChoiceScreen(entry)) }]
            case .shortcut(let keys):
                item.actions = [LauncherAction("Record shortcut", symbol: "command") { .push(ShortcutScreen(target: .setting(keys, needsModifier: entry.id == "switcher.keys"), name: setting.name)) },
                                LauncherAction("Remove shortcut", symbol: "xmark", key: .command(kVK_Delete)) { keys.wrappedValue = nil; return .refresh }]
                if let standard = entry.standard, keys.wrappedValue.map(Shortcut.init) != standard {
                    item.actions.append(LauncherAction("Restore \(standard.description)", symbol: "arrow.uturn.backward") { keys.wrappedValue = standard.keys; return .refresh })
                }
            case .action(_, let run):
                item.actions = [LauncherAction(setting.name, symbol: setting.symbolName ?? "arrow.right") {
                    Task {
                        do { try await run(); if let says = entry.says { Toast.show(says, symbol: setting.symbolName) } } catch { Toast.show(error.localizedDescription, symbol: "exclamationmark.triangle") }
                        Launcher.shared.model.search()
                    }
                    return entry.after
                }]
            case .page:
                break
            }
        }
        // The page itself, where this setting stands.
        item.actions.append(LauncherAction("Show in Settings", symbol: "gearshape", key: .command(kVK_ANSI_Comma)) { SettingsPanel.show(entry.section); return .close })
        return item
    }

    /// The sections, each with what is on in it.
    static func sectionItem(_ section: SettingsSection) -> Item {
        let settings = bySection[section] ?? [], state = state(section)
        let summary = ([state] + settings.dropFirst(state == nil ? 0 : 1).prefix(state == nil ? 3 : 2).map { $0.make().name }).compactMap { $0 }
        return Item(id: "settings:" + section.rawValue, title: section.rawValue, subtitle: state == nil ? summary.joined(separator: ", ") : summary[0] + " · " + summary.dropFirst().joined(separator: ", "),
                    icon: section.icon, actions: [LauncherAction("Open", symbol: "chevron.right") { .push(SettingsSectionScreen(section: section)) }], learns: false)
    }
}

// MARK: Screens

/// The settings: their sections, or every setting matching what is typed.
final class SettingsScreen: Screen {
    let title = "Settings"
    let placeholder = "Search Settings"
    let symbol = "gearshape"

    func results(for query: String, filter: String?) -> [ResultSection] {
        let typed = Fuzzy.Query(query)
        guard !typed.isEmpty else { return [ResultSection(title: nil, items: SettingsSection.allCases.map(Settings.sectionItem))] }
        let found = Settings.all.map { entry -> (SettingEntry, Double) in
            let setting = entry.make()
            let names = [setting.name, entry.section.rawValue + " " + setting.name, setting.line ?? ""] + setting.searchWords
            return (entry, names.map { Fuzzy.score(typed, Fuzzy.Name($0)) }.max() ?? 0)
        }.filter { $0.1 > 0.3 }.sorted { $0.1 > $1.1 }
        return [ResultSection(title: nil, items: found.map { Settings.item($0.0, inSearch: true) })]
    }
}

final class SettingsSectionScreen: Screen {
    let section: SettingsSection
    var title: String { section.rawValue }
    var symbol: String { section.look.symbol }

    init(section: SettingsSection) { self.section = section }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let typed = Fuzzy.Query(query)
        let settings = (Settings.bySection[section] ?? [])
            .filter { entry in
                let setting = entry.make()
                return typed.isEmpty || Fuzzy.score(typed, Fuzzy.Name(([setting.name] + setting.searchWords).joined(separator: " "))) > 0
            }
        return [ResultSection(title: nil, items: settings.map { Settings.item($0) })]
    }
}

/// One value out of a few.
final class ChoiceScreen: Screen {
    let title: String
    let symbol = "list.bullet"
    private let entry: SettingEntry

    init(_ entry: SettingEntry) {
        self.entry = entry
        title = entry.make().name
    }

    private var now: (names: [String], chosen: Int?, choose: (Int) -> Void) {
        guard case .choice(let names, let chosen, let choose) = entry.make().handle else { return ([], nil, { _ in }) }
        return (names, chosen, choose)
    }

    /// The current choice, selected.
    var initialSelection: String? { let now = now; return now.chosen.map { "choice:" + now.names[$0] } }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let now = now
        return [ResultSection(title: nil, items: now.names.indices.filter { query.isEmpty || now.names[$0].localizedCaseInsensitiveContains(query) }.map { n in
            Item(id: "choice:" + now.names[n], title: now.names[n], icon: .none, accessory: n == now.chosen ? "✓" : "",
                 actions: [LauncherAction("Choose", symbol: "checkmark") {
                     now.choose(n)
                     Launcher.shared.model.pop()
                     return .stay
                 }], learns: false)
        })]
    }
}

/// Strings kept in a setting, edited where they are: what is typed offers
/// additions, ↩ on an entry removes it.
class ListScreen: Screen {
    let title: String
    let placeholder: String
    let symbol: String
    let list: Pref.Key<[String]>

    init(_ list: Pref.Key<[String]>, title: String, placeholder: String? = nil, symbol: String) {
        self.list = list
        self.title = title
        self.placeholder = placeholder ?? title
        self.symbol = symbol
    }

    /// Rows that add something, for what is typed.
    func adding(_ typed: String) -> [Item] { [] }

    /// An entry as a row; its action is added.
    func row(_ value: String) -> Item { Item(id: "list:" + value, title: value, icon: .symbol("folder.badge.minus"), actions: []) }

    /// Whether an entry is listed while `typed` is typed.
    func lists(_ value: String, _ typed: String) -> Bool { true }

    final func add(_ value: String) {
        if !list.value.contains(value) { list.value += [value] }
    }

    final func results(for query: String, filter: String?) -> [ResultSection] {
        let typed = query.trimmed
        let list = self.list
        let rows = list.value.filter { lists($0, typed) }.map { value in
            var item = row(value)
            item.learns = false
            item.actions = [LauncherAction("Remove", symbol: "minus.circle", destructive: true) {
                list.value.removeAll { $0 == value }
                return .refresh
            }]
            return item
        }
        return [ResultSection(title: nil, items: adding(typed)), ResultSection(title: rows.isEmpty ? nil : "↩ removes", items: rows)]
    }
}

/// Apps, by bundle identifier.
final class AppListScreen: ListScreen {
    init(_ list: Pref.Key<[String]>, title: String) { super.init(list, title: title, symbol: "app.badge") }

    override func adding(_ typed: String) -> [Item] {
        [Item(id: "applist:add", title: "Add an app…", icon: .symbol("plus"), actions: [LauncherAction("Add", symbol: "plus") { [weak self] in
            .push(AppPickerScreen { id in self?.add(id) })
        }], learns: false)]
    }

    override func row(_ id: String) -> Item {
        let app = Self.app(id)
        return Item(id: "applist:" + id, title: app.name, subtitle: id, icon: app.path.map { .file($0) } ?? .symbol("app"), actions: [])
    }

    static func app(_ id: String) -> (name: String, path: String?) {
        let path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path
        return (path.map { FileManager.default.displayName(atPath: $0).replacingOccurrences(of: ".app", with: "") } ?? id, path)
    }
}

/// Folders, stored with the home folder as ~.
final class FolderListScreen: ListScreen {
    init(_ list: Pref.Key<[String]>, title: String) {
        super.init(list, title: title, placeholder: "Type a folder to add, like ~/Projects", symbol: "folder")
    }

    /// Folders matching what is typed, as a path.
    override func adding(_ typed: String) -> [Item] {
        guard !typed.isEmpty else { return [] }
        let expanded = typed.hasPrefix("/") || typed.hasPrefix("~") ? typed.expandingTilde : ("~/" + typed).expandingTilde
        let folder = typed.hasSuffix("/") ? expanded : (expanded as NSString).deletingLastPathComponent
        let prefix = typed.hasSuffix("/") ? "" : (expanded as NSString).lastPathComponent.lowercased()
        var candidates: [String] = []
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue { candidates.append(expanded) }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where !name.hasPrefix(".")
            && (prefix.isEmpty || name.lowercased().hasPrefix(prefix)) {
            let path = (folder as NSString).appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue, path != expanded {
                candidates.append(path)
            }
        }
        return candidates.prefix(8).map { path in
            let short = path.abbreviatingTilde
            return Item(id: "folder:add:" + path, title: "Add \(short)", icon: .file(path), actions: [
                LauncherAction("Add", symbol: "plus") { [weak self] in
                    self?.add(short)
                    return .query("")
                },
                LauncherAction("Go into", symbol: "arrow.right", key: Shortcut(key: UInt16(kVK_Tab), [])) { .query(short + "/") },
            ], learns: false)
        }
    }

    override func row(_ folder: String) -> Item { Item(id: "folder:" + folder, title: folder, icon: .file(folder.expandingTilde), actions: []) }
}

/// Short strings: what is typed is added as it is.
final class StringListScreen: ListScreen {
    init(_ list: Pref.Key<[String]>, title: String, placeholder: String) {
        super.init(list, title: title, placeholder: placeholder, symbol: "list.bullet")
    }

    override func adding(_ typed: String) -> [Item] {
        guard !typed.isEmpty, !list.value.contains(typed) else { return [] }
        return [Item(id: "string:add", title: "Add “\(typed)”", icon: .symbol("plus"), actions: [LauncherAction("Add", symbol: "plus") {
            [weak self] in
            self?.add(typed)
            return .query("")
        }], learns: false)]
    }

    override func lists(_ value: String, _ typed: String) -> Bool { typed.isEmpty || value.localizedCaseInsensitiveContains(typed) }
}

/// Choose an app from those installed.
final class AppPickerScreen: Screen {
    let title = "Choose an app"
    let symbol = "app.badge"
    private let pick: (String) -> Void

    init(pick: @escaping (String) -> Void) { self.pick = pick }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let typed = Fuzzy.Query(query)
        func score(_ app: AppCatalog.App) -> Double {
            typed.isEmpty ? 1 : (app.names.map { Fuzzy.score(typed, $0) }.max() ?? 0)
        }
        var apps: [(AppCatalog.App, Double)] = AppCatalog.shared.apps.filter { $0.bundleID != nil }.map { ($0, score($0)) }
        apps = apps.filter { $0.1 > 0 }
        apps.sort { left, right in
            if left.1 != right.1 { return left.1 > right.1 }
            return left.0.name.localizedStandardCompare(right.0.name) == .orderedAscending
        }
        let pick = self.pick
        return [ResultSection(title: nil, items: apps.prefix(60).map { app, _ in
            Item(id: "pick:" + app.path, title: app.name, subtitle: app.bundleID ?? "", icon: .file(app.path),
                 actions: [LauncherAction("Choose", symbol: "checkmark") {
                     pick(app.bundleID!)
                     Launcher.shared.model.pop()
                     return .refresh
                 }], learns: false)
        })]
    }
}

final class AliasesScreen: Screen {
    let title = "Aliases"
    let symbol = "character.cursor.ibeam"

    func results(for query: String, filter: String?) -> [ResultSection] {
        let memory = LauncherMemory.shared
        let rows = memory.state.aliases.sorted { $0.value < $1.value }
            .filter { query.isEmpty || $0.value.localizedCaseInsensitiveContains(query) }
            .map { id, alias in
                Item(id: "alias:" + id, title: alias, subtitle: Self.name(id), icon: .symbol("character.cursor.ibeam"),
                     actions: [LauncherAction("Remove alias", symbol: "minus.circle", destructive: true) {
                         memory.setAlias(nil, for: id)
                         return .refresh
                     }], learns: false)
            }
        if rows.isEmpty { return [ResultSection(title: nil, items: [Items.note("Select anything in the launcher and press ⇧⌘A", symbol: "info.circle")])] }
        return [ResultSection(title: "↩ removes", items: rows)]
    }

    static func name(_ id: String) -> String {
        if id.hasPrefix("app:") { return FileManager.default.displayName(atPath: String(id.dropFirst(4))).replacingOccurrences(of: ".app", with: "") }
        if id.hasPrefix("command:") { return Commands.byID[String(id.dropFirst(8))]?.title ?? id }
        if id.hasPrefix("pane:") { return SettingsPanes.all.first { $0.item == id }?.name.text ?? id }
        if id.hasPrefix("file:") { return (id.dropFirst(5) as NSString).lastPathComponent }
        return id
    }
}

final class HiddenScreen: Screen {
    let title = "Hidden from search"
    let symbol = "eye.slash"

    func results(for query: String, filter: String?) -> [ResultSection] {
        let memory = LauncherMemory.shared
        let rows = memory.state.hidden.map { id in
            Item(id: "hidden:" + id, title: AliasesScreen.name(id), icon: id.hasPrefix("app:") ? .file(String(id.dropFirst(4))) : .symbol("eye.slash"),
                 actions: [LauncherAction("Show again", symbol: "eye") {
                     memory.setHidden(false, id)
                     RootScreen.shared.prepare()
                     return .refresh
                 }], learns: false)
        }
        if rows.isEmpty { return [ResultSection(title: nil, items: [Items.note("Select anything in the launcher and press ⇧⌘H", symbol: "info.circle")])] }
        return [ResultSection(title: "↩ shows it again", items: rows)]
    }
}

/// Every command and its shortcut; ↩ records a new one.
final class ShortcutsScreen: Screen {
    let title = "Shortcuts"
    let placeholder = "Search shortcuts"
    let symbol = "command"

    func results(for query: String, filter: String?) -> [ResultSection] {
        let typed = Fuzzy.Query(query)
        var groups: [String: [Item]] = [:]
        var order: [String] = []
        for command in Commands.all {
            guard typed.isEmpty || Fuzzy.score(typed, Fuzzy.Name(command.title + " " + command.group)) > 0,
                  let entry = Settings.shortcut(command.id, .shortcuts) else { continue }
            var item = Settings.item(entry)
            item.subtitle = command.group
            item.icon = Items.icon(command)
            if groups[command.group] == nil { order.append(command.group) }
            groups[command.group, default: []].append(item)
        }
        return order.map { ResultSection(title: $0, items: groups[$0] ?? []) }
    }
}

/// Settings files found in the usual places; ↩ imports one.
final class ImportScreen: Screen {
    let title = "Import Settings"
    let symbol = "square.and.arrow.down"

    func results(for query: String, filter: String?) -> [ResultSection] {
        let files = Backup.candidates()
        if files.isEmpty {
            return [ResultSection(title: nil, items: [Items.note("No exported settings in Downloads, Desktop or Documents", symbol: "info.circle")])]
        }
        return [ResultSection(title: nil, items: files.map { url in
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return Item(id: "import:" + url.path, title: url.lastPathComponent,
                        subtitle: [date?.formatted(date: .abbreviated, time: .shortened), url.deletingLastPathComponent().path.abbreviatingTilde]
                            .compactMap { $0 }.joined(separator: " · "),
                        icon: .file(url.path), actions: [LauncherAction("Import", symbol: "square.and.arrow.down") {
                            let done = Backup.importFile(url)
                            Toast.show(done.text, symbol: done.problem == nil ? "square.and.arrow.down" : "exclamationmark.triangle")
                            return .close
                        }], learns: false)
        })]
    }
}
