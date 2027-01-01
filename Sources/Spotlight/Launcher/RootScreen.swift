import AppKit
import AzaSystem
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

    /// Everything findable by name, with the apps as the catalog had them.
    private var entries: [Entry] = []
    private var catalogGeneration = -1

    /// Gathers what can be found: cheap, and done each time the launcher
    /// opens, since what is available changes with the settings, and again
    /// when the catalog changes, so apps it finds while the launcher is open
    /// (just after login) show.
    func prepare() {
        var entries: [Entry] = []
        let memory = LauncherMemory.shared
        catalogGeneration = AppCatalog.shared.generation
        for app in AppCatalog.shared.apps where !memory.isHidden(app.id) {
            entries.append(Entry(id: app.id, names: app.names) { Items.app(app) })
        }
        for pane in SettingsPanes.all where !memory.isHidden(pane.item) {
            entries.append(Entry(id: pane.item, names: [pane.name, Fuzzy.Name("Settings " + pane.name.text)]) { Items.pane(pane) })
        }
        // Settings by name; shortcuts stay in Settings, where they belong,
        // and on each command (⇧⌘K).
        for entry in Settings.all where !memory.isHidden("setting:" + entry.id) {
            let setting = entry.make()
            if case .shortcut = setting.handle { continue }
            entries.append(Entry(id: "setting:" + entry.id, names: [Fuzzy.Name(setting.name)],
                                 keywords: ([entry.section.rawValue + " " + setting.name] + setting.searchWords).map(Fuzzy.Name.init)) {
                Settings.item(entry, inSearch: true)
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
        if Pref.snippets.value {
            for snippet in Snippets.shared.all {
                entries.append(Entry(id: "snippet:" + snippet.id.uuidString, names: [snippet.name, snippet.keyword].filter { !$0.isEmpty }.map(Fuzzy.Name.init)) { Snippets.item(snippet) })
            }
        }
        self.entries = entries
    }

    /// The entries, made again if the catalog changed since.
    private var all: [Entry] {
        // Read for observation: a scan that finds apps searches again.
        _ = AppCatalog.shared.apps
        if catalogGeneration != AppCatalog.shared.generation { prepare() }
        return entries
    }

    // MARK: Results

    func results(for raw: String, filter: String?) -> [ResultSection] { sections(raw.trimmed) }

    /// What takes longer: definitions (the Mac's dictionaries), files (the index) and clips, off the main thread; then everything again.
    func later(for raw: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
        let query = raw.trimmed
        let words = Pref.dictionary.value ? [Definitions.intent(query) ?? (Self.isWord(query) ? query : nil)].compactMap { $0 } : []
        let files = filesWanted(Self.name(query))
        let clips = Pref.clipboard.value ? Intents.stripped(query, prefixes: Self.clipPrefixes, suffixes: []) : nil
        let unknown = words.filter { Definitions.known($0) == nil }
        let faces = Pref.emoji.value ? Intents.stripped(query, prefixes: [":", "emoji ", "emojis "], suffixes: [" emoji"]).flatMap(\.nonEmpty) : nil
        if let wish = Pref.translate.value ? Translator.wish(query) : nil {
            // What is known shows at once. After "spanish for" each letter would be a sentence of its own.
            if Translator.known(wish) == nil, !query.lowercased().hasSuffix(Translator.name(wish.to).lowercased()) { try? await Task.sleep(for: .milliseconds(128)) }
            guard !Task.isCancelled else { return nil }
            let made = await Translator.answer(wish)
            guard !Task.isCancelled else { return nil }
            translated = (wish, made)
            return sections(query)
        }
        if Pref.translate.value { Translator.guess(raw) }
        if Pref.agenda.value, let plan = Appointment.read(query), plan.isPlain, clashes?.plan != plan {
            let titles = await Agenda.shared.clashes(plan)
            guard !Task.isCancelled else { return nil }
            clashes = (plan, titles)
        }
        // Two words or more may be a thing half remembered: what it's about is looked for, after what goes by name. One word may
        // be what a picture shows, if it is a word: the beginning of one says nothing to the model.
        let isOne = !query.contains(" ") && Self.isWord(query)
        let isIdea = Pref.recall.value && (isOne || words.isEmpty && query.count > 5 && query.contains(" ")) && !query.hasPrefix("/") && !query.hasPrefix("~") && clips == nil && faces == nil && SpeechModels.shared[Embedder.model] == .there
        guard isIdea || clashes?.titles.isEmpty == false || !unknown.isEmpty || files != nil || clips != nil || faces != nil else { return nil }
        async let emoji = faces == nil ? nil : EmojiCatalog.search(faces!, limit: 8)
        async let defined: Void = Definitions.look(up: unknown, suggesting: Definitions.intent(query))
        async let found = clips == nil ? nil : ClipboardHistory.shared.search(clips!)
        // Names again only where there was no time for them at once, or to have those on servers and inside Linux machines too.
        async let named = files == nil ? [] : FileIndex.shared.find(files!.text, limit: files!.isFolder ? Self.most * 16 : Self.most)
        // What files say, by the very words: of what was asked for, or beside the names where three letters say enough.
        async let said = files == nil || query.count < 4 ? [] : FileIndex.shared.findText(files!.text, limit: 8)
        _ = await defined
        let clipped = await found, smiles = await emoji, hits = await named
        guard !Task.isCancelled else { return nil }
        func whole(_ lines: [FileIndex.Line], _ related: [Item]) -> [ResultSection] {
            let paths = Set(hits.map(\.path)), some = lines.filter { !paths.contains($0.path) }.prefix(files?.first == true ? 8 : 3)
            return sections(query, related: related, files: files == nil ? nil : hits, lines: some.map { Items.line($0, typed: files!.text) }, clips: clipped.map { (clips!, $0) }, emoji: smiles.map { (faces!, $0) })
        }
        let first = whole([], [])
        // A sum or an event is an answer already.
        if files?.first != true, first.first?.items.first?.rich != nil { return first }
        partly(first)
        let lines = await said
        guard !Task.isCancelled else { return nil }
        guard isIdea, !isOne || !Pref.dictionary.value || Definitions.known(query).flatMap(\.self) != nil else { return whole(lines, []) }
        if !lines.isEmpty { partly(whole(lines, [])) }
        guard (try? await Task.sleep(for: .milliseconds(64))) != nil else { return nil }
        let shown = Set(hits.map(\.path) + lines.map(\.path))
        let related = await Everything.find(query, in: isOne ? [.picture, .shot] : Set(Recall.Source.allCases), limit: 4, sure: true, but: shown)
        return Task.isCancelled ? nil : whole(lines, related)
    }

    /// How many files are looked at for the first screen, and how many are shown there.
    private static let most = 16, few = 8

    /// Files asked for and definitions go first, and anything found goes before the ways to search elsewhere.
    func isSettled(for raw: String, _ results: [ResultSection]) -> Bool {
        let query = raw.trimmed
        if Pref.dictionary.value, let word = Definitions.intent(query), Definitions.known(word) == nil { return false }
        if Pref.translate.value, let wish = Translator.wish(query) { return Translator.known(wish) != nil }
        if isPartial { return false }
        return results.lazy.flatMap(\.items).first.map { !$0.id.hasPrefix("fallback:") } ?? false
    }

    /// There was no time for the files' names: they come a moment later, and one of them may be first.
    private var isPartial = false

    /// What the last event read would be at the same time as.
    private var clashes: (plan: Appointment, titles: [String])?

    /// The last thing translated, also where it couldn't be.
    private var translated: (wish: Translator.Wish, answer: Translator.Answer)?

    private static let clipPrefixes = ["clip ", "clipboard ", "copied ", "pasteboard ", "paste "]

    /// One word, worth looking up: "serendipity" gets a definition among the
    /// ways to use it.
    private static func isWord(_ query: String) -> Bool {
        query.count >= 3 && query.allSatisfy(\.isLetter)
    }

    /// The files to look for: asked for ("file readme", first), or for a
    /// plain search that is not a path, a few, shown unless there is an
    /// answer.
    private func filesWanted(_ query: String) -> (text: String, first: Bool, isFolder: Bool)? {
        guard Pref.files.value, FileIndex.shared.isSearchable else { return nil }
        if let files = Intents.stripped(query, prefixes: ["file ", "files ", "find ", "folder "], suffixes: []), !files.isEmpty {
            return (files, true, query.lowercased().hasPrefix("folder "))
        }
        guard Pref.filesInLauncher.value, query.count > 1, !query.hasPrefix("/"), !query.hasPrefix("~") else { return nil }
        return (query, false, false)
    }

    /// "open x" and "launch x" mean x.
    private static func name(_ query: String) -> String {
        let lower = query.lowercased()
        return ["open ", "launch ", "start ", "run ", "go to "].first { lower.hasPrefix($0) && lower.count > $0.count }.map { String(query.dropFirst($0.count)) } ?? query
    }

    /// `files`: the names found a moment later; without them they are looked up now.
    private func sections(_ query: String, related: [Item] = [], files: [FileIndex.Hit]? = nil, lines: [Item] = [],
                          clips: (String, [ClipboardHistory.Clip])? = nil,
                          emoji: (String, [EmojiCatalog.Emoji])? = nil) -> [ResultSection] {
        guard !query.isEmpty else { return empty() }
        var answers: [Item] = []
        var intents: [Item] = []
        var extra: [ResultSection] = []
        let lower = query.lowercased()

        // Answers worked out from the text.
        if Pref.calculator.value, let result = Calculator.evaluate(query) { answers.append(Items.calculation(result)) }
        if let color = ColorValue.parse(query) { answers.append(Items.color(color)) }
        if Pref.translate.value, let wish = Translator.wish(query) {
            answers.append(Items.translation(wish, Translator.known(wish) ?? (translated?.wish == wish ? translated?.answer : nil)))
        } else if Pref.translate.value, Translator.lacksLanguage(query) {
            intents.append(Items.note("Add a language, such as “to Spanish”", symbol: "character.bubble"))
        }
        var definedWord: String?
        if Pref.dictionary.value, let word = Definitions.intent(query) {
            definedWord = word
            // Looked up off the main thread: known once `later` has.
            if case let entry?? = Definitions.known(word) {
                answers.append(Items.definition(entry))
            } else if let close = Definitions.suggestions(for: word) {
                intents += close.compactMap { Definitions.known($0) ?? nil }.map { Items.definition($0, close: true) }
                if intents.isEmpty { intents.append(Items.note("No definition for “\(word)”", symbol: "character.book.closed")) }
            }
        }
        // A sum, a time zone or a translation is what it says first; else it may be something to do.
        let plan = Pref.agenda.value && answers.isEmpty && Intents.keepAwake(lower) == nil ? Appointment.read(query) : nil
        if let plan, plan.isPlain { answers.append(Items.appointment(plan, clashes: clashes?.plan == plan ? clashes!.titles : [])) }
        if let awake = Intents.keepAwake(lower) { intents.append(awake) }
        intents += Intents.appVerbs(query, apps: AppCatalog.shared.apps)
        if let url = Intents.url(query) { intents.append(url) }
        if query.hasPrefix("/") || query.hasPrefix("~") { intents += Intents.paths(query) }

        // Emoji and clipboard by asking: ":smile", "emoji heart", "clip invoice".
        if let (words, emoji) = emoji {
            let found = emoji.map(Items.emoji)
            if !found.isEmpty {
                extra.append(ResultSection(title: "Emoji", items: found + [Items.more("All emoji for “\(words)”", symbol: "face.smiling") {
                    .push(EmojiScreen(query: words)) }]))
            }
        }
        if let (words, found) = clips {
            extra.append(ResultSection(title: "Clipboard", items: found.prefix(6).map(Items.clip) + [
                Items.more("Search clipboard for “\(words)”", symbol: "doc.on.clipboard") { .push(ClipboardScreen(query: words)) }]))
        }

        // Everything by name. Asked for files, nothing else is meant; else all that goes by a name is in one list, the likeliest first.
        let nameQuery = Self.name(query), wanted = filesWanted(nameQuery), isAsked = wanted?.first == true
        var named: [FileIndex.Hit] = []
        isPartial = false
        if let wanted, isAsked || answers.isEmpty {
            let found = files ?? FileIndex.shared.findNow(wanted.text, limit: wanted.isFolder ? Self.most * 16 : Self.most)
            isPartial = found == nil
            named = found ?? []
            if wanted.isFolder { named = named.filter(\.isDirectory) }
        }
        let matches = isAsked ? [] : rank(nameQuery, named)

        var sections: [ResultSection] = []
        if let wanted, isAsked {
            sections.append(ResultSection(title: "Files", items: named.prefix(12).map { Items.file($0.path, modified: $0.modified) } + [
                Items.more("Search files for “\(wanted.text)”", symbol: "doc.text.magnifyingglass") { .push(FilesScreen(query: wanted.text)) }]))
        }
        if !answers.isEmpty { sections.append(ResultSection(title: nil, items: answers)) }
        if !intents.isEmpty { sections.append(ResultSection(title: answers.isEmpty ? nil : "Suggestions", items: intents)) }
        sections.append(ResultSection(title: answers.isEmpty && intents.isEmpty ? nil : "Results", items: matches))
        if Pref.menus.value, query.count > 1, let app = Menus.shared.app { sections.append(ResultSection(title: app.name + " menus", items: Menus.shared.find(query, limit: 4))) }
        sections += extra
        if !lines.isEmpty { sections.append(ResultSection(title: "Inside files", items: lines)) }
        if !related.isEmpty { sections.append(ResultSection(title: "Related", items: related)) }
        let fallbacks = self.fallbacks(query, definedWord: definedWord, hasMatches: sections.contains { !$0.items.isEmpty }, hasFiles: isAsked)
        // Only a day: more likely a search, but it can be added.
        if let plan, !plan.isPlain { sections.append(ResultSection(title: "Calendar", items: [Items.appointment(plan, clashes: [])])) }
        sections.append(ResultSection(title: "Use “\(query.count > 30 ? query.prefix(30) + "…" : query)” with…", items: fallbacks))

        return sections
    }

    /// Apps, settings, commands and files by name, best first, at most a screenful and a half.
    private func rank(_ text: String, _ files: [FileIndex.Hit]) -> [Item] {
        let query = Fuzzy.Query(text)
        let memory = LauncherMemory.shared
        let typed = text.trimmed.folded
        // What you pick decides between close matches; it never lifts a poor match over an exact one. Below an exact name
        // the lift closes part of the gap to it, more the more it was picked, so two well-learned matches still keep their
        // order instead of meeting at the same ceiling.
        func lifted(_ score: Double, _ id: String) -> Double {
            let lift = memory.boost(id, typed: typed)
            return score >= 1 ? score + lift * 0.2 : score + (0.99 - score) * lift / (lift + 0.3)
        }
        var scored: [(make: () -> Item, score: Double)] = []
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
            scored.append((entry.make, lifted(score, entry.id)))
        }
        // Files on the same scale; those picked for this before, too, if they are still there.
        var paths: [String: (score: Double, modified: Date?)] = [:]
        for hit in files where !hit.path.hasSuffix(".app") { paths[hit.path] = (Self.score(hit), hit.modified) }
        if !typed.isEmpty, filesWanted(text) != nil {
            for path in memory.picked(typed, kind: "file:") where paths[path] == nil && FileManager.default.fileExists(atPath: path) { paths[path] = (0.5, nil) }
        }
        let best = paths.map { (path: $0.key, modified: $0.value.modified, score: lifted($0.value.score, "file:" + $0.key)) }.sorted { ($0.score, $1.path) > ($1.score, $0.path) }.prefix(Self.few)
        for file in best { scored.append(({ Items.file(file.path, modified: file.modified) }, file.score)) }
        scored.sort { $0.score > $1.score }
        return scored.prefix(14).map { $0.make() }
    }

    /// Where a file stands among apps and commands: by how its name was found first, then by how likely it is the one meant.
    private static func score(_ hit: FileIndex.Hit) -> Double {
        let (least, room) = switch hit.match { case .whole: (0.92, 0.07); case .start: (0.76, 0.14); case .word: (0.64, 0.14); case .within: (0.42, 0.14); case .slip: (0.3, 0.14) }
        // A file opened now and then is at 0; most are far below.
        return least + room / (1 + exp(-hit.score / 2))
    }

    private func fallbacks(_ query: String, definedWord: String?, hasMatches: Bool, hasFiles: Bool) -> [Item] {
        var items: [Item] = []
        let engine = SearchEngine.current
        items.append(Item(id: "fallback:web", title: "Search \(engine.site.name) for “\(query)”", subtitle: "Web",
                          icon: .file(Items.Apps.browser), actions: [LauncherAction("Search", symbol: "globe") {
            NSWorkspace.shared.open(engine.url(query))
            return .close
        }, LauncherAction("Copy link", symbol: "link", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(engine.url(query).absoluteString); return .close }], learns: false))
        if Pref.dictionary.value, definedWord == nil, Self.isWord(query), case let entry?? = Definitions.known(query) {
            items.insert(Item(id: "fallback:define", title: "Define “\(entry.word)”", subtitle: entry.summary, icon: .file(Items.Apps.dictionary),
                              actions: [LauncherAction("Show definition", symbol: "character.book.closed") {
                .push(DefinitionScreen(word: query)) }], learns: false), at: hasMatches ? 1 : 0)
        }
        if Pref.files.value, !hasFiles {
            items.append(Item(id: "fallback:files", title: "Search files for “\(query)”", subtitle: "Files",
                              icon: .file(Items.Apps.finder), actions: [LauncherAction("Search files", symbol: "doc.text.magnifyingglass") {
                .push(FilesScreen(query: query)) }], learns: false))
        }
        if Pref.recall.value, query.count > 2 {
            items.insert(Item(id: "fallback:everything", title: "Search everything for “\(query)”", subtitle: "Files, clipboard, Rewind and dictation", icon: .tile("sparkle.magnifyingglass", .systemPurple), actions: [LauncherAction("Search everything", symbol: "sparkle.magnifyingglass") {
                .push(EverythingScreen(query: query)) }], learns: false), at: 1)
        } else if Pref.rewind.value, query.count > 2 {
            items.append(Item(id: "fallback:rewind", title: "Search Rewind for “\(query)”", subtitle: "Rewind", icon: .tile("arrow.counterclockwise", .systemIndigo), actions: [LauncherAction("Rewind", symbol: "arrow.counterclockwise") {
                .push(RewindScreen(query: query)) }], learns: false))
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
        var sections = [ResultSection(title: "Up next", items: Pref.agenda.value ? Upcoming.shared.next.map { [Items.coming($0, isNext: true)] } ?? [] : []), ResultSection(title: "Favourites", items: favorites)]
        if Pref.launcherShowRecent.value {
            let favored = Set(memory.state.favorites)
            let recent = memory.mostUsed(.max).lazy.filter { !favored.contains($0) }.compactMap { byID[$0]?.make() }.prefix(6)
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
            return Item(id: "intent:awake.off", title: "Stop keeping awake", subtitle: keep.isOn ? keep.status : "Already off",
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
                    subtitle: keep.isOn ? "Keep Awake · now \(keep.status.lowercased())" : "Keep Awake",
                    icon: .tile("cup.and.saucer.fill", .systemBrown), actions: [LauncherAction("Keep awake", symbol: "cup.and.saucer") {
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
            if kind == "uninstall", Pref.uninstaller.value {
                return [Items.note("Type an app’s name", symbol: "trash")]
            }
            return []
        }
        if kind == "uninstall", !Pref.uninstaller.value { return [] }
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
                        LauncherAction("Open in browser", symbol: "safari") { NSWorkspace.shared.open(url); return .close },
                        LauncherAction("Copy link", symbol: "link", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(url.absoluteString); return .close },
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
            var item = Items.file(path)
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue, !NSWorkspace.shared.isFilePackage(atPath: path) {
                let typed = path.abbreviatingTilde + "/"
                item.actions.insert(LauncherAction("Open folder", symbol: "folder") { Opener.open(URL(fileURLWithPath: path)); return .close }, at: 0)
                item.actions.append(LauncherAction("Go into", symbol: "arrow.right", key: Shortcut(key: UInt16(kVK_Tab), [])) { .query(typed) })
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

    /// Its name, and where its searches go.
    var site: (name: String, search: String) {
        switch self {
        case .google: ("Google", "https://www.google.com/search")
        case .duckduckgo: ("DuckDuckGo", "https://duckduckgo.com/")
        case .kagi: ("Kagi", "https://kagi.com/search")
        case .bing: ("Bing", "https://www.bing.com/search")
        case .perplexity: ("Perplexity", "https://www.perplexity.ai/search")
        }
    }

    /// The search's address, the query as one form value: "c++ & co"
    /// reaches the engine as typed, `+` and `&` included.
    func url(_ query: String) -> URL {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#")
        return URL(string: site.search + "?q=" + (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query))!
    }
}
