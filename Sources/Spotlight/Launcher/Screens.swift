import AppKit
import AzaSystem
import SwiftUI
import Carbon.HIToolbox

// MARK: Clipboard

final class ClipboardScreen: Screen {
    let title = "Clipboard history"
    let placeholder = "Clipboard"
    let symbol = "doc.on.clipboard"
    /// The clip in full beside the list: the whole text, the picture.
    let layout = ScreenLayout.split
    let filters = ["All", "Text", "Images", "Links", "Colours", "Files"]
    private static let kinds: [String: ClipboardHistory.Kind] = ["Text": .text, "Images": .image, "Links": .link, "Colours": .color, "Files": .files]
    let initialQuery: String
    /// What the last search found, shown while the next one runs.
    private var shown: [ResultSection] = []

    init(query: String = "") { initialQuery = query }

    func results(for query: String, filter: String?) -> [ResultSection] {
        guard Pref.clipboard.value else {
            return [ResultSection(title: nil, items: [Items.note("Clipboard history is off in Settings", symbol: "doc.on.clipboard")])]
        }
        // Read here, so a new clip searches again.
        let clips = ClipboardHistory.shared.all
        guard query.trimmed.isEmpty else { return shown.isEmpty ? [Items.searching] : shown }
        return sections(clips, query: query, filter: filter)
    }

    /// Searching the text of every clip is done off the main thread.
    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
        guard Pref.clipboard.value, !query.trimmed.isEmpty else { return nil }
        let found = await ClipboardHistory.shared.search(query)
        guard !Task.isCancelled else { return nil }
        shown = sections(found, query: query, filter: filter)
        return shown
    }

    private func sections(_ found: [ClipboardHistory.Clip], query: String, filter: String?) -> [ResultSection] {
        var clips = found
        if let kind = filter.flatMap({ Self.kinds[$0] }) { clips = clips.filter { $0.kind == kind } }
        if clips.isEmpty {
            return [ResultSection(title: nil, items: [Items.note(query.isEmpty ? "Copy something and it shows up here" : "Nothing copied matches",
                                                                symbol: "doc.on.clipboard")])]
        }
        let pinned = clips.filter(\.pinned).map(Items.clip)
        var sections = [ResultSection(title: "Pinned", items: pinned)]
        // By day, newest first.
        let calendar = Calendar.current, today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today, week = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        for clip in clips where !clip.pinned {
            let day = clip.date >= today ? "Today" : clip.date >= yesterday ? "Yesterday" : clip.date >= week ? "Last 7 Days" : "Earlier"
            if sections[sections.count - 1].title != day { sections.append(ResultSection(title: day, items: [])) }
            sections[sections.count - 1].items.append(Items.clip(clip))
        }
        return sections
    }
}

// MARK: Emoji

final class EmojiScreen: Screen {
    let title = "Emoji and symbols"
    let placeholder = "Emoji"
    let layout = ScreenLayout.grid(columns: 10)
    let symbol = "face.smiling"
    /// Each group by its first word: "Smileys", "People", "Animals"…
    let filters = ["All"] + EmojiCatalog.groups.map { String($0.split(separator: " ").first ?? "") }
    let initialQuery: String

    init(query: String = "") { initialQuery = query }

    /// What was last found, and as it was shown, while the next search runs.
    private static var made: (tone: Int, groups: [ResultSection])?
    private var found: (query: String, emoji: [EmojiCatalog.Emoji])?
    private var shown: [ResultSection] = []

    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
        guard !query.trimmed.isEmpty, found?.query != query else { return nil }
        let emoji = await EmojiCatalog.search(query)
        guard !Task.isCancelled else { return nil }
        found = (query, emoji)
        return results(for: query, filter: filter)
    }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let group = filter.flatMap { chip in EmojiCatalog.groups.first { $0.hasPrefix(chip) } }
        let tone = LauncherAction("Change skin tone", symbol: "hand.raised", key: .command(kVK_ANSI_T)) {
            Pref.emojiSkinTone.value = (Pref.emojiSkinTone.value + 1) % 6
            return .refresh
        }
        func items(_ list: [EmojiCatalog.Emoji]) -> [Item] {
            list.map { emoji in
                var item = Items.emoji(emoji)
                item.actions.append(tone)
                return item
            }
        }
        guard query.trimmed.isEmpty else {
            guard let found, found.query == query else { return shown.isEmpty ? [Items.searching] : shown }
            shown = [ResultSection(title: nil, items: items(found.emoji.filter { group == nil || $0.group == group }))]
            return shown
        }
        shown = []
        let all = EmojiCatalog.all
        if let group { return [ResultSection(title: nil, items: items(all.filter { $0.group == group }))] }
        let byCharacter = Dictionary(all.map { ($0.character, $0) }) { first, _ in first }
        var sections = [ResultSection(title: "Frequently used", items: items(EmojiCatalog.Usage.shared.frequent.compactMap { byCharacter[$0] }))]
        // The nineteen hundred of them are made once for each skin tone.
        if Self.made?.tone != Pref.emojiSkinTone.value {
            Self.made = (Pref.emojiSkinTone.value, EmojiCatalog.groups.map { group in ResultSection(title: group, items: items(all.filter { $0.group == group })) })
        }
        return sections + Self.made!.groups
    }
}

// MARK: Files

final class FilesScreen: Screen {
    let title = "Search files"
    let placeholder = "Files"
    let symbol = "folder"
    let filters = ["All", "Folders", "Documents", "Images", "PDFs", "Code"]
    private static let kinds: [String: Set<String>] = [
        "Documents": ["doc", "docx", "pages", "txt", "md", "rtf", "key", "numbers", "xlsx", "xls", "ppt", "pptx", "csv", "odt"],
        "Images": ["png", "jpg", "jpeg", "heic", "gif", "webp", "avif", "tiff", "svg", "raw", "psd"],
        "PDFs": ["pdf"],
        "Code": ["swift", "py", "js", "ts", "tsx", "jsx", "go", "rs", "c", "h", "cpp", "m", "java", "kt", "rb", "sh", "json", "yml",
                 "yaml", "toml", "html", "css", "sql"],
    ]
    let initialQuery: String
    /// What the last search found, shown while the next one runs.
    private var shown: [ResultSection] = []

    init(query: String = "") { initialQuery = query }

    func results(for query: String, filter: String?) -> [ResultSection] {
        // The state is read here, so indexing progress searches again.
        switch FileIndex.shared.state {
        case .off:
            return [ResultSection(title: nil, items: [Items.note("File search is off in Settings", symbol: "doc.text.magnifyingglass")])]
        case .needsAccess:
            return [ResultSection(title: nil, items: [
                Item(id: "files:access", title: "Allow full Disk access to search your files", subtitle: "Spotlight keeps a private index on this Mac",
                     icon: .symbol("lock.shield"), actions: [LauncherAction("Open Privacy Settings", symbol: "gearshape") {
                    Permissions.shared.requestFullDiskAccess()
                    return .close
                }], learns: false),
            ])]
        case .building, .ready:
            _ = FileIndex.shared.contents
            guard !query.trimmed.isEmpty else {
                var what = "Type to search \((FileIndex.shared.state.count ?? 0).formatted()) files"
                if case .ready(let count) = FileIndex.shared.contents, count > 0 { what += " by name, or \(count.formatted()) by what they say" }
                return [ResultSection(title: nil, items: [status ?? Items.note(what, symbol: "doc.text.magnifyingglass")])]
            }
            return shown.isEmpty ? [Items.searching] : shown
        }
    }

    /// While the index is being built, how far it has got.
    private var status: Item? {
        if case .building(let count) = FileIndex.shared.state {
            return Items.note(count > 0 ? "Indexing… \(count.formatted()) files so far" : "Indexing your files…", symbol: "hourglass")
        }
        if case .reading(let done, let total) = FileIndex.shared.contents {
            return Items.note("Reading the text in your files… \(done.formatted()) of \(total.formatted())", symbol: "hourglass")
        }
        return nil
    }

    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
        guard !query.trimmed.isEmpty, FileIndex.shared.state.count != nil else { return nil }
        // By name and by what they say, at once. The names show first if reading the files takes longer.
        let reading = Task { filter == "Folders" ? [] : await FileIndex.shared.findText(query, limit: filter == nil ? 40 : 200) }
        let named = await FileIndex.shared.find(query, limit: filter == nil ? 60 : 400)
        let sooner = Task {
            guard (try? await Task.sleep(for: .milliseconds(16))) != nil, !Task.isCancelled else { return }
            // Without a name, what the files say comes first: that is waited for.
            let names = sections(named, [], query, filter)
            if names.contains(where: { $0.title == "Names" }) { partly(names) }
        }
        let said = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
        sooner.cancel()
        guard !Task.isCancelled else { return nil }
        shown = sections(named, said, query, filter)
        return shown
    }

    private func sections(_ named: [FileIndex.Hit], _ said: [FileIndex.Line], _ query: String, _ filter: String?) -> [ResultSection] {
        var hits = named, text = said
        if filter == "Folders" {
            hits = hits.filter(\.isDirectory)
        } else if let filter, let kinds = Self.kinds[filter] {
            hits = hits.filter { kinds.contains(($0.path as NSString).pathExtension.lowercased()) }
            text = text.filter { kinds.contains(($0.path as NSString).pathExtension.lowercased()) }
        }
        let names = Set(hits.map(\.path))
        text = text.filter { !names.contains($0.path) }
        let status = status.map { [ResultSection(title: nil, items: [$0])] } ?? []
        guard !hits.isEmpty || !text.isEmpty else {
            return status + [ResultSection(title: nil, items: [Items.note("No files match", symbol: "doc.text.magnifyingglass")])]
        }
        // Always with their titles: one that came with the text would push the names down.
        return status + [ResultSection(title: "Names", items: hits.prefix(60).map { Items.file($0.path, modified: $0.modified) }),
                         ResultSection(title: "Text", items: text.prefix(40).map { Items.line($0, typed: query.trimmed) })].filter { !$0.items.isEmpty }
    }
}

// MARK: Definition

final class DefinitionScreen: Screen {
    let title = "Dictionary"
    let symbol = "character.book.closed"
    let layout = ScreenLayout.document
    let initialQuery: String

    init(word: String) { initialQuery = word }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let word = query.trimmed
        guard !word.isEmpty else { return [] }
        switch Definitions.known(word) {
        case let entry??: return [ResultSection(title: nil, items: [Items.definition(entry)])]
        case nil: return [Items.searching]
        case .some(nil): return []
        }
    }

    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
        let word = query.trimmed
        guard !word.isEmpty else { return nil }
        if Definitions.known(word) == nil {
            await Definitions.look(up: [word], suggesting: nil)
            partly(results(for: query, filter: filter))
        }
        guard case let page?? = Definitions.known(word), !page.isWhole else { return results(for: query, filter: filter) }
        // The other dictionaries go under what is there.
        _ = await Definitions.whole(word)
        return Task.isCancelled ? nil : results(for: query, filter: filter)
    }
}

// MARK: Uninstall

final class UninstallScreen: Screen {
    let title: String
    let placeholder = "Filter what will be removed"
    let symbol = "trash"
    private let app: AppCatalog.App
    private var found: [Uninstaller.Leftover]?
    private var excluded: Set<String> = []

    init(app: AppCatalog.App) {
        self.app = app
        title = "Uninstall \(app.name)"
        scan = Task { await Uninstaller.leftovers(of: app.path) }
    }

    /// Found once, in the background.
    private let scan: Task<[Uninstaller.Leftover], Never>

    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
        guard found?.allSatisfy({ $0.size != nil }) != true else { return nil }
        // What there is takes milliseconds to find; how large it all is can take seconds.
        found = await scan.value
        partly(results(for: query, filter: filter))
        for (n, leftover) in (found ?? []).enumerated() where !Task.isCancelled {
            found?[n].size = await Uninstaller.measured(leftover.url)
        }
        found = found.map { [$0[0]] + $0.dropFirst().sorted { ($0.size ?? 0) > ($1.size ?? 0) } }
        return results(for: query, filter: filter)
    }

    func results(for query: String, filter: String?) -> [ResultSection] {
        guard let found else { return [Items.searching] }
        let chosen = found.filter { !excluded.contains($0.id) }
        let isMeasured = found.allSatisfy { $0.size != nil }
        let size = isMeasured ? " (\(chosen.reduce(0) { $0 + ($1.size ?? 0) }.formatted(.byteCount(style: .file))))" : ""
        let app = self.app
        let go = Item(id: "uninstall:go", title: "Move \(chosen.count) \(chosen.count == 1 ? "item" : "items") to the Trash\(size)",
                      subtitle: "Quits \(app.name) first. Everything can be put back from the Trash.", icon: .file(app.path),
                      actions: [LauncherAction("Uninstall \(app.name)", symbol: "trash", destructive: true) {
            Task {
                let (removed, bytes) = await Uninstaller.uninstall(app.path, items: chosen)
                Toast.show("\(app.name) uninstalled: \(removed) items, \(bytes.formatted(.byteCount(style: .file)))", symbol: "trash")
                AppCatalog.shared.scan()
            }
            return .close
        }], learns: false)
        let filter = query.trimmed
        let rows = found.filter { filter.isEmpty || $0.url.path.localizedCaseInsensitiveContains(filter) }.map { leftover -> Item in
            let included = !excluded.contains(leftover.id)
            var actions = [LauncherAction(included ? "Keep this" : "Remove this", symbol: included ? "checkmark.circle" : "circle") { [weak self] in
                if leftover.isApp { return .stay }
                if included { self?.excluded.insert(leftover.id) } else { self?.excluded.remove(leftover.id) }
                return .refresh
            }]
            actions.append(LauncherAction("Show in Finder", symbol: "folder", key: .command(kVK_Return)) {
                NSWorkspace.shared.activateFileViewerSelecting([leftover.url]); return .stay })
            return Item(id: "leftover:" + leftover.id, title: leftover.url.lastPathComponent,
                        subtitle: leftover.url.deletingLastPathComponent().path.abbreviatingTilde,
                        icon: .symbol(included ? "checkmark.circle.fill" : "circle"),
                        accessory: leftover.size?.formatted(.byteCount(style: .file)) ?? "", actions: actions, learns: false)
        }
        return [ResultSection(title: nil, items: [go]), ResultSection(title: "Will be removed (↩ to keep one)", items: rows)]
    }
}

// MARK: Alias

/// Type a short name that finds an entry first.
final class AliasScreen: Screen {
    let title: String
    let placeholder: String
    let symbol = "character.cursor.ibeam"
    let initialQuery: String
    let isInput = true
    private let id: String

    init(id: String, name: String) {
        self.id = id
        title = "Alias for \(name)"
        placeholder = "Type an alias for \(name)"
        initialQuery = LauncherMemory.shared.alias(id) ?? ""
    }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let alias = query.trimmed
        let id = self.id
        var items: [Item] = []
        if !alias.isEmpty {
            items.append(Item(id: "alias:save", title: "Save “\(alias)” as the alias", icon: .symbol("character.cursor.ibeam"),
                              actions: [LauncherAction("Save alias", symbol: "checkmark") {
                LauncherMemory.shared.setAlias(alias, for: id)
                Launcher.shared.model.pop()
                return .refresh
            }], learns: false))
        }
        if LauncherMemory.shared.alias(id) != nil {
            items.append(Item(id: "alias:remove", title: "Remove the alias", icon: .symbol("xmark"), actions: [LauncherAction("Remove alias", symbol: "xmark") {
                LauncherMemory.shared.setAlias(nil, for: id)
                Launcher.shared.model.pop()
                return .refresh
            }], learns: false))
        }
        return [ResultSection(title: nil, items: items)]
    }
}

// MARK: Shortcut

/// Press keys to give an app or command its own global shortcut.
final class ShortcutScreen: Screen {
    enum Target {
        case app(String)
        case command(String)
        /// A shortcut stored under a key; the window switcher's must have a
        /// modifier, since it is held.
        case setting(Binding<KeyShortcut?>, needsModifier: Bool)
    }

    let title: String
    let placeholder: String
    let symbol = "command"
    let isInput = true
    private let target: Target
    private let recorder = ShortcutRecorder()

    init(target: Target, name: String) {
        self.target = target
        title = "Shortcut for \(name)"
        placeholder = "Press the keys for \(name)…"
        // Once the screen is on the stack.
        Task { [weak self] in self?.record() }
    }

    private var current: Shortcut? {
        switch target {
        case .app(let path): return AppShortcuts.shortcut(for: path)
        case .command(let id): return Commands.byID[id]?.shortcut
        case .setting(let keys, _): return keys.wrappedValue.map(Shortcut.init)
        }
    }

    private func save(_ shortcut: Shortcut?) {
        switch target {
        case .app(let path): AppShortcuts.set(shortcut, for: path)
        case .command(let id): Pref.store.set(shortcut?.rawValue ?? "", forKey: Pref.shortcutKey(id))
        case .setting(let keys, _): keys.wrappedValue = shortcut?.keys
        }
        Commands.syncShortcuts()
    }

    private func record() {
        let model = Launcher.shared.model
        model.isRecordingShortcut = true
        recorder.onCancel = {
            model.isRecordingShortcut = false
            if model.screen === self { model.pop() }
        }
        var needsModifier = false
        if case .setting(_, let needs) = target { needsModifier = needs }
        recorder.start(needsModifier: needsModifier) { [weak self] shortcut in
            model.isRecordingShortcut = false
            guard let self else { return }
            self.save(shortcut)
            Toast.show(shortcut.map { "Shortcut set: \($0.description)" } ?? "Shortcut removed", symbol: "command")
            if model.screen === self { model.pop() }
        }
    }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let now = current?.description ?? "None"
        return [ResultSection(title: nil, items: [
            Items.note("Now: \(now). Press a new shortcut, ⌫ to remove, ⎋ to cancel.", symbol: "command"),
        ])]
    }

    func dismissed() {
        recorder.onCancel = nil
        recorder.stop()
        Launcher.shared.model.isRecordingShortcut = false
    }
}

// MARK: Applications

/// Every app as a grid of icons, as macOS's Spotlight's Applications view: the ones
/// you use most first, then all of them by name, with chips by category.
final class AppsScreen: Screen {
    let title = "Applications"
    let layout = ScreenLayout.grid(columns: 7)
    let symbol = "square.grid.3x3"

    /// The categories apps declare, most common first.
    let filters: [String] = {
        var counts: [String: Int] = [:]
        for app in AppCatalog.shared.apps { if let category = app.category { counts[category, default: 0] += 1 } }
        return ["All"] + counts.sorted { $0.value > $1.value }.prefix(8).map(\.key)
    }()

    func results(for query: String, filter: String?) -> [ResultSection] {
        let memory = LauncherMemory.shared
        var apps = AppCatalog.shared.apps.filter { !memory.isHidden($0.id) }
        if let filter { apps = apps.filter { $0.category == filter } }
        let typed = Fuzzy.Query(query)
        if !typed.isEmpty {
            let scored = apps.map { app in (app, app.names.map { Fuzzy.score(typed, $0) }.max() ?? 0) }.filter { $0.1 > 0 }
            return [ResultSection(title: nil, items: scored.sorted { $0.1 > $1.1 }.map { Items.app($0.0) })]
        }
        let sorted = apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard filter == nil else { return [ResultSection(title: nil, items: sorted.map(Items.app))] }
        let byID = Dictionary(apps.map { ($0.id, $0) }) { first, _ in first }
        let recent = memory.mostUsed(40).compactMap { byID[$0] }.prefix(7)
        return [ResultSection(title: nil, items: recent.map(Items.app)), ResultSection(title: nil, items: sorted.map(Items.app))]
    }
}

// MARK: Actions

/// Every command, as macOS's Spotlight's Actions view, with its shortcut
/// or a way to give it one.
final class ActionsScreen: Screen {
    let title = "Actions"
    let symbol = "square.stack.3d.up"
    let filters: [String] = {
        var groups: [String] = []
        for command in Commands.available where !groups.contains(command.group) { groups.append(command.group) }
        return ["All"] + groups
    }()

    func results(for query: String, filter: String?) -> [ResultSection] {
        var commands = Commands.available.filter { filter == nil || $0.group == filter }
        let typed = Fuzzy.Query(query)
        if !typed.isEmpty {
            commands = commands.map { ($0, max(Fuzzy.score(typed, Fuzzy.Name($0.title)), Fuzzy.score(typed, Fuzzy.Name($0.group)))) }
                .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.map(\.0)
        }
        let items = commands.map { command -> Item in
            var item = Items.command(command)
            if item.accessory.isEmpty { item.accessory = "Add shortcut" }
            return item
        }
        return [ResultSection(title: nil, items: items)]
    }
}
