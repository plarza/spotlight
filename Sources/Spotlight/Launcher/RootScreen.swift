import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// The launcher's first screen: one search across apps, System Settings,
/// every Spotlight command, and answers worked out from what you type.
///
/// Typing is read for what it means first: "12% of 80", "time in tokyo",
/// "define serendipity", "#ff5733", "awake 2h", "quit safari", "uninstall
/// zoom", ":smile", "clip invoice", "~/Downloads". Then everything that
/// matches by name, ranked by how well it matches and what you usually pick.
final class RootScreen: Screen {
    static let shared = RootScreen()

    let title = "Spotlight"
    let placeholder = "Search"

    /// Everything findable by name, built when the launcher opens.
    private struct Entry {
        let id: String
        let names: [Fuzzy.Name]
        /// Other words it answers to, which count for less than its name:
        /// "left" finds Left Half before Previous Space.
        var keywords: [Fuzzy.Name] = []
        let make: () -> Item

        init(id: String, names: [Fuzzy.Name], keywords: [Fuzzy.Name] = [], make: @escaping () -> Item) {
            self.id = id
            self.names = names
            self.keywords = keywords
            self.make = make
        }
    }

    /// Settings panes, settings and commands; apps are read from the
    /// catalog as it is, so ones it finds while the launcher is open show.
    private var entries: [Entry] = []

    /// Gathers what can be found besides apps: cheap, and done each time the
    /// launcher opens, since what is available changes with the settings.
    func prepare() {
        var entries: [Entry] = []
        let memory = LauncherMemory.shared
        for pane in SettingsPanes.all where !memory.isHidden(pane.item) {
            entries.append(Entry(id: pane.item, names: [pane.name, Fuzzy.Name("Settings " + pane.name.text)]) { Items.pane(pane) })
        }
        // Settings by name; shortcuts stay in Settings, where they belong,
        // and on each command (⇧⌘K).
        for setting in Settings.all where !memory.isHidden("setting:" + setting.id) {
            if case .shortcut = setting.kind { continue }
            entries.append(Entry(id: "setting:" + setting.id, names: [Fuzzy.Name(setting.title)],
                                 keywords: ([setting.section.rawValue + " " + setting.title] + setting.keywords).map(Fuzzy.Name.init)) {
                Settings.item(setting, inSearch: true)
            })
        }
        for section in SettingsSection.allCases {
            let names = [section.rawValue + " Settings"].map(Fuzzy.Name.init)
            entries.append(Entry(id: "settings:" + section.rawValue, names: names) { Settings.sectionItem(section) })
        }
        for command in Commands.available where !memory.isHidden("command:" + command.id) {
            // Spotlight's own settings answer to its name too; plain
            // "settings" is System Settings.
            let names = [command.title] + (command.id == "app.settings" ? ["Spotlight"] : [])
            entries.append(Entry(id: "command:" + command.id, names: names.map(Fuzzy.Name.init),
                                 keywords: command.keywords.map(Fuzzy.Name.init)) { Items.command(command) })
        }
        self.entries = entries
    }

    /// Every app not hidden, then everything else.
    private var all: [Entry] {
        if entries.isEmpty { prepare() }
        let memory = LauncherMemory.shared
        return AppCatalog.shared.apps.filter { !memory.isHidden($0.id) }.map { app in Entry(id: app.id, names: app.names) { Items.app(app) } }
            + entries
    }

    // MARK: Results

    func results(for raw: String, filter: String?) -> [ResultSection] { sections(raw.trimmed) }

    /// What takes longer: definitions (the Mac's dictionaries), files (the
    /// index, after a short pause, since typing fast should not search every
    /// letter) and clips, off the main thread; then everything again.
    func later(for raw: String, filter: String?) async -> [ResultSection]? {
        let query = raw.trimmed
        let words = Pref.dictionary.value ? [Definitions.intent(query) ?? (Self.isWord(query) ? query : nil)].compactMap { $0 } : []
        let files = filesWanted(query)
        let clips = Pref.clipboard.value ? Intents.stripped(query, prefixes: Self.clipPrefixes, suffixes: []) : nil
        let unknown = words.filter { Definitions.known($0) == nil }
        guard !unknown.isEmpty || files != nil || clips != nil else { return nil }
        async let defined: Void = Definitions.look(up: unknown, suggesting: Definitions.intent(query))
        async let found = clips == nil ? nil : ClipboardHistory.shared.search(clips!)
        var hits: [FileIndex.Hit]?
        if let files, (try? await Task.sleep(for: .milliseconds(60))) != nil {
            // In the launcher only strong matches, and no apps: they are above.
            hits = await FileIndex.shared.find(files.text, limit: files.limit + 4, strong: !files.first)
                .filter { files.first || !$0.path.hasSuffix(".app") }.prefix(files.limit).map { $0 }
        }
        _ = await defined
        let clipped = await found
        guard !Task.isCancelled else { return nil }
        // A definition found meanwhile is an answer: no files under it.
        if filesWanted(query) == nil { hits = nil }
        return sections(query, files: hits.flatMap { $0.isEmpty ? nil : (files!, $0) }, clips: clipped.map { (clips!, $0) })
    }

    private static let clipPrefixes = ["clip ", "clipboard ", "copied ", "pasteboard ", "paste "]

    /// One word, worth looking up: "serendipity" gets a definition among the
    /// ways to use it.
    private static func isWord(_ query: String) -> Bool {
        query.count >= 3 && query.allSatisfy(\.isLetter)
    }

    /// The files to look for: asked for ("file readme", first), or a
    /// plain search that is not an answer or a path (a few, before the
    /// fallbacks).
    private func filesWanted(_ query: String) -> (text: String, limit: Int, first: Bool)? {
        guard Pref.files.value, case .ready = FileIndex.shared.state else { return nil }
        if let files = Intents.stripped(query, prefixes: ["file ", "files ", "find ", "folder "], suffixes: []), !files.isEmpty {
            return (files, 12, true)
        }
        guard Pref.filesInLauncher.value, query.count >= 3, !query.hasPrefix("/"), !query.hasPrefix("~"),
              (Pref.calculator.value ? Calculator.evaluate(query) : nil) == nil, ColorValue.parse(query) == nil,
              Definitions.intent(query).flatMap({ Definitions.known($0) ?? nil }) == nil else { return nil }
        return (query, 5, false)
    }

    private func sections(_ query: String, files: ((text: String, limit: Int, first: Bool), [FileIndex.Hit])? = nil,
                          clips: (String, [ClipboardHistory.Clip])? = nil) -> [ResultSection] {
        guard !query.isEmpty else { return empty() }
        var answers: [Item] = []
        var intents: [Item] = []
        var extra: [ResultSection] = []
        let lower = query.lowercased()

        // Answers worked out from the text.
        if Pref.calculator.value, let result = Calculator.evaluate(query) { answers.append(Items.calculation(result)) }
        if let color = ColorValue.parse(query) { answers.append(Items.color(color)) }
        var definedWord: String?
        if Pref.dictionary.value, let word = Definitions.intent(query) {
            definedWord = word
            // Looked up off the main thread: known once `later` has.
            if case let entry?? = Definitions.known(word) {
                answers.append(Items.definition(entry))
            } else if let close = Definitions.suggestions(for: word) {
                intents += close.compactMap { Definitions.known($0) ?? nil }.map(Items.definition)
                if intents.isEmpty { intents.append(Items.note("No definition for “\(word)”", symbol: "character.book.closed")) }
            }
        }
        if let awake = Intents.keepAwake(lower) { intents.append(awake) }
        intents += Intents.appVerbs(query, apps: AppCatalog.shared.apps)
        if let url = Intents.url(query) { intents.append(url) }
        if query.hasPrefix("/") || query.hasPrefix("~") { intents += Intents.paths(query) }

        // Emoji and clipboard by asking: ":smile", "emoji heart", "clip invoice".
        if Pref.emoji.value, let words = Intents.stripped(query, prefixes: [":", "emoji ", "emojis "], suffixes: [" emoji"]),
           !words.isEmpty {
            let found = EmojiCatalog.search(words, limit: 8).map(Items.emoji)
            if !found.isEmpty {
                extra.append(ResultSection(title: "Emoji", items: found + [Items.more("All emoji for “\(words)”", symbol: "face.smiling") {
                    .push(EmojiScreen(query: words)) }]))
            }
        }
        if let (words, found) = clips {
            extra.append(ResultSection(title: "Clipboard", items: found.prefix(6).map(Items.clip) + [
                Items.more("Search clipboard for “\(words)”", symbol: "doc.on.clipboard") { .push(ClipboardScreen(query: words)) }]))
        }

        // Everything by name. "open x" and "launch x" mean x.
        var nameQuery = query
        for verb in ["open ", "launch ", "start ", "run ", "go to "] where lower.hasPrefix(verb) && lower.count > verb.count {
            nameQuery = String(query.dropFirst(verb.count))
        }
        let matches = rank(nameQuery)

        var sections: [ResultSection] = []
        if !answers.isEmpty { sections.append(ResultSection(title: nil, items: answers)) }
        if !intents.isEmpty { sections.append(ResultSection(title: answers.isEmpty ? nil : "Suggestions", items: intents)) }
        sections.append(ResultSection(title: answers.isEmpty && intents.isEmpty ? nil : "Results", items: matches))
        sections += extra
        let fallbacks = self.fallbacks(query, definedWord: definedWord, hasMatches: !matches.isEmpty)
        sections.append(ResultSection(title: "Use “\(query.count > 30 ? query.prefix(30) + "…" : query)” with…", items: fallbacks))

        // Files, from the index: first when asked for, else before the fallbacks.
        if let (wanted, hits) = files {
            let section = ResultSection(title: "Files", items: hits.map(Items.file) + [
                Items.more("Search files for “\(wanted.text)”", symbol: "doc.text.magnifyingglass") { .push(FilesScreen(query: wanted.text)) }])
            sections.insert(section, at: wanted.first ? 0 : sections.count - 1)
        }
        return sections
    }

    /// Matches by name, best first, at most a screenful and a half.
    private func rank(_ text: String) -> [Item] {
        let query = Fuzzy.Query(text)
        let memory = LauncherMemory.shared
        let typed = text.trimmed.folded
        var scored: [(Entry, Double)] = []
        for entry in all {
            var score = 0.0
            for name in entry.names {
                let s = Fuzzy.score(query, name)
                if s > score { score = s }
                if score >= 1 { break }
            }
            if score < 0.8 {
                for name in entry.keywords { score = max(score, Fuzzy.score(query, name) * 0.8) }
            }
            if let alias = memory.alias(entry.id)?.folded {
                if alias == typed { score = max(score, 2) } else if alias.hasPrefix(typed) { score = max(score, 1.1) }
            }
            guard score > 0 else { continue }
            // What you pick decides between close matches; it never lifts a
            // poor match over an exact one.
            let lift = memory.boost(entry.id, typed: typed)
            score = score >= 1 ? score + lift * 0.2 : min(score + lift * 0.45, 0.99)
            scored.append((entry, score))
        }
        scored.sort { $0.1 > $1.1 }
        return scored.prefix(14).map { $0.0.make() }
    }

    private func fallbacks(_ query: String, definedWord: String?, hasMatches: Bool) -> [Item] {
        var items: [Item] = []
        let engine = SearchEngine.current
        items.append(Item(id: "fallback:web", title: "Search \(engine.name) for “\(query)”", subtitle: "Web",
                          icon: .file(Items.Apps.browser), actions: [LauncherAction("Search", symbol: "globe") {
            NSWorkspace.shared.open(engine.url(query))
            return .close
        }], learns: false))
        if Pref.dictionary.value, definedWord == nil, Self.isWord(query), case let entry?? = Definitions.known(query) {
            items.insert(Item(id: "fallback:define", title: "Define “\(entry.word)”", subtitle: entry.summary, icon: .file(Items.Apps.dictionary),
                              actions: [LauncherAction("Show Definition", symbol: "character.book.closed") {
                .push(DefinitionScreen(word: query)) }], learns: false), at: hasMatches ? 1 : 0)
        }
        if Pref.files.value {
            items.append(Item(id: "fallback:files", title: "Search Files for “\(query)”", subtitle: "Files",
                              icon: .file(Items.Apps.finder), actions: [LauncherAction("Search Files", symbol: "doc.text.magnifyingglass") {
                .push(FilesScreen(query: query)) }], learns: false))
        }
        return items
    }

    /// Favorites, then what you use most.
    private func empty() -> [ResultSection] {
        let memory = LauncherMemory.shared
        let byID = Dictionary(all.map { ($0.id, $0) }) { first, _ in first }
        var favorites: [Item] = []
        for (index, id) in memory.state.favorites.enumerated() {
            guard let entry = byID[id] else { continue }
            var item = entry.make()
            if index < 9 { item.accessory = "⌘\(index + 1)" }
            favorites.append(item)
        }
        var sections = [ResultSection(title: "Favorites", items: favorites)]
        if Pref.launcherShowRecent.value {
            let favored = Set(memory.state.favorites)
            let recent = memory.mostUsed(12).filter { !favored.contains($0) }.compactMap { byID[$0]?.make() }.prefix(6)
            sections.append(ResultSection(title: "Suggestions", items: Array(recent)))
        }
        return sections
    }
}

/// What a typed phrase is asking for, beyond names.
enum Intents {
    /// The rest of the text after a prefix or before a suffix, if it has one.
    static func stripped(_ text: String, prefixes: [String], suffixes: [String]) -> String? {
        let lower = text.lowercased()
        for prefix in prefixes where lower.hasPrefix(prefix) { return String(text.dropFirst(prefix.count)).trimmed }
        for suffix in suffixes where lower.hasSuffix(suffix) { return String(text.dropLast(suffix.count)).trimmed }
        return nil
    }

    /// "awake", "awake 2h", "keep awake for 30 min", "caffeinate until 5pm",
    /// "awake off".
    static func keepAwake(_ text: String) -> Item? {
        let starts = ["keep awake", "keep mac awake", "stay awake", "awake", "caffeinate", "caffeine", "no sleep", "dont sleep",
                      "don't sleep", "prevent sleep", "coffee", "insomnia", "amphetamine"]
        guard let start = starts.first(where: { text == $0 || text.hasPrefix($0 + " ") }) else { return nil }
        var rest = String(text.dropFirst(start.count)).trimmed
        let keep = KeepAwake.shared
        if ["off", "stop", "end", "cancel", "no", "disable"].contains(rest) {
            return Item(id: "intent:awake.off", title: "Stop Keeping Awake", subtitle: keep.isOn ? keep.status : "Not keeping awake now",
                        icon: .tile("moon.zzz.fill", .systemIndigo), actions: [LauncherAction("Stop", symbol: "moon.zzz") {
                keep.stop()
                return .close
            }], learns: false)
        }
        for word in ["for ", "during "] where rest.hasPrefix(word) { rest = String(rest.dropFirst(word.count)) }
        var end: Date?
        var untilTime = false
        if rest.hasPrefix("until ") || rest.hasPrefix("till ") || rest.hasPrefix("til ") {
            let time = rest.split(separator: " ", maxSplits: 1).dropFirst().joined()
            guard var date = DateMath.parseDate(time) else { return nil }
            if date < Date() { date = Calendar.current.date(byAdding: .day, value: 1, to: date) ?? date }
            end = date
            untilTime = true
        } else if !rest.isEmpty {
            // "2h", "30 min", "1.5 hours", or a bare number of minutes.
            if let minutes = Double(rest) {
                end = Date().addingTimeInterval(minutes * 60)
            } else if let span = DateMath.duration(rest), let date = Calendar.current.date(byAdding: span, to: Date()) {
                end = date
            } else {
                return nil
            }
        }
        let title = untilTime ? "Keep awake until \(end!.formatted(date: Calendar.current.isDateInToday(end!) ? .omitted : .abbreviated, time: .shortened))"
            : KeepAwake.describe(end).replacingOccurrences(of: "Keeping", with: "Keep")
        return Item(id: "intent:awake", title: title,
                    subtitle: keep.isOn ? "Keep Awake · now \(keep.status.lowercased())" : "Keep Awake · stops the Mac from sleeping",
                    icon: .tile("cup.and.saucer.fill", .systemBrown), actions: [LauncherAction("Keep Awake", symbol: "cup.and.saucer") {
            keep.start(until: end)
            return .close
        }], learns: false)
    }

    /// "quit safari", "kill zoom", "restart finder", "hide slack",
    /// "uninstall spotify", "reveal xcode".
    static func appVerbs(_ text: String, apps: [AppCatalog.App]) -> [Item] {
        let lower = text.lowercased()
        let verbs: [(String, String)] = [
            ("force quit ", "forceQuit"), ("force kill ", "forceQuit"), ("kill ", "forceQuit"), ("quit ", "quit"), ("close ", "quit"),
            ("exit ", "quit"), ("restart ", "restart"), ("relaunch ", "restart"), ("reopen ", "restart"), ("hide ", "hide"),
            ("uninstall ", "uninstall"), ("remove ", "uninstall"), ("delete ", "uninstall"), ("reveal ", "reveal"),
            ("show ", "reveal"), ("where is ", "reveal"),
        ]
        guard let (verb, kind) = verbs.first(where: { lower.hasPrefix($0.0) }) else { return [] }
        let name = String(text.dropFirst(verb.count)).trimmed
        guard !name.isEmpty else {
            if kind == "uninstall", Pref.uninstaller.value {
                return [Items.note("Type the app to uninstall", symbol: "trash")]
            }
            return []
        }
        if kind == "uninstall", !Pref.uninstaller.value { return [] }
        let query = Fuzzy.Query(name)
        let candidates = apps.filter { kind == "uninstall" || kind == "reveal" || RunningApps.isRunning($0.path) }
        let scored = candidates.map { app in (app, app.names.map { Fuzzy.score(query, $0) }.max() ?? 0) }
            .filter { $0.1 >= 0.5 }.sorted { $0.1 > $1.1 }.prefix(3)
        return scored.compactMap { app, _ in Items.appVerb(kind, app) }
    }

    /// A web address or a bare domain: "github.com", "https://x.com/y".
    static func url(_ text: String) -> Item? {
        guard !text.contains(" "), text.count >= 4 else { return nil }
        var candidate = text
        let hasScheme = text.contains("://")
        if !hasScheme {
            // A domain has a dot and a known-looking ending.
            guard let dot = text.lastIndex(of: "."), text.distance(from: dot, to: text.endIndex) >= 3,
                  case let ending = text[text.index(after: dot)...].prefix(while: { $0 != "/" }).lowercased(),
                  ending.allSatisfy(\.isLetter), !text.hasPrefix("."), !text.hasPrefix("/"), !text.hasPrefix("~") else { return nil }
            // "readme.md", "main.swift": a file's name, unless it has a path
            // or ends like a site people visit ("claude.ai", "x.app").
            if !text.contains("/"), !["ai", "app", "au", "it"].contains(ending),
               UTType(filenameExtension: ending)?.isDynamic == false { return nil }
            candidate = "https://" + text
        }
        guard let url = URL(string: candidate), let host = url.host, host.contains(".") || host == "localhost" else { return nil }
        return Item(id: "intent:url", title: "Open \(text)", subtitle: "Website · " + url.absoluteString, icon: .file(Items.Apps.browser),
                    actions: [
                        LauncherAction("Open in Browser", symbol: "safari") { NSWorkspace.shared.open(url); return .close },
                        LauncherAction("Copy Link", symbol: "link", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(url.absoluteString); return .close },
                    ], learns: false)
    }

    /// The contents of the folder being typed: "~/Downloads/inv".
    static func paths(_ text: String) -> [Item] {
        let expanded = text.expandingTilde
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        let folder: String, prefix: String
        if text.hasSuffix("/") || (fm.fileExists(atPath: expanded, isDirectory: &isDirectory) && isDirectory.boolValue && text == "~") {
            folder = expanded
            prefix = ""
        } else {
            folder = (expanded as NSString).deletingLastPathComponent
            prefix = (expanded as NSString).lastPathComponent.folded
        }
        guard let names = try? fm.contentsOfDirectory(atPath: folder) else { return [] }
        let matches = names.filter { !$0.hasPrefix(".") && (prefix.isEmpty || $0.folded.hasPrefix(prefix)) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }.prefix(12)
        return matches.map { name in
            let path = (folder as NSString).appendingPathComponent(name)
            var item = Items.file(FileIndex.Hit(path: path, isDirectory: false, score: 0, modified: nil))
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue, !NSWorkspace.shared.isFilePackage(atPath: path) {
                let typed = path.abbreviatingTilde + "/"
                item.actions.insert(LauncherAction("Open Folder", symbol: "folder") { NSWorkspace.shared.open(URL(fileURLWithPath: path)); return .close }, at: 0)
                item.actions.append(LauncherAction("Go Into", symbol: "arrow.right", key: Shortcut(key: UInt16(kVK_Tab), [])) { .query(typed) })
                item.accessory = "⇥"
            }
            return item
        }
    }
}

/// Where "Search the web" goes.
enum SearchEngine: String, CaseIterable {
    case google, duckduckgo, kagi, bing, perplexity

    static var current: SearchEngine { SearchEngine(rawValue: Pref.launcherSearchEngine.value) ?? .google }

    var name: String {
        switch self {
        case .google: return "Google"
        case .duckduckgo: return "DuckDuckGo"
        case .kagi: return "Kagi"
        case .bing: return "Bing"
        case .perplexity: return "Perplexity"
        }
    }

    /// The search's address, the query as one form value: "c++ & co"
    /// reaches the engine as typed, `+` and `&` included.
    func url(_ query: String) -> URL {
        let base = switch self {
        case .google: "https://www.google.com/search"
        case .duckduckgo: "https://duckduckgo.com/"
        case .kagi: "https://kagi.com/search"
        case .bing: "https://www.bing.com/search"
        case .perplexity: "https://www.perplexity.ai/search"
        }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#")
        return URL(string: base + "?q=" + (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query))!
    }
}
