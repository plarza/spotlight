import AppKit
import AVFoundation
import AzaSystem
import Carbon.HIToolbox
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

/// One of Spotlight's settings, and what the launcher needs to find and change it.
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
    /// The screen it is on inside its section: "Layout shortcuts", so thirty of them don't stand between two others.
    var page: String?
    /// As it is now.
    let make: () -> Setting
    /// What its button says once it has asked first: for what can't be brought back.
    var asks: (title: String, yes: String)?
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
    case launcher = "Launcher", clipboard = "Clipboard", files = "File search", tools = "Answers", emoji = "Emoji", spelling = "Spelling", snippets = "Snippets", dictation = "Dictation", rewind = "Rewind"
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
        case .spelling: ("textformat.abc.dottedunderline", .systemOrange)
        case .snippets: ("text.quote", .systemPink)
        case .dictation: ("mic", .systemRed)
        case .rewind: ("arrow.counterclockwise", .systemIndigo)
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
            add(id, section) { .toggle(title, symbol: symbol, key.binding).detail(detail.nonEmpty).words(words) }
        }
        func keys(_ command: String, _ section: SettingsSection, page: String? = nil, title: String? = nil) {
            if let entry = shortcut(command, section, page: page, title: title) { list.append(entry) }
        }

        flag("launcher", "Launcher", "", "magnifyingglass", .launcher, Pref.launcher)
        keys("launcher.open", .launcher)
        flag("launcher.recent", "Show suggestions", "", "clock.arrow.circlepath", .launcher, Pref.launcherShowRecent)
        add("launcher.engine", .launcher) {
            .choice("Search engine", symbol: "globe", Pref.launcherSearchEngine.binding, SearchEngine.allCases.map(\.rawValue), style: .menu) { SearchEngine(rawValue: $0)?.site.name ?? $0 }
                .words("google", "duckduckgo", "kagi", "engine")
        }
        flag("menus", "Search app menus", "Find menu bar commands in the current app", "filemenu.and.selection", .launcher, Pref.menus, "menu bar")
        keys("launcher.menus", .launcher)
        flag("selection", "Look up selection", "Translate, convert or search selected text", "text.cursor", .launcher, Pref.selection, "selected", "translate")
        keys("launcher.selection", .launcher)
        flag("recall", "Search by meaning", "Finds files, clips, Rewind and dictations by what they’re about", "sparkle.magnifyingglass", .launcher, Pref.recall, "everything", "semantic", "embedding")
        keys("everything.open", .launcher)
        add("recall.model", .launcher) {
            let model = Embedder.model, state = SpeechModels.shared[model]
            let note = switch state { case .there: RecallFeature.shared.left > 0 ? "\(RecallFeature.shared.left.formatted()) to read" : "Ready"; case .coming(let part): part.formatted(.percent.precision(.fractionLength(0))); case .checking: "Checking…"; case .missing: "Download"; case .failed(let why): why }
            return .action("Model for meaning", symbol: "arrow.down.circle", value: note) { SpeechModels.shared.fetch(model) }.detail("\(model.name), \(model.bytes)")
        }
        flag("launcher.uninstaller", "Uninstaller", "Type “uninstall” and an app’s name", "trash", .launcher, Pref.uninstaller)
        add("launcher.aliases", .launcher, screen: { AliasesScreen() }) {
            let memory = LauncherMemory.shared, names = memory.state.aliases
            return .list("Aliases", Binding { memory.state.aliases.sorted { $0.value < $1.value }.map(\.key) } set: { kept in
                for id in memory.state.aliases.keys where !kept.contains(id) { memory.setAlias(nil, for: id) }
            }, about: { id in .init(name: names[id], detail: AliasesScreen.name(id)) })
                .symbol("character.cursor.ibeam").detail("Add one with ⇧⌘A")
        }
        add("launcher.hidden", .launcher, screen: { HiddenScreen() }) {
            let memory = LauncherMemory.shared
            return .list("Hidden items", Binding { memory.state.hidden } set: { kept in
                for id in memory.state.hidden where !kept.contains(id) { memory.setHidden(false, id) }
                RootScreen.shared.prepare()
            }, about: { id in .init(name: AliasesScreen.name(id)) }, removes: "Show again").symbol("eye.slash").detail("Hide one with ⇧⌘H")
        }
        add("launcher.reset", .launcher, says: "Ranking reset") {
            .action("Reset ranking", symbol: "arrow.counterclockwise",
                    asks: .init("Reset ranking?", nil, yes: "Reset")) {
                LauncherMemory.shared.forgetAll()
            }.detail("Forgets which results you usually pick").words("ranking", "reset", "history")
        }

        flag("clipboard", "Clipboard history", "Passwords are never saved", "doc.on.clipboard", .clipboard, Pref.clipboard)
        keys("launcher.clipboard", .clipboard)
        add("clipboard.limit", .clipboard) {
            .choice("Maximum items", symbol: "number", Pref.clipboardLimit.binding, [100, 250, 500, 1000, 2500, 5000], style: .menu) { "\($0.formatted()) items" }
                .detail("Pinned items are always kept")
        }
        add("clipboard.days", .clipboard) {
            .choice("Keep for", symbol: "calendar", Pref.clipboardDays.binding,
                    [.init(1, "1 day"), .init(7, "1 week"), .init(30, "1 month"), .init(90, "3 months"), .init(365, "1 year"), .init(0, "Forever")], style: .menu)
        }
        flag("clipboard.ocr", "Search text in images", "", "text.viewfinder", .clipboard, Pref.clipboardRecognizeText, "ocr")
        add("clipboard.ignored", .clipboard, screen: { AppListScreen(Pref.clipboardIgnoredApps, title: "Ignored apps") }) {
            apps("Ignored apps", nil, "nosign", Pref.clipboardIgnoredApps)
        }
        add("clipboard.clear", .clipboard, says: "Clipboard history cleared") {
            .action("Clear clipboard history", symbol: "trash", red: true,
                    asks: .init("Clear clipboard history?", "Pinned items are kept.", yes: "Clear")) { ClipboardHistory.shared.clear() }
                .detail("Pinned items are kept")
        }

        flag("files", "File search", "", "doc.text.magnifyingglass", .files, Pref.files)
        keys("launcher.files", .files)
        flag("files.launcher", "Show files in main search", "", "list.bullet.rectangle", .files, Pref.filesInLauncher)
        add("files.scopes", .files, screen: { FolderListScreen(Pref.filesScopes, title: "Folders to search") }) {
            .list("Folders to search", Pref.filesScopes.binding, prompt: "Add a folder", about: { path in
                .init(name: path, picture: Image(nsImage: Icons.ready(path.expandingTilde) ?? NSWorkspace.shared.icon(for: .folder)))
            }).symbol("folder")
        }
        add("files.ignored", .files, screen: { StringListScreen(Pref.filesIgnored, title: "Excluded folders", placeholder: "Folder name or path") }) {
            .list("Excluded folders", Pref.filesIgnored.binding, prompt: "Folder name or path", clean: { $0.trimmed.nonEmpty })
                .symbol("folder.badge.minus")
        }
        add("files.rebuild", .files) {
            .action("Rebuild index", symbol: "arrow.clockwise", value: indexStatus) { FileIndex.shared.rebuild() }
        }

        flag("calculator", "Calculator", "Maths, units, currency, dates and time zones", "function", .tools, Pref.calculator, "math")
        flag("calculator.rates", "Live exchange rates", "Updated every 6 hours", "dollarsign.arrow.circlepath", .tools, Pref.calculatorRates, "currency", "crypto")
        flag("dictionary", "Dictionary", "Type “define” and a word", "character.book.closed", .tools, Pref.dictionary)
        keys("launcher.define", .tools)
        flag("translate", "Translation", "Type “good morning in Spanish”", "character.bubble", .tools, Pref.translate, "translate", "language")
        keys("launcher.translate", .tools)
        flag("agenda", "Events and reminders", "Type “lunch with Sam friday 1pm”", "calendar", .tools, Pref.agenda, "calendar", "reminder", "schedule")
        keys("agenda.open", .tools)

        flag("emoji", "Emoji and symbols", "", "face.smiling", .emoji, Pref.emoji)
        keys("launcher.emoji", .emoji)
        add("emoji.tone", .emoji) {
            .choice("Skin tone", symbol: "hand.raised", Pref.emojiSkinTone.binding, Array(0..<6), style: .menu) { ["✋", "✋🏻", "✋🏼", "✋🏽", "✋🏾", "✋🏿"][$0] }
        }

        flag("spelling", "Check spelling in every app", "Underlines typos, and words that are right but not meant", "textformat.abc.dottedunderline", .spelling, Pref.spelling, "spell check", "autocorrect", "typo", "grammar", "proofread")
        keys("spelling.fix", .spelling)
        add("spelling.model", .spelling) {
            let model = Judge.model, state = SpeechModels.shared[model]
            let note = switch state { case .there: "Ready"; case .coming(let part): part.formatted(.percent.precision(.fractionLength(0))); case .checking: "Checking…"; case .missing: "Download"; case .failed(let why): why }
            return .action("Model for wrong words", symbol: "arrow.down.circle", value: note) { SpeechModels.shared.fetch(model) }.detail("\(model.name), \(model.bytes). Tells “their” from “there”")
        }
        add("spelling.known", .spelling, screen: { StringListScreen(Pref.spellingKnown, title: "Words to leave alone", placeholder: "Add a word") }) { .list("Words to leave alone", Pref.spellingKnown.binding).symbol("character.book.closed") }
        add("spelling.ignored", .spelling, screen: { AppListScreen(Pref.spellingIgnored, title: "Excluded apps") }) { apps("Excluded apps", "Terminals and code editors are never checked", "nosign", Pref.spellingIgnored) }

        flag("snippets", "Snippets", "Type a snippet’s keyword in any app to insert it", "text.quote", .snippets, Pref.snippets, "expand", "abbreviation")
        add("snippets.all", .snippets, screen: { SnippetsScreen() }) { .status("Edit snippets", symbol: "list.bullet", Snippets.shared.all.isEmpty ? "None" : "\(Snippets.shared.all.count)") }
        keys("snippets.open", .snippets)
        keys("snippets.new", .snippets)

        flag("dictation", "Dictation", "Runs on your Mac", "mic", .dictation, Pref.dictation, "voice", "speech", "talk")
        add("dictation.key", .dictation) {
            .choice("Dictation key", symbol: "keyboard", Pref.dictationKey.binding, Dictation.Key.allCases.map(\.rawValue), style: .menu) { Dictation.Key(rawValue: $0)?.name ?? $0 }.detail("Hold to talk, or double-tap to stay on")
        }
        add("dictation.model", .dictation, screen: { ModelsScreen() }) {
            PrefChanges.shared.read(Pref.dictationModel.key)
            let model = SpeechModel.chosen, state = model.map { SpeechModels.shared[$0] }
            let note = switch state { case .there: model?.name ?? ""; case .coming(let part): part.formatted(.percent.precision(.fractionLength(0))); case .checking: "Checking…"; default: "Not downloaded" }
            return .status("Speech model", symbol: "waveform", note).detail("Download and choose models").words("parakeet", "whisper", "cohere", "qwen", "voxtral", "canary", "transcription", "engine")
        }
        add("dictation.language", .dictation) {
            let known = SpeechModel.chosen?.languages ?? []
            return .choice("Language", symbol: "globe", Pref.dictationLanguage.binding, [""] + (known.count == 1 ? [] : known).sorted { SpeechModel.name(of: $0) < SpeechModel.name(of: $1) }, style: .menu) { $0.isEmpty ? known.count == 1 ? SpeechModel.name(of: known[0]) : "Automatic" : SpeechModel.name(of: $0) }
        }
        add("dictation.microphone", .dictation) {
            let all = Microphone.all
            return .choice("Microphone", symbol: "mic.badge.plus", Pref.dictationMicrophone.binding, [""] + all.map(\.uid), style: .menu) { uid in all.first { $0.uid == uid }?.name ?? "System default" }
        }
        flag("dictation.tidy", "Remove filler words", "Um, uh and repeated words", "scissors", .dictation, Pref.dictationTidy)
        add("dictation.words", .dictation, screen: { StringListScreen(Pref.dictationWords, title: "Custom words", placeholder: "Add a name or term") }) {
            .list("Custom words", Pref.dictationWords.binding).symbol("character.book.closed").detail("Names and terms it gets wrong")
        }
        add("dictation.transcripts", .dictation, screen: { TranscriptsScreen() }) { .status("Transcription history", symbol: "clock", count(Transcripts.shared.all.count, "transcription")) }
        keys("dictation.history", .dictation)
        add("dictation.keep", .dictation) {
            .choice("Keep last", symbol: "number", kept(Pref.dictationKeep), [0, 16, 64, 256, 1024, 4096], style: .menu) { $0 == 0 ? "None" : "\($0.formatted()) transcriptions" }.detail("Pinned transcriptions are always kept")
        }
        add("dictation.days", .dictation) {
            .choice("Delete after", symbol: "calendar", kept(Pref.dictationDays), [.init(1, "1 day"), .init(7, "1 week"), .init(30, "1 month"), .init(90, "3 months"), .init(365, "1 year"), .init(0, "Never")], style: .menu)
        }
        flag("dictation.sound", "Save recordings", "Play them back or transcribe them again", "waveform.circle", .dictation, Pref.dictationSound, "audio")
        keys("dictation.again", .dictation)

        flag("rewind", "Rewind", "Records your active window so you can search it later", "arrow.counterclockwise", .rewind, Pref.rewind, "recall", "record", "history")
        keys("rewind.open", .rewind)
        add("rewind.room", .rewind) {
            .choice("Storage limit", symbol: "internaldrive", Pref.rewindRoom.binding, [1, 2, 4, 8, 16, 32, 64, 128], style: .menu) { "\($0) GB" }.detail("Oldest images are deleted first")
        }
        add("rewind.ignored", .rewind, screen: { AppListScreen(Pref.rewindIgnored, title: "Excluded apps") }) { apps("Excluded apps", "Private windows are never recorded", "nosign", Pref.rewindIgnored) }
        keys("rewind.pause", .rewind)
        add("rewind.forget", .rewind, says: "Rewind data deleted") { .action("Delete all Rewind data", symbol: "trash", red: true) { await Rewind.shared.forgetAll() } }

        flag("switcher", "Window switcher", "Shows windows from every Space", "square.on.square", .switcher, Pref.switcher, "alt tab", "cmd tab", "app switcher")
        list.append(shortcut(key: Pref.shortcutKey(AppSwitcher.commandID), id: "switcher.keys", title: "Window switcher shortcut", detail: nil,
                             symbol: "command", standard: AppSwitcher.defaultShortcut, .switcher))

        flag("quitOnClose", "Quit apps when their last window closes", "", "xmark.circle", .windows, Pref.quitOnClose)
        add("quitOnClose.exceptions", .windows, screen: { AppListScreen(Pref.quitOnCloseExceptions, title: "Apps to keep open") }) {
            apps("Apps to keep open", nil, "infinity", Pref.quitOnCloseExceptions)
        }
        flag("greenButton", "Green button maximises windows", "Instead of entering full screen", "arrow.up.left.and.arrow.down.right", .windows, Pref.greenButton, "maximize", "maximise")
        flag("focus", "Focus follows mouse", "", "cursorarrow.motionlines", .windows, Pref.focusFollowsMouse)
        add("focus.delay", .windows) { delay("Focus delay", nil, Pref.focusFollowsMouseDelay, [0.05, 0.1, 0.15, 0.25, 0.4, 0.6]) }
        flag("focus.raise", "Raise window on focus", "", "square.2.layers.3d.top.filled", .windows, Pref.focusFollowsMouseRaise)

        flag("layout", "Window layout", "", "rectangle.split.2x1", .layout, Pref.windowManagement)
        add("layout.gap", .layout) {
            .choice("Gap between windows", symbol: "arrow.left.and.right", Pref.windowGap.binding, [0.0, 4, 8, 12, 16, 24], style: .menu) { "\(Int($0)) pt" }
        }
        for command in WindowManager.commands { keys(command.id, .layout, page: "Layout shortcuts") }

        flag("dockPreview", "Dock previews", "Hover over an icon to see its windows", "dock.rectangle", .dock, Pref.dockPreview)
        add("dockPreview.delay", .dock) { delay("Preview delay", nil, Pref.dockPreviewDelay, [0.1, 0.25, 0.4, 0.6, 1.0]) }
        flag("dockPreview.keep", "Keep Dock visible during previews", "", "dock.arrow.up.rectangle", .dock, Pref.dockPreviewKeepDock)
        flag("dockClicks", "Click Dock icon to hide app", "", "cursorarrow.click", .dock, Pref.dockClicks)

        flag("spaces", "Switch Spaces instantly", "Skips the animation", "rectangle.split.3x1", .spaces, Pref.spaces, "desktop")
        flag("spaces.swipe", "Include trackpad swipes", "", "hand.draw", .spaces, Pref.spacesSwipe)
        for command in SpaceSwitcher.commands { keys(command.id, .spaces, page: "Space shortcuts") }

        flag("scroll", "Reverse mouse scrolling", "Doesn’t affect the trackpad", "computermouse", .mouse, Pref.scroll, "natural", "wheel")
        flag("scroll.vertical", "Reverse vertical scrolling", "", "arrow.up.and.down", .mouse, Pref.scrollVertical)
        flag("scroll.horizontal", "Reverse horizontal scrolling", "", "arrow.left.and.right", .mouse, Pref.scrollHorizontal)
        flag("acceleration", "Disable mouse acceleration", "", "speedometer", .mouse, Pref.mouseAcceleration, "disable")

        flag("screenshot", "Area screenshot", "Saves a WebP and copies it", "camera.viewfinder", .capture, Pref.screenshot)
        keys("capture.screenshot", .capture)
        add("screenshot.quality", .capture) {
            .choice("Screenshot quality", symbol: "photo", Pref.screenshotQuality.binding, [101.0, 95, 90, 80, 70], style: .menu) { $0 > 100 ? "Lossless" : "\(Int($0))%" }
        }
        flag("captureText", "Capture text", "Copies text from an area of the screen", "text.viewfinder", .capture, Pref.captureText, "ocr")
        keys("capture.text", .capture)
        flag("colorPicker", "Colour picker", "", "eyedropper", .capture, Pref.colorPicker, "color")
        keys("capture.color", .capture)
        add("colorPicker.format", .capture) {
            .choice("Colour format", symbol: "number", Pref.colorFormat.binding, [.init("hex", "#FF5733"), .init("rgb", "rgb(255, 87, 51)"), .init("hsl", "hsl(11, 100%, 60%)")], style: .menu)
                .words("color")
        }

        keys("awake.toggle", .awake)
        flag("awake.display", "Keep display on too", "", "sun.max", .awake, Pref.keepAwakeDisplay)

        add("shortcuts", .shortcuts, screen: { ShortcutsScreen() }) {
            .status("All shortcuts", symbol: "command", count(Commands.all.filter { $0.shortcut != nil }.count, "shortcut"))
        }

        func permission(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ allowed: @escaping () -> Bool, _ ask: @escaping () -> Void) {
            add(id, .permissions, after: .close) { .action(title, symbol: symbol, value: allowed() ? "Allowed" : "Not allowed") { ask() }.detail(detail) }
        }
        permission("permission.accessibility", "Accessibility", "Window management, pasting and menus", "accessibility",
                   { Permissions.shared.accessibility }, { Permissions.shared.requestAccessibility() })
        permission("permission.screen", "Screen recording", "Window previews, screenshots and Rewind", "rectangle.dashed.badge.record",
                   { Permissions.shared.screenRecording }, { if !Permissions.shared.screenRecording { Permissions.shared.requestScreenRecording() } })
        permission("permission.microphone", "Microphone", "Dictation", "mic", { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }, { Permissions.shared.requestMicrophone() })
        permission("permission.disk", "Full disk access", "File search", "externaldrive", { Permissions.hasFullDiskAccess }, { Permissions.shared.requestFullDiskAccess() })
        add("permission.relaunch", .permissions, after: .close) {
            .action("Relaunch Spotlight", symbol: "arrow.clockwise") { Permissions.relaunch() }.detail("Needed after allowing screen recording")
        }

        add("login", .general) {
            .toggle("Open at login", symbol: "power", Binding { LoginItem.shared.isOn } set: { LoginItem.shared.isOn = $0 })
                .words("startup", "launch", "login")
        }
        flag("music", "Stop Music opening on its own", "When you press play or connect headphones", "music.note", .general, Pref.blockMusic,
             "apple music", "itunes", "play pause", "media keys", "airpods", "notunes")
        flag("menuBar", "Show in menu bar", "", "menubar.rectangle", .general, Pref.showMenuBarIcon)

        add("clipboard.where", .storage, after: .close) {
            .action("Clipboard folder", symbol: "folder", value: "Show") { NSWorkspace.shared.activateFileViewerSelecting([Store.folder("Clipboard")]) }
                .words("privacy", "storage", "folder")
        }
        add("backup.export", .storage, says: "Settings exported", after: .close) {
            .action("Export settings", symbol: "square.and.arrow.up") {
                guard let url = Backup.export() else { throw Problem("Couldn’t save to Downloads") }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }.detail("Saves to Downloads").words("backup", "save")
        }
        add("backup.import", .storage, screen: { ImportScreen() }) {
            .action("Import settings", symbol: "square.and.arrow.down") {}.words("backup", "restore")
        }
        add("quit", .about, after: .close) { .action("Quit Spotlight", symbol: "power") { NSApp.terminate(nil) } }
        add("version", .about) { .status("Version", symbol: "info.circle", Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–").words("about", "build", "update") }
        for n in list.indices {
            if list[n].id == "launcher.reset" { list[n].asks = ("Reset ranking?", "Reset") }
            if list[n].id == "rewind.forget" { list[n].asks = ("Delete all Rewind data?", "Delete") }
            if list[n].id == "clipboard.clear" { list[n].asks = ("Clear clipboard history?", "Clear") }
        }
        return list
    }

    static let bySection: [SettingsSection: [SettingEntry]] = Dictionary(grouping: all, by: \.section)

    /// What went wrong, in words for a row.
    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// How much history is kept, let go of as soon as it's less.
    private static func kept(_ key: Pref.Key<Int>) -> Binding<Int> { Binding { key.binding.wrappedValue } set: { key.binding.wrappedValue = $0; Transcripts.shared.trim() } }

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

    private static func delay(_ title: String, _ detail: String?, _ key: Pref.Key<Double>, _ options: [Double]) -> Setting {
        .choice(title, symbol: "timer", key.binding, options, style: .menu) { "\(Int($0 * 1000)) ms" }.detail(detail)
    }

    /// Apps by bundle identifier, picked from Applications.
    private static func apps(_ title: String, _ detail: String?, _ symbol: String, _ key: Pref.Key<[String]>) -> Setting {
        .list(title, key.binding, prompt: "Add an app", about: { id in
            let app = AppListScreen.app(id)
            return .init(name: app.name, detail: app.path == nil ? "Not on this Mac" : nil, picture: app.path.flatMap(Icons.ready).map(Image.init(nsImage:)))
        }).symbol(symbol).detail(detail)
    }

    private static func count(_ n: Int, _ noun: String) -> String { n == 0 ? "None" : "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private static var indexStatus: String {
        switch FileIndex.shared.shown {
        case .off: "Off"
        case .needsAccess: "Needs full disk access"
        case .building(let n): n > 0 ? "\(n.formatted()) so far" : "Starting"
        case .ready(let n): "\(n.formatted()) files"
        }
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
                let go: () -> Outcome = {
                    Task {
                        do { try await run(); if let says = entry.says { Toast.show(says, symbol: setting.symbolName) } } catch { Toast.show(error.localizedDescription, symbol: "exclamationmark.triangle") }
                        Launcher.shared.model.search()
                    }
                    return entry.after
                }
                item.actions = [LauncherAction(setting.name, symbol: setting.symbolName ?? "arrow.right") {
                    guard let asks = entry.asks else { return go() }
                    return .push(AskScreen(title: asks.title, yes: asks.yes, symbol: setting.symbolName ?? "questionmark") { _ = go() })
                }]
            case .page:
                break
            }
        }
        if inSearch { item.actions.append(LauncherAction("Show in Settings", symbol: "gearshape", key: .command(kVK_ANSI_Comma)) {
            let model = Launcher.shared.model
            guard model.screen is SettingsScreen else { return .push(SettingsScreen(entry.section)) }
            model.choose(filter: entry.section.rawValue)
            return .stay
        }) }
        return item
    }

    /// The sections, each with what is on in it.
    static func sectionItem(_ section: SettingsSection) -> Item {
        let settings = bySection[section] ?? [], state = state(section)
        let summary = ([state] + settings.dropFirst(state == nil ? 0 : 1).prefix(state == nil ? 3 : 2).map { $0.make().name }).compactMap { $0 }
        return Item(id: "settings:" + section.rawValue, title: section.rawValue, subtitle: state == nil ? summary.joined(separator: ", ") : summary[0] + " · " + summary.dropFirst().joined(separator: ", "),
                    icon: section.icon, actions: [LauncherAction("Open", symbol: "chevron.right") { .push(SettingsScreen(section)) }], learns: false)
    }
}

// MARK: Screens

/// The sections down the left, the chosen one's settings beside them; what is typed is searched for in all of them.
final class SettingsScreen: Screen {
    let title = "Settings"
    let placeholder = "Search Settings"
    let symbol = "gearshape"
    let layout = ScreenLayout.sidebar
    let filters = SettingsSection.allCases.map(\.rawValue)
    let initialFilter: String?

    init(_ section: SettingsSection? = nil) { initialFilter = section?.rawValue }

    func icon(of filter: String) -> ItemIcon { SettingsSection(rawValue: filter)?.icon ?? .none }

    func results(for query: String, filter: String?) -> [ResultSection] {
        if Fuzzy.Query(query).isEmpty { return Settings.listed(filter.flatMap(SettingsSection.init) ?? .launcher) }
        return [ResultSection(title: nil, items: Settings.found(query).map { Settings.item($0, inSearch: true) })]
    }
}

extension Settings {
    static func found(_ query: String) -> [SettingEntry] {
        let typed = Fuzzy.Query(query)
        return all.map { entry -> (SettingEntry, Double) in
            let setting = entry.make()
            let names = [setting.name, entry.section.rawValue + " " + setting.name, setting.line ?? ""] + setting.searchWords
            return (entry, names.map { Fuzzy.score(typed, Fuzzy.Name($0)) }.max() ?? 0)
        }.filter { $0.1 > 0.3 }.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// A section's settings, its many shortcuts under a name of their own.
    static func listed(_ section: SettingsSection) -> [ResultSection] {
        let entries = bySection[section] ?? [], apart = entries.filter { $0.page != nil }
        return [ResultSection(title: nil, items: entries.filter { $0.page == nil }.map { item($0) })] + (apart.isEmpty ? [] : [ResultSection(title: apart[0].page, items: apart.map { item($0) })])
    }
}

/// Asked before what can't be brought back.
final class AskScreen: Screen {
    let title: String, symbol: String
    private let yes: String, run: () -> Void

    init(title: String, yes: String, symbol: String, run: @escaping () -> Void) { self.title = title; self.yes = yes; self.symbol = symbol; self.run = run }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let run = run
        return [ResultSection(title: title, items: [
            Item(id: "ask:no", title: "Cancel", icon: .symbol("arrow.uturn.backward"), actions: [LauncherAction("Cancel", symbol: "arrow.uturn.backward") { Launcher.shared.model.pop(); return .stay }], learns: false),
            Item(id: "ask:yes", title: yes, icon: .symbol(symbol), actions: [LauncherAction(yes, symbol: symbol, destructive: true) { run(); Launcher.shared.model.pop(); return .stay }], learns: false),
        ])]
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
        return [ResultSection(title: nil, items: adding(typed)), ResultSection(title: rows.isEmpty ? nil : "Press ↩ to remove", items: rows)]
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
        super.init(list, title: title, placeholder: "Add a folder, e.g. ~/Projects", symbol: "folder")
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
        if rows.isEmpty { return [ResultSection(title: nil, items: [Items.note("Select a result and press ⇧⌘A to add one", symbol: "info.circle")])] }
        return [ResultSection(title: "Press ↩ to remove", items: rows)]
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
    let title = "Hidden items"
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
        if rows.isEmpty { return [ResultSection(title: nil, items: [Items.note("Select a result and press ⇧⌘H to hide it", symbol: "info.circle")])] }
        return [ResultSection(title: "Press ↩ to unhide", items: rows)]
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
