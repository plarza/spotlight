import AppKit
import Carbon.HIToolbox
import ServiceManagement

/// Spotlight's settings, in the launcher: every one a row you can find by
/// typing, flip with ↩ or open to choose. There is no settings window.
struct Setting {
    enum Kind {
        /// On or off.
        case toggle(get: () -> Bool, set: (Bool) -> Void)
        /// One of a few values, stored under a key.
        case choice(key: String, options: [(label: String, value: AnyHashable)])
        /// A global shortcut stored under a key.
        case shortcut(key: String, default: Shortcut?, needsModifier: Bool)
        /// A list edited on a screen of its own.
        case list(summary: () -> String, screen: () -> Screen)
        /// Something to do now.
        case action(summary: () -> String, run: () -> Outcome)
    }

    let id: String
    let title: String
    let detail: String
    let section: SettingsSection
    let kind: Kind
    var keywords: [String] = []
    /// Its own picture, if not its section's: a shortcut shows its command's.
    var icon: ItemIcon?

    static func flag(_ id: String, _ title: String, _ detail: String, _ section: SettingsSection, key: String, keywords: [String] = []) -> Setting {
        Setting(id: id, title: title, detail: detail, section: section,
                kind: .toggle(get: { Pref.bool(key) }, set: { Pref.store.set($0, forKey: key) }), keywords: keywords)
    }

    static func keys(_ command: String, _ title: String? = nil, _ section: SettingsSection) -> Setting? {
        guard let command = Commands.byID[command] else { return nil }
        // The title says what it is; a line under each saying so again is noise.
        return Setting(id: "shortcut." + command.id, title: (title ?? command.title) + " Shortcut", detail: "",
                       section: section,
                       kind: .shortcut(key: Pref.shortcutKey(command.id), default: command.defaultShortcut, needsModifier: false),
                       keywords: ["shortcut", "hotkey", "key"], icon: Items.icon(command))
    }
}

enum SettingsSection: String, CaseIterable {
    case launcher = "Launcher", clipboard = "Clipboard", files = "File Search", tools = "Calculator & Dictionary", emoji = "Emoji"
    case switcher = "Window Switcher", windows = "Windows", layout = "Window Layout", dock = "Dock", spaces = "Spaces"
    case mouse = "Mouse", capture = "Capture", awake = "Keep Awake", shortcuts = "Shortcuts", permissions = "Permissions"
    case general = "General"

    var symbol: String {
        switch self {
        case .launcher: return "magnifyingglass"
        case .clipboard: return "doc.on.clipboard"
        case .files: return "doc.text.magnifyingglass"
        case .tools: return "function"
        case .emoji: return "face.smiling"
        case .switcher: return "square.on.square"
        case .windows: return "macwindow"
        case .layout: return "rectangle.split.2x1"
        case .dock: return "dock.rectangle"
        case .spaces: return "rectangle.split.3x1"
        case .mouse: return "computermouse"
        case .capture: return "camera.viewfinder"
        case .awake: return "cup.and.saucer"
        case .shortcuts: return "command"
        case .permissions: return "lock.shield"
        case .general: return "gearshape"
        }
    }

    var tint: NSColor {
        switch self {
        case .launcher, .files: return .systemBlue
        case .clipboard: return .systemTeal
        case .tools: return .systemOrange
        case .emoji: return .systemYellow
        case .switcher, .windows, .layout: return .systemIndigo
        case .dock, .spaces: return .systemPurple
        case .mouse: return .systemGray
        case .capture: return .systemPink
        case .awake: return .systemBrown
        case .shortcuts, .general: return .systemGray
        case .permissions: return .systemGreen
        }
    }

    var icon: ItemIcon { .tile(symbol, tint) }
}

enum Settings {
    /// Every setting, built once: each reads and writes its value when
    /// asked, so the list itself never changes.
    static let all: [Setting] = {
        var list: [Setting] = []
        func add(_ setting: Setting?) { if let setting { list.append(setting) } }
        typealias S = Setting

        // Launcher
        add(.flag("launcher", "Launcher", "One search for apps, settings, commands and answers", .launcher, key: Pref.launcher))
        add(.keys("launcher.open", "Launcher", .launcher))
        add(.flag("launcher.recent", "Suggest What You Use Most", "Under the bar when you press ↓", .launcher, key: Pref.launcherShowRecent))
        add(S(id: "launcher.engine", title: "Search the Web With", detail: "Where “Search the web” goes", section: .launcher,
              kind: .choice(key: Pref.launcherSearchEngine, options: SearchEngine.allCases.map { ($0.name, AnyHashable($0.rawValue)) }),
              keywords: ["google", "duckduckgo", "kagi", "engine"]))
        add(.flag("launcher.uninstaller", "Uninstaller", "“uninstall zoom” removes an app with its leftovers", .launcher, key: Pref.uninstaller))
        add(S(id: "launcher.aliases", title: "Aliases", detail: "Short names that find an entry first", section: .launcher,
              kind: .list(summary: { "\(LauncherMemory.shared.state.aliases.count)" }, screen: { AliasesScreen() })))
        add(S(id: "launcher.hidden", title: "Hidden from Search", detail: "Entries you hid with ⇧⌘H", section: .launcher,
              kind: .list(summary: { "\(LauncherMemory.shared.state.hidden.count)" }, screen: { HiddenScreen() })))
        add(S(id: "launcher.reset", title: "Forget What the Launcher Learned", detail: "It ranks what you pick for what you type higher",
              section: .launcher, kind: .action(summary: { "" }, run: {
                  LauncherMemory.shared.forgetAll()
                  Toast.show("The launcher starts afresh", symbol: "arrow.counterclockwise")
                  return .refresh
              }), keywords: ["ranking", "reset", "history"]))

        // Clipboard
        add(.flag("clipboard", "Clipboard History", "Keeps what you copy; never passwords", .clipboard, key: Pref.clipboard))
        add(.keys("launcher.clipboard", "Clipboard History", .clipboard))
        add(S(id: "clipboard.limit", title: "Keep Up To", detail: "Pinned items are always kept", section: .clipboard,
              kind: .choice(key: Pref.clipboardLimit, options: [100, 250, 500, 1000, 2500, 5000].map { ("\($0) items", AnyHashable($0)) })))
        add(S(id: "clipboard.days", title: "Keep For", detail: "Older items go", section: .clipboard,
              kind: .choice(key: Pref.clipboardDays, options: [("1 day", 1), ("1 week", 7), ("1 month", 30), ("3 months", 90), ("1 year", 365),
                                                                ("Forever", 0)].map { ($0.0, AnyHashable($0.1)) })))
        add(.flag("clipboard.ocr", "Find Pictures by Their Text", "Read on this Mac in the background", .clipboard, key: Pref.clipboardRecognizeText,
                  keywords: ["ocr"]))
        add(S(id: "clipboard.ignored", title: "Never Keep From", detail: "Apps whose copies are not kept", section: .clipboard,
              kind: .list(summary: { count(Pref.strings(Pref.clipboardIgnoredApps).count, "app") },
                          screen: { AppListScreen(key: Pref.clipboardIgnoredApps, title: "Never Keep From") })))
        add(S(id: "clipboard.clear", title: "Clear Clipboard History", detail: "Pinned items stay", section: .clipboard,
              kind: .action(summary: { "" }, run: {
                  ClipboardHistory.shared.clear()
                  Toast.show("Clipboard history cleared", symbol: "trash")
                  return .refresh
              })))

        // File search
        add(.flag("files", "File Search", "A private index of your files", .files, key: Pref.files))
        add(.keys("launcher.files", "Search Files", .files))
        add(.flag("files.launcher", "Show Files in the Launcher", "From three letters typed", .files, key: Pref.filesInLauncher))
        add(S(id: "files.scopes", title: "Search In", detail: "Folders the index covers", section: .files,
              kind: .list(summary: { count(Pref.strings(Pref.filesScopes).count, "folder") },
                          screen: { FolderListScreen(key: Pref.filesScopes, title: "Search In") })))
        add(S(id: "files.ignored", title: "Skip", detail: "Folder names or paths left out", section: .files,
              kind: .list(summary: { count(Pref.strings(Pref.filesIgnored).count, "folder") },
                          screen: { StringListScreen(key: Pref.filesIgnored, title: "Skip", placeholder: "A folder name or ~/path") })))
        add(S(id: "files.rebuild", title: "Rebuild the Index", detail: "Done by itself twice a day", section: .files,
              kind: .action(summary: { indexStatus }, run: {
                  FileIndex.shared.rebuild()
                  return .refresh
              })))

        // Calculator, dictionary
        add(.flag("calculator", "Calculator", "Math, units, money, dates and time zones as you type", .tools, key: Pref.calculator))
        add(.flag("calculator.rates", "Live Exchange Rates", "Fetched only when you ask about money", .tools, key: Pref.calculatorRates,
                  keywords: ["currency", "crypto"]))
        add(.flag("dictionary", "Dictionary", "“define serendipity” goes straight to the definition", .tools, key: Pref.dictionary))
        add(.keys("launcher.define", "Define Word", .tools))

        // Emoji
        add(.flag("emoji", "Emoji & Symbols", "Search emoji by name or feeling", .emoji, key: Pref.emoji))
        add(.keys("launcher.emoji", "Emoji & Symbols", .emoji))
        add(S(id: "emoji.tone", title: "Skin Tone", detail: "For emoji that take one", section: .emoji,
              kind: .choice(key: Pref.emojiSkinTone, options: ["✋", "✋🏻", "✋🏼", "✋🏽", "✋🏾", "✋🏿"].enumerated().map { ($1, AnyHashable($0)) })))

        // Window switcher
        add(.flag("switcher", "Window Switcher", "Every window on every Space, most recent first", .switcher, key: Pref.switcher,
                  keywords: ["alt tab", "cmd tab", "app switcher"]))
        add(S(id: "switcher.keys", title: "Window Switcher Shortcut", detail: "Hold the modifier, press the key to move", section: .switcher,
              kind: .shortcut(key: Pref.shortcutKey(AppSwitcher.commandID), default: AppSwitcher.defaultShortcut, needsModifier: true)))

        // Windows
        add(.flag("quitOnClose", "Quit on Close", "Closing an app's last window quits it", .windows, key: Pref.quitOnClose))
        add(S(id: "quitOnClose.exceptions", title: "Keep Running", detail: "Apps that do not quit on close", section: .windows,
              kind: .list(summary: { count(Pref.strings(Pref.quitOnCloseExceptions).count, "app") },
                          screen: { AppListScreen(key: Pref.quitOnCloseExceptions, title: "Keep Running") })))
        add(.flag("greenButton", "Green-Button Maximize", "Fills the screen instead of going full screen", .windows, key: Pref.greenButton))
        add(.flag("focus", "Focus Follows Mouse", "The window under the pointer gets the keyboard", .windows, key: Pref.focusFollowsMouse))
        add(S(id: "focus.delay", title: "Focus After", detail: "How long the pointer rests first", section: .windows,
              kind: .choice(key: Pref.focusFollowsMouseDelay, options: [0.05, 0.1, 0.15, 0.25, 0.4, 0.6].map { ("\(Int($0 * 1000)) ms", AnyHashable($0)) })))
        add(.flag("focus.raise", "Bring Focused Windows Forward", "Raise the window as well", .windows, key: Pref.focusFollowsMouseRaise))

        // Window layout
        add(.flag("layout", "Window Layout", "Halves, thirds, quarters, maximize, displays", .layout, key: Pref.windowManagement))
        add(S(id: "layout.gap", title: "Gap Between Windows", detail: "Room around placed windows", section: .layout,
              kind: .choice(key: Pref.windowGap, options: [0.0, 4, 8, 12, 16, 24].map { ("\(Int($0)) pt", AnyHashable($0)) })))
        for command in WindowManager.commands { add(.keys(command.id, nil, .layout)) }

        // Dock
        add(.flag("dockPreview", "Dock Preview", "Hover an icon to see its windows", .dock, key: Pref.dockPreview))
        add(S(id: "dockPreview.delay", title: "Show Preview After", detail: "How long you hover first", section: .dock,
              kind: .choice(key: Pref.dockPreviewDelay, options: [0.1, 0.25, 0.4, 0.6, 1.0].map { ("\(Int($0 * 1000)) ms", AnyHashable($0)) })))
        add(.flag("dockPreview.keep", "Keep the Dock Out While Previewing", "An auto-hiding Dock stays", .dock, key: Pref.dockPreviewKeepDock))
        add(.flag("dockClicks", "Click to Hide", "Clicking the app in front hides it", .dock, key: Pref.dockClicks))

        // Spaces
        add(.flag("spaces", "Instant Space Switching", "No slide animation", .spaces, key: Pref.spaces, keywords: ["desktop"]))
        add(.flag("spaces.swipe", "Instant Trackpad Swipes", "Three- and four-finger swipes too", .spaces, key: Pref.spacesSwipe))
        for command in SpaceSwitcher.commands { add(.keys(command.id, nil, .spaces)) }

        // Mouse
        add(.flag("scroll", "Invert Mouse Scrolling", "The trackpad is left alone", .mouse, key: Pref.scroll, keywords: ["natural", "wheel"]))
        add(.flag("scroll.vertical", "Invert Vertically", "Up and down", .mouse, key: Pref.scrollVertical))
        add(.flag("scroll.horizontal", "Invert Horizontally", "Left and right", .mouse, key: Pref.scrollHorizontal))
        add(.flag("acceleration", "Disable Mouse Acceleration", "Same distance at any speed, at your tracking speed; mice only", .mouse, key: Pref.mouseAcceleration))

        // Capture
        add(.flag("screenshot", "Area Screenshot", "Saved as WebP and copied", .capture, key: Pref.screenshot))
        add(.keys("capture.screenshot", "Area Screenshot", .capture))
        add(S(id: "screenshot.quality", title: "Screenshot Quality", detail: "WebP compression", section: .capture,
              kind: .choice(key: Pref.screenshotQuality, options: [("Lossless", AnyHashable(101.0))] + [95.0, 90, 80, 70].map { ("\(Int($0))%", AnyHashable($0)) })))
        add(.flag("captureText", "Capture Text", "Copies the text in an area of the screen", .capture, key: Pref.captureText, keywords: ["ocr"]))
        add(.keys("capture.text", "Capture Text", .capture))
        add(.flag("colorPicker", "Color Picker", "Copies any color on screen", .capture, key: Pref.colorPicker))
        add(.keys("capture.color", "Pick Color", .capture))
        add(S(id: "colorPicker.format", title: "Copy Colors As", detail: "The way picked colors are written", section: .capture,
              kind: .choice(key: Pref.colorFormat, options: [("#FF5733", "hex"), ("rgb(255, 87, 51)", "rgb"), ("hsl(11, 100%, 60%)", "hsl")]
                .map { ($0.0, AnyHashable($0.1)) })))

        // Keep awake
        add(.keys("awake.toggle", "Keep Awake", .awake))
        add(.flag("awake.display", "Keep the Display On Too", "Not just the Mac", .awake, key: Pref.keepAwakeDisplay))

        // Shortcuts
        add(S(id: "shortcuts", title: "All Shortcuts", detail: "Every command and its key", section: .shortcuts,
              kind: .list(summary: { count(Commands.all.filter { $0.shortcut != nil }.count, "shortcut") }, screen: { ShortcutsScreen() })))

        // Permissions
        add(S(id: "permission.accessibility", title: "Accessibility", detail: "Window features, pasting, replacing macOS shortcuts",
              section: .permissions, kind: .action(summary: { Permissions.shared.accessibility ? "Allowed" : "Not allowed" }, run: {
                  Permissions.shared.requestAccessibility()
                  return .close
              })))
        add(S(id: "permission.screen", title: "Screen Recording", detail: "Window previews, screenshots, capture text",
              section: .permissions, kind: .action(summary: { Permissions.shared.screenRecording ? "Allowed" : "Not allowed" }, run: {
                  if Permissions.shared.screenRecording { return .stay }
                  Permissions.shared.requestScreenRecording()
                  return .close
              })))
        add(S(id: "permission.disk", title: "Full Disk Access", detail: "File search", section: .permissions,
              kind: .action(summary: { Permissions.hasFullDiskAccess ? "Allowed" : "Not allowed" }, run: {
                  Permissions.shared.requestFullDiskAccess()
                  return .close
              })))
        add(S(id: "permission.relaunch", title: "Relaunch Spotlight", detail: "Screen Recording takes effect after a relaunch",
              section: .permissions, kind: .action(summary: { "" }, run: {
                  Permissions.relaunch()
                  return .close
              })))

        // General
        add(S(id: "login", title: "Open at Login", detail: "Start Spotlight when you log in", section: .general,
              kind: .toggle(get: { SMAppService.mainApp.status == .enabled }, set: { wanted in
                  try? wanted ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
              }), keywords: ["startup", "launch"]))
        add(.flag("music", "Stop Music Opening by Itself", "Play/pause and headphones no longer open Apple Music", .general,
                  key: Pref.blockMusic, keywords: ["apple music", "itunes", "play pause", "media keys", "airpods", "notunes"]))
        add(.flag("menuBar", "Show in the Menu Bar", "Its icon opens the launcher", .general, key: Pref.showMenuBarIcon))
        add(S(id: "backup.export", title: "Export Settings", detail: "Every setting, shortcut and alias, to a file in Downloads",
              section: .general, kind: .action(summary: { "" }, run: {
                  if let url = Backup.export() {
                      NSWorkspace.shared.activateFileViewerSelecting([url])
                      Toast.show("Settings exported", symbol: "square.and.arrow.up")
                  }
                  return .close
              }), keywords: ["backup", "save"]))
        add(S(id: "backup.import", title: "Import Settings", detail: "From an exported file", section: .general,
              kind: .list(summary: { "" }, screen: { ImportScreen() }), keywords: ["backup", "restore"]))
        add(S(id: "version", title: "Version", detail: "Spotlight", section: .general,
              kind: .action(summary: { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–" }, run: { .stay })))
        add(S(id: "quit", title: "Quit Spotlight", detail: "Everything it holds is handed back", section: .general,
              kind: .action(summary: { "" }, run: {
                  NSApp.terminate(nil)
                  return .close
              })))
        return list
    }()

    static let bySection: [SettingsSection: [Setting]] = Dictionary(grouping: all, by: \.section)

    private static func count(_ n: Int, _ noun: String) -> String { n == 0 ? "None" : "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private static var indexStatus: String {
        switch FileIndex.shared.state {
        case .off: return "Off"
        case .needsAccess: return "Needs Full Disk Access"
        case .building(let n): return n > 0 ? "Indexing… \(n.formatted())" : "Indexing…"
        case .ready(let n): return "\(n.formatted()) files"
        }
    }

    // MARK: Rows

    /// A setting as a row. `inSearch` adds which section it is in.
    static func item(_ setting: Setting, inSearch: Bool = false) -> Item {
        let subtitle = inSearch ? ([setting.section.rawValue, setting.detail].filter { !$0.isEmpty }.joined(separator: " · ")) : setting.detail
        var item = Item(id: "setting:" + setting.id, title: setting.title, subtitle: subtitle, icon: setting.icon ?? setting.section.icon,
                        actions: [], learns: inSearch)
        switch setting.kind {
        case .toggle(let get, let set):
            let on = get()
            item.toggle = on
            item.actions = [LauncherAction(on ? "Turn Off" : "Turn On", symbol: on ? "poweroff" : "power") {
                set(!on)
                return .refresh
            }]
        case .choice(let key, let options):
            let current = Pref.store.object(forKey: key) as? NSObject
            item.accessory = options.first { (current?.isEqual($0.value) ?? false) }?.label ?? ""
            item.actions = [LauncherAction("Choose…", symbol: "list.bullet") {
                .push(ChoiceScreen(title: setting.title, key: key, options: options))
            }]
        case .shortcut(let key, let defaultShortcut, let needsModifier):
            let stored = Pref.store.string(forKey: key)
            let shortcut = stored.map { Shortcut(rawValue: $0) } ?? defaultShortcut
            item.accessory = shortcut?.description ?? "None"
            item.actions = [
                LauncherAction("Record Shortcut", symbol: "command") {
                    .push(ShortcutScreen(target: .pref(key: key, needsModifier: needsModifier), name: setting.title))
                },
                LauncherAction("Remove Shortcut", symbol: "xmark", key: .command(kVK_Delete)) {
                    Pref.store.set("", forKey: key)
                    return .refresh
                },
            ]
            if stored != nil, defaultShortcut != nil {
                item.actions.append(LauncherAction("Restore \(defaultShortcut!.description)", symbol: "arrow.uturn.backward") {
                    Pref.store.removeObject(forKey: key)
                    return .refresh
                })
            }
        case .list(let summary, let screen):
            item.accessory = summary()
            item.actions = [LauncherAction("Open", symbol: "chevron.right") { .push(screen()) }]
        case .action(let summary, let run):
            item.accessory = summary()
            item.actions = [LauncherAction(setting.title, symbol: "arrow.right", perform: run)]
        }
        return item
    }

    /// The sections, each with what is on in it.
    static func sectionItem(_ section: SettingsSection) -> Item {
        let settings = bySection[section] ?? []
        var summary = settings.prefix(3).map(\.title).joined(separator: ", ")
        if let first = settings.first, case .toggle(let get, _) = first.kind, settings.count > 1 {
            summary = (get() ? "On · " : "Off · ") + settings.dropFirst().prefix(2).map(\.title).joined(separator: ", ")
        }
        return Item(id: "settings:" + section.rawValue, title: section.rawValue, subtitle: summary, icon: section.icon,
                    actions: [LauncherAction("Open", symbol: "chevron.right") { .push(SettingsSectionScreen(section: section)) }],
                    learns: false)
    }
}

// MARK: Screens

/// The settings: their sections, or every setting matching what is typed.
final class SettingsScreen: Screen {
    let title = "Settings"
    let placeholder = "Search Settings"
    let layout = ScreenLayout.list
    let symbol = "gearshape"

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        let typed = Fuzzy.Query(query)
        guard !typed.isEmpty else { return [ResultSection(title: nil, items: SettingsSection.allCases.map(Settings.sectionItem))] }
        let found = Settings.all.map { setting -> (Setting, Double) in
            let names = [setting.title, setting.section.rawValue + " " + setting.title, setting.detail] + setting.keywords
            return (setting, names.map { Fuzzy.score(typed, Fuzzy.Name($0)) }.max() ?? 0)
        }.filter { $0.1 > 0.3 }.sorted { $0.1 > $1.1 }
        return [ResultSection(title: nil, items: found.map { Settings.item($0.0, inSearch: true) })]
    }
}

final class SettingsSectionScreen: Screen {
    let section: SettingsSection
    var title: String { section.rawValue }
    var placeholder: String { section.rawValue }
    let layout = ScreenLayout.list
    var symbol: String { section.symbol }

    init(section: SettingsSection) { self.section = section }

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        let typed = Fuzzy.Query(query)
        let settings = (Settings.bySection[section] ?? [])
            .filter { typed.isEmpty || Fuzzy.score(typed, Fuzzy.Name($0.title + " " + $0.keywords.joined(separator: " "))) > 0 }
        return [ResultSection(title: nil, items: settings.map { Settings.item($0) })]
    }
}

/// One value out of a few.
final class ChoiceScreen: Screen {
    let title: String
    var placeholder: String { title }
    let layout = ScreenLayout.list
    let symbol = "list.bullet"
    private let key: String
    private let options: [(label: String, value: AnyHashable)]

    init(title: String, key: String, options: [(label: String, value: AnyHashable)]) {
        self.title = title
        self.key = key
        self.options = options
    }

    /// The current choice, selected.
    var initialSelection: String? {
        let current = Pref.store.object(forKey: key) as? NSObject
        return options.first { current?.isEqual($0.value) ?? false }.map { "choice:" + $0.label }
    }

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        let current = Pref.store.object(forKey: key) as? NSObject
        let key = self.key
        let items = options.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) }.map { option in
            let chosen = current?.isEqual(option.value) ?? false
            return Item(id: "choice:\(option.label)", title: option.label, icon: .none, accessory: chosen ? "✓" : "",
                        actions: [LauncherAction("Choose", symbol: "checkmark") {
                            Pref.store.set(option.value, forKey: key)
                            Launcher.shared.model.pop()
                            return .stay
                        }], learns: false)
        }
        return [ResultSection(title: nil, items: items)]
    }
}

/// Apps by bundle identifier, stored under a key.
final class AppListScreen: Screen {
    let title: String
    var placeholder: String { title }
    let layout = ScreenLayout.list
    let symbol = "app.badge"
    private let key: String

    init(key: String, title: String) {
        self.key = key
        self.title = title
    }

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        let key = self.key
        let ids = Pref.strings(key)
        let add = Item(id: "applist:add", title: "Add an App…", icon: .symbol("plus"), actions: [LauncherAction("Add", symbol: "plus") {
            .push(AppPickerScreen { id in
                let now = Pref.strings(key)
                if !now.contains(id) { Pref.store.set(now + [id], forKey: key) }
            })
        }], learns: false)
        let rows = ids.map { id -> Item in
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            let name = url.map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? id
            return Item(id: "applist:" + id, title: name, subtitle: id, icon: url.map { .file($0.path) } ?? .symbol("app"),
                        actions: [LauncherAction("Remove", symbol: "minus.circle", destructive: true) {
                            Pref.store.set(Pref.strings(key).filter { $0 != id }, forKey: key)
                            return .refresh
                        }], learns: false)
        }
        return [ResultSection(title: nil, items: [add]), ResultSection(title: rows.isEmpty ? nil : "↩ removes", items: rows)]
    }
}

/// Choose an app from those installed.
final class AppPickerScreen: Screen {
    let title = "Choose an App"
    let placeholder = "Choose an App"
    let layout = ScreenLayout.list
    let symbol = "app.badge"
    private let pick: (String) -> Void

    init(pick: @escaping (String) -> Void) { self.pick = pick }

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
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

/// Folders, stored with the home folder as ~.
final class FolderListScreen: Screen {
    let title: String
    var placeholder: String { "Type a folder to add, like ~/Projects" }
    let layout = ScreenLayout.list
    let symbol = "folder"
    private let key: String

    init(key: String, title: String) {
        self.key = key
        self.title = title
    }

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        let key = self.key
        var adding: [Item] = []
        let typed = query.trimmed
        if !typed.isEmpty {
            // Folders matching what is typed, as a path.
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
            adding = candidates.prefix(8).map { path in
                let short = path.abbreviatingTilde
                return Item(id: "folder:add:" + path, title: "Add \(short)", icon: .file(path), actions: [
                    LauncherAction("Add", symbol: "plus") {
                        let now = Pref.strings(key)
                        if !now.contains(short) { Pref.store.set(now + [short], forKey: key) }
                        return .query("")
                    },
                    LauncherAction("Go Into", symbol: "arrow.right", key: Shortcut(key: UInt16(kVK_Tab), [])) { .query(short + "/") },
                ], learns: false)
            }
        }
        let rows = Pref.strings(key).map { folder in
            Item(id: "folder:" + folder, title: folder, icon: .file(folder.expandingTilde),
                 actions: [LauncherAction("Remove", symbol: "minus.circle", destructive: true) {
                     Pref.store.set(Pref.strings(key).filter { $0 != folder }, forKey: key)
                     return .refresh
                 }], learns: false)
        }
        return [ResultSection(title: nil, items: adding), ResultSection(title: rows.isEmpty ? nil : "↩ removes", items: rows)]
    }
}

/// Short strings, stored under a key.
final class StringListScreen: Screen {
    let title: String
    let placeholder: String
    let layout = ScreenLayout.list
    let symbol = "list.bullet"
    private let key: String

    init(key: String, title: String, placeholder: String) {
        self.key = key
        self.title = title
        self.placeholder = placeholder
    }

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        let key = self.key
        let typed = query.trimmed
        let now = Pref.strings(key)
        var adding: [Item] = []
        if !typed.isEmpty, !now.contains(typed) {
            adding.append(Item(id: "string:add", title: "Add “\(typed)”", icon: .symbol("plus"), actions: [LauncherAction("Add", symbol: "plus") {
                Pref.store.set(Pref.strings(key) + [typed], forKey: key)
                return .query("")
            }], learns: false))
        }
        let rows = now.filter { typed.isEmpty || $0.localizedCaseInsensitiveContains(typed) }.map { value in
            Item(id: "string:" + value, title: value, icon: .symbol("folder.badge.minus"),
                 actions: [LauncherAction("Remove", symbol: "minus.circle", destructive: true) {
                     Pref.store.set(Pref.strings(key).filter { $0 != value }, forKey: key)
                     return .refresh
                 }], learns: false)
        }
        return [ResultSection(title: nil, items: adding), ResultSection(title: rows.isEmpty ? nil : "↩ removes", items: rows)]
    }
}

final class AliasesScreen: Screen {
    let title = "Aliases"
    let placeholder = "Aliases"
    let layout = ScreenLayout.list
    let symbol = "character.cursor.ibeam"

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        let memory = LauncherMemory.shared
        let rows = memory.state.aliases.sorted { $0.value < $1.value }
            .filter { query.isEmpty || $0.value.localizedCaseInsensitiveContains(query) }
            .map { id, alias in
                Item(id: "alias:" + id, title: alias, subtitle: Self.name(id), icon: .symbol("character.cursor.ibeam"),
                     actions: [LauncherAction("Remove Alias", symbol: "minus.circle", destructive: true) {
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
    let title = "Hidden from Search"
    let placeholder = "Hidden from Search"
    let layout = ScreenLayout.list
    let symbol = "eye.slash"

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        let memory = LauncherMemory.shared
        let rows = memory.state.hidden.map { id in
            Item(id: "hidden:" + id, title: AliasesScreen.name(id), icon: id.hasPrefix("app:") ? .file(String(id.dropFirst(4))) : .symbol("eye.slash"),
                 actions: [LauncherAction("Show Again", symbol: "eye") {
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
    let placeholder = "Search Shortcuts"
    let layout = ScreenLayout.list
    let symbol = "command"

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        let typed = Fuzzy.Query(query)
        var groups: [String: [Item]] = [:]
        var order: [String] = []
        for command in Commands.all {
            guard typed.isEmpty || Fuzzy.score(typed, Fuzzy.Name(command.title + " " + command.group)) > 0,
                  let setting = Setting.keys(command.id, nil, .shortcuts) else { continue }
            var item = Settings.item(setting)
            item.title = command.title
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
    let placeholder = "Import Settings"
    let layout = ScreenLayout.list
    let symbol = "square.and.arrow.down"

    func results(for query: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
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
                            Toast.show(Backup.importFile(url), symbol: "square.and.arrow.down")
                            return .close
                        }], learns: false)
        })]
    }
}
