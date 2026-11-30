import AppKit
import Carbon.HIToolbox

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
    let layout = ScreenLayout.list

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

    private var entries: [Entry] = []
    private var fileSearch: DispatchWorkItem?
    private let fileQueue = DispatchQueue(label: "launcher files", qos: .userInitiated)

    /// Gathers what can be found: the apps are scanned in the background,
    /// the rest is cheap.
    func prepare() {
        var entries: [Entry] = []
        let memory = LauncherMemory.shared
        for app in AppCatalog.shared.apps where !memory.isHidden(app.id) {
            entries.append(Entry(id: app.id, names: app.names) { Items.app(app) })
        }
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

    func dismissed() { fileSearch?.cancel() }

    // MARK: Results

    func results(for raw: String, later: @escaping ([ResultSection]) -> Void) -> [ResultSection] {
        fileSearch?.cancel()
        let query = raw.trimmed
        guard !query.isEmpty else { return empty() }
        if entries.isEmpty { prepare() }

        var answers: [Item] = []
        var intents: [Item] = []
        var extra: [ResultSection] = []
        let lower = query.lowercased()

        // Answers worked out from the text.
        if Pref.bool(Pref.calculator), let result = Calculator.evaluate(query) { answers.append(Items.calculation(result)) }
        if let color = ColorValue.parse(query) { answers.append(Items.color(color)) }
        var definedWord: String?
        if Pref.bool(Pref.dictionary), let word = Definitions.intent(query) {
            definedWord = word
            if let entry = Definitions.lookup(word) {
                answers.append(Items.definition(entry))
            } else {
                intents += Definitions.suggestions(for: word).compactMap { Definitions.lookup($0) }.map(Items.definition)
                if intents.isEmpty {
                    intents.append(Items.note("No definition for “\(word)”", symbol: "character.book.closed"))
                }
            }
        }
        if let awake = Intents.keepAwake(lower) { intents.append(awake) }
        intents += Intents.appVerbs(query, apps: AppCatalog.shared.apps)
        if let url = Intents.url(query) { intents.append(url) }
        if query.hasPrefix("/") || query.hasPrefix("~") { intents += Intents.paths(query) }

        // Emoji and clipboard by asking: ":smile", "emoji heart", "clip invoice".
        if Pref.bool(Pref.emoji), let words = Intents.stripped(query, prefixes: [":", "emoji ", "emojis "], suffixes: [" emoji"]),
           !words.isEmpty {
            let found = EmojiCatalog.search(words, limit: 8).map(Items.emoji)
            if !found.isEmpty {
                extra.append(ResultSection(title: "Emoji", items: found + [Items.more("All emoji for “\(words)”", symbol: "face.smiling") {
                    .push(EmojiScreen(query: words)) }]))
            }
        }
        if Pref.bool(Pref.clipboard),
           let words = Intents.stripped(query, prefixes: ["clip ", "clipboard ", "copied ", "pasteboard ", "paste "], suffixes: []) {
            let found = ClipboardHistory.shared.search(words).prefix(6).map(Items.clip)
            extra.append(ResultSection(title: "Clipboard", items: found + [Items.more("Search clipboard for “\(words)”", symbol: "doc.on.clipboard") {
                .push(ClipboardScreen(query: words)) }]))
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

        // Files arrive a moment later, from the index, off the main thread.
        let filesWanted = Pref.bool(Pref.files) && Pref.bool(Pref.filesInLauncher)
        if let files = Intents.stripped(query, prefixes: ["file ", "files ", "find ", "folder "], suffixes: []), !files.isEmpty, Pref.bool(Pref.files) {
            searchFiles(files, limit: 12, before: sections, title: "Files", later: later, insertAt: 0)
        } else if filesWanted, query.count >= 3, answers.isEmpty, !query.hasPrefix("/"), !query.hasPrefix("~") {
            searchFiles(query, limit: 5, before: sections, title: "Files", later: later, insertAt: nil)
        }
        return sections
    }

    private func searchFiles(_ text: String, limit: Int, before sections: [ResultSection], title: String,
                             later: @escaping ([ResultSection]) -> Void, insertAt: Int?) {
        guard case .ready = FileIndex.shared.state else { return }
        var work: DispatchWorkItem!
        work = DispatchWorkItem {
            // In the launcher only strong matches, and no apps: they are above.
            let hits = FileIndex.shared.search(text, limit: limit + 4, strong: insertAt == nil) { work.isCancelled }
                .filter { insertAt != nil || !$0.path.hasSuffix(".app") }.prefix(limit)
            guard !work.isCancelled, !hits.isEmpty else { return }
            DispatchQueue.main.async {
                guard !work.isCancelled else { return }
                var sections = sections
                let items = Array(hits).map(Items.file) + [Items.more("Search files for “\(text)”", symbol: "doc.text.magnifyingglass") {
                    .push(FilesScreen(query: text)) }]
                let section = ResultSection(title: title, items: items)
                // Before the fallbacks, or first when asked for.
                if let insertAt { sections.insert(section, at: insertAt) } else { sections.insert(section, at: max(0, sections.count - 1)) }
                later(sections)
            }
        }
        fileSearch = work
        // A short pause first: typing fast should not search every letter.
        fileQueue.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    /// Matches by name, best first, at most a screenful and a half.
    private func rank(_ text: String) -> [Item] {
        let query = Fuzzy.Query(text)
        let memory = LauncherMemory.shared
        let typed = text.trimmed.folded
        var scored: [(Entry, Double)] = []
        for entry in entries {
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
            // poor match over an exact one. Below an exact name the lift
            // closes part of the gap to it, more the more it was picked,
            // so two well-learned matches still keep their order instead
            // of meeting at the same ceiling.
            let lift = memory.boost(entry.id, query: text)
            score = score >= 1 ? score + lift * 0.2 : score + (0.99 - score) * lift / (lift + 0.3)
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
        let words = query.split(separator: " ")
        if Pref.bool(Pref.dictionary), definedWord == nil, words.count == 1, query.count >= 3, query.allSatisfy(\.isLetter),
           let entry = Definitions.lookup(query) {
            items.insert(Item(id: "fallback:define", title: "Define “\(entry.word)”", subtitle: entry.summary, icon: .file(Items.Apps.dictionary),
                              actions: [LauncherAction("Show Definition", symbol: "character.book.closed") {
                .push(DefinitionScreen(word: query)) }], learns: false), at: hasMatches ? 1 : 0)
        }
        if Pref.bool(Pref.files) {
            items.append(Item(id: "fallback:files", title: "Search Files for “\(query)”", subtitle: "Files",
                              icon: .file(Items.Apps.finder), actions: [LauncherAction("Search Files", symbol: "doc.text.magnifyingglass") {
                .push(FilesScreen(query: query)) }], learns: false))
        }
        return items
    }

    /// Favorites, then what you use most.
    private func empty() -> [ResultSection] {
        if entries.isEmpty { prepare() }
        let memory = LauncherMemory.shared
        let byID = Dictionary(entries.map { ($0.id, $0) }) { first, _ in first }
        var favorites: [Item] = []
        for (index, id) in memory.state.favorites.enumerated() {
            guard let entry = byID[id] else { continue }
            var item = entry.make()
            if index < 9 { item.accessory = "⌘\(index + 1)" }
            favorites.append(item)
        }
        var sections = [ResultSection(title: "Favorites", items: favorites)]
        if Pref.bool(Pref.launcherShowRecent) {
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
            // Any moment the calculator reads: "5pm", "3pm tokyo",
            // "tomorrow 9am", "christmas", "noon + 90 min".
            let time = rest.split(separator: " ", maxSplits: 1).dropFirst().joined()
            guard var date = Calculator.moment(time) else { return nil }
            if date < Date() { date = Calendar.current.date(byAdding: .day, value: 1, to: date) ?? date }
            end = date
            untilTime = true
        } else if !rest.isEmpty {
            // "2h", "1h 30m", "90 min", "an hour", or a bare number of minutes.
            if let minutes = Double(rest) {
                end = Date().addingTimeInterval(minutes * 60)
            } else if let seconds = Calculator.span(rest), seconds > 0 {
                end = Date().addingTimeInterval(seconds)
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
    /// "uninstall spotify", "reveal xcode". Quitting, hiding and restarting
    /// take several apps at once ("quit slack, zoom and discord") or all of
    /// them ("quit all", "quit everything except safari", "hide others").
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
            if kind == "uninstall", Pref.bool(Pref.uninstaller) {
                return [Items.note("Type the app to uninstall", symbol: "trash")]
            }
            return []
        }
        if kind == "uninstall", !Pref.bool(Pref.uninstaller) { return [] }
        let running = kind != "uninstall" && kind != "reveal"
        let candidates = apps.filter { !running || RunningApps.isRunning($0.path) }
        func matches(_ name: String) -> [(AppCatalog.App, Double)] {
            let query = Fuzzy.Query(name)
            return candidates.map { app in (app, app.names.map { Fuzzy.score(query, $0) }.max() ?? 0) }
                .filter { $0.1 >= 0.5 }.sorted { $0.1 > $1.1 }
        }
        let single = matches(name).prefix(3)
        guard running else { return single.compactMap { app, _ in Items.appVerb(kind, app) } }

        // "all", "everything", "others", and what to leave: "all except safari".
        if let found = name.wholeMatch(of: /(?i)(?:all(?: apps)?|everything|every app|(?:the )?others|other apps)(?:\s+(?:except|but|apart from|other than|besides)\s+(.+))?/) {
            var kept = Set(found.1.map { list(String($0)).compactMap { matches($0).first?.0.path } } ?? [])
            // "Others" are the apps other than the one in front.
            if name.lowercased().contains("other"), let front = NSWorkspace.shared.frontmostApplication?.bundleURL?.path { kept.insert(front) }
            let targets = candidates.filter { app in
                guard let process = RunningApps.app(at: app.path), process.activationPolicy == .regular,
                      process.processIdentifier != ProcessInfo.processInfo.processIdentifier, !kept.contains(app.path) else { return false }
                // Finder only hides; it is not quit.
                return kind == "hide" || app.bundleID != "com.apple.finder"
            }
            guard !targets.isEmpty, let item = Items.appVerb(kind, targets) else { return [] }
            return [item] + single.compactMap { app, _ in Items.appVerb(kind, app) }
        }

        // A list: "safari, slack and zoom". A name that is itself a good
        // match ("Pages & Numbers") stays one app.
        let names = list(name)
        if names.count > 1, (single.first?.1 ?? 0) < 0.9 {
            var targets: [AppCatalog.App] = []
            for part in names {
                guard let app = matches(part).first?.0 else { continue }
                if !targets.contains(where: { $0.path == app.path }) { targets.append(app) }
            }
            if targets.count > 1, let item = Items.appVerb(kind, targets) { return [item] }
        }
        return single.compactMap { app, _ in Items.appVerb(kind, app) }
    }

    /// "safari, slack and zoom" → ["safari", "slack", "zoom"].
    private static func list(_ text: String) -> [String] {
        text.split(separator: /\s*(?:,|&|\+|\band\b)\s*/).map { String($0).trimmed }.filter { !$0.isEmpty }
    }

    /// A web address or a bare domain: "github.com", "https://x.com/y".
    static func url(_ text: String) -> Item? {
        guard !text.contains(" "), text.count >= 4 else { return nil }
        var candidate = text
        let hasScheme = text.contains("://")
        if !hasScheme {
            // A domain has a dot and a known-looking ending.
            guard let dot = text.lastIndex(of: "."), text.distance(from: dot, to: text.endIndex) >= 3,
                  text[text.index(after: dot)...].prefix(while: { $0 != "/" }).allSatisfy(\.isLetter),
                  !text.hasPrefix("."), !text.hasPrefix("/"), !text.hasPrefix("~") else { return nil }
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

    static var current: SearchEngine { SearchEngine(rawValue: Pref.string(Pref.launcherSearchEngine)) ?? .google }

    var name: String {
        switch self {
        case .google: return "Google"
        case .duckduckgo: return "DuckDuckGo"
        case .kagi: return "Kagi"
        case .bing: return "Bing"
        case .perplexity: return "Perplexity"
        }
    }

    func url(_ query: String) -> URL {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)?.replacingOccurrences(of: "&", with: "%26") ?? query
        switch self {
        case .google: return URL(string: "https://www.google.com/search?q=\(q)")!
        case .duckduckgo: return URL(string: "https://duckduckgo.com/?q=\(q)")!
        case .kagi: return URL(string: "https://kagi.com/search?q=\(q)")!
        case .bing: return URL(string: "https://www.bing.com/search?q=\(q)")!
        case .perplexity: return URL(string: "https://www.perplexity.ai/search?q=\(q)")!
        }
    }
}
