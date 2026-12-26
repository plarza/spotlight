import AppKit
import CoreServices
import Private
import Synchronization

/// Word definitions from the Mac's own dictionaries, looked up off the main thread and kept for the searches that
/// follow. The structure of each entry is read (`EntryReader`), not its text run together.
nonisolated enum Definitions {
    /// What the dictionaries say about a word: every entry, those of the first dictionary first.
    struct Page: Sendable, Hashable {
        let word: String
        let entries: [Entry]
        /// Every dictionary was asked, not only as far as the first that has the word.
        var isWhole = true

        /// The word's entries in the first dictionary that has it, without the phrases it is in: what a row shows.
        var first: [Entry] { entries.filter { $0.source == entries[0].source && $0.word.lowercased() == word.lowercased() } }

        /// The first sense in a line.
        var summary: String { entries.lazy.flatMap(\.groups).flatMap(\.senses).first { !$0.text.isEmpty }?.text ?? word }

        /// The whole of it as clean text, to copy.
        var plain: String { first.map(\.plain).joined(separator: "\n\n") }
    }

    struct Entry: Sendable, Hashable {
        var word = ""
        var pronunciation: String?
        /// The dictionary's name.
        var source = ""
        var groups: [Group] = []
        /// Phrases, origin, usage.
        var sections: [Section] = []
        var isEmpty: Bool { groups.allSatisfy(\.senses.isEmpty) }
    }

    /// The senses of one part of speech.
    struct Group: Sendable, Hashable {
        var part = ""
        /// "went, gone"; "mass noun".
        var note = ""
        var senses: [Sense] = []
    }

    struct Sense: Sendable, Hashable {
        var number = ""
        /// "formal", "Computing".
        var labels: [String] = []
        /// Which meaning of the word is translated: "maatila".
        var hint = ""
        /// The definition, the translations or the synonyms.
        var text = ""
        var examples: [Example] = []
        var senses: [Sense] = []
    }

    struct Example: Sendable, Hashable {
        var text = ""
        var translation = ""
    }

    struct Section: Sendable, Hashable { let title: String, text: String }

    /// The word a query is asking about: "define serendipity",
    /// "serendipity meaning", "what does serendipity mean", "def x".
    static func intent(_ query: String) -> String? {
        let q = query.trimmed.lowercased()
        guard !q.isEmpty else { return nil }
        let prefixes = [
            "define ", "definition of ", "definition ", "meaning of ", "what does ", "what is the meaning of ",
            "whats the meaning of ", "what's the meaning of ", "def ", "dict ", "dictionary ", "lookup ", "look up ",
            "synonyms for ", "synonyms of ", "synonym for ", "thesaurus ", "spell ", "how to spell ", "pronounce ",
            "how to pronounce ", "how do you pronounce ",
        ]
        let suffixes = [" meaning", " definition", " define", " mean", " means", " synonyms", " synonym", " defined"]
        var word: String?
        for prefix in prefixes where q.hasPrefix(prefix) {
            word = String(q.dropFirst(prefix.count))
            break
        }
        if word == nil {
            for suffix in suffixes where q.hasSuffix(suffix) {
                word = String(q.dropLast(suffix.count))
                break
            }
        }
        guard var found = word?.trimmed else { return nil }
        // "what does x mean"
        for suffix in [" mean", " means"] where found.hasSuffix(suffix) { found = String(found.dropLast(suffix.count)) }
        found = found.trimmingCharacters(in: CharacterSet(charactersIn: "?!.\"' "))
        guard !found.isEmpty, found.count <= 40, found.split(separator: " ").count <= 3 else { return nil }
        return found
    }

    /// Words looked up, with what was found (nil: no entry), and close
    /// spellings for words with none; the oldest go first past a few hundred.
    private struct Cache {
        var entries: [String: Page?] = [:]
        var guesses: [String: [String]] = [:]
        var order: [String] = []
    }

    private static let cache = Mutex(Cache())
    /// Dictionary Services, one question at a time.
    private static let dictionary = Mutex(())

    /// What is known about a word: nil if it has not been looked up yet.
    static func known(_ word: String) -> Page?? { cache.withLock { $0.entries[word.lowercased()] } }

    /// The close spellings that have entries, for a word with none; nil
    /// until they have been looked up.
    static func suggestions(for word: String) -> [String]? {
        cache.withLock { cache in cache.guesses[word.lowercased()].map { $0.filter { cache.entries[$0.lowercased()] != nil } } }
    }

    /// The page, looked up now if it is not known.
    static func lookup(_ word: String) -> Page? {
        if let known = known(word) { return known }
        return keep(dictionary.withLock { _ in read(word, whole: false) }, for: word)
    }

    /// The page with every dictionary's entries.
    @concurrent static func whole(_ word: String) async -> Page? {
        if let known = known(word), known?.isWhole != false { return known }
        return keep(dictionary.withLock { _ in read(word, whole: true) }, for: word)
    }

    private static func keep(_ page: Page?, for word: String) -> Page? {
        cache.withLock { cache in
            let key = word.lowercased()
            if cache.entries.updateValue(page, forKey: key) == nil { cache.order.append(key) }
            if cache.order.count > 400 {
                for old in cache.order.prefix(100) {
                    cache.entries[old] = nil
                    cache.guesses[old] = nil
                }
                cache.order.removeFirst(100)
            }
        }
        return page
    }

    /// Those that explain words of this Mac's language in it come first, a dictionary before a thesaurus and Apple's own names;
    /// then those that translate, in the order they have in Dictionary's settings. That order alone would explain "hello" in
    /// another language to anyone who has a dictionary of that on top.
    private static func inOrder(_ dictionaries: [AnyObject]) -> [AnyObject] {
        func code(_ language: String) -> String { Locale(identifier: language).language.languageCode?.identifier ?? language }
        let own = code(Locale.preferredLanguages.first ?? "en")
        func place(_ dictionary: AnyObject) -> Int {
            let languages = (DCSDictionaryGetLanguages(dictionary)?.takeUnretainedValue() as? [[String: String]] ?? []).map { (code($0["DCSDictionaryIndexLanguage"] ?? ""), code($0["DCSDictionaryDescriptionLanguage"] ?? "")) }
            guard languages.contains(where: { $0 == (own, own) }) else { return 3 }
            let id = DCSDictionaryGetIdentifier(dictionary)?.takeUnretainedValue() as String? ?? "", name = DCSDictionaryGetName(dictionary)?.takeUnretainedValue() as String? ?? ""
            return id.hasSuffix("AppleDictionary") || id.contains("ikipedia") ? 2 : name.localizedCaseInsensitiveContains("thesaurus") || id.hasSuffix("OTE") || id.hasSuffix("OAWT") ? 1 : 0
        }
        return dictionaries.enumerated().map { ($0.offset, place($0.element), $0.element) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.2)
    }

    /// One dictionary after another; all of them takes up to a second for a word like "run", so a row makes do with the
    /// first that has it.
    private static func read(_ word: String, whole: Bool) -> Page? {
        var entries: [Entry] = [], isWhole = true
        for dictionary in inOrder(DCSGetActiveDictionaries()?.takeUnretainedValue() as? [AnyObject] ?? []) {
            let source = DCSDictionaryGetName(dictionary)?.takeUnretainedValue() as String? ?? ""
            // A test can look at one dictionary alone.
            if !Store.isInstalled, let only = ProcessInfo.processInfo.environment["SPOTLIGHT_LAB_DICTIONARY"], !source.contains(only) { continue }
            if !whole, !entries.isEmpty { isWhole = false; break }
            let records = DCSCopyRecordsForSearchString(dictionary, word as CFString, nil, nil) as? [AnyObject] ?? []
            let found = records.compactMap { record in
                (DCSRecordCopyData(record, 0) as String?).flatMap { EntryReader.read($0, source: source) }
            }
            // The word itself, then what it is a form of ("went"), then phrases with it; "see go" only if that is all.
            func order(_ entry: Entry) -> Int { (entry.isReference ? 4 : 0) + (entry.word.lowercased() == word.lowercased() ? 0 : entry.word.contains(" ") ? 2 : 1) }
            entries += found.enumerated().sorted { (order($0.element), $0.offset) < (order($1.element), $1.offset) }.map(\.element)
        }
        if entries.isEmpty {
            // Another kind of dictionary, or none: whatever the system answers, as it is.
            let range = CFRange(location: 0, length: (word as NSString).length)
            guard let text = DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String? else { return nil }
            entries = [Entry(word: word, groups: [Group(senses: [Sense(text: text.trimmed)])])]
        }
        return Page(word: entries[0].word, entries: entries, isWhole: isWhole)
    }

    /// Looks the words up, and for `suggesting` (a word asked about) with no
    /// entry, the close spellings that have one.
    @concurrent static func look(up words: [String], suggesting: String?) async {
        for word in words { _ = lookup(word) }
        guard let word = suggesting, case .some(nil) = known(word), suggestions(for: word) == nil else { return }
        let guesses = await spellings(word)
        cache.withLock { $0.guesses[word.lowercased()] = guesses }
        for guess in guesses where !Task.isCancelled { _ = lookup(guess) }
    }

    /// Close spellings, from the spell checker.
    @MainActor private static func spellings(_ word: String) -> [String] {
        let range = NSRange(location: 0, length: (word as NSString).length)
        return Array((NSSpellChecker.shared.guesses(forWordRange: range, in: word, language: "en", inSpellDocumentWithTag: 0) ?? []).prefix(6))
    }

    static func openInDictionary(_ word: String) {
        let escaped = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word
        if let url = URL(string: "dict://\(escaped)") { NSWorkspace.shared.open(url) }
    }
}

nonisolated extension Definitions.Entry {
    var isReference: Bool { groups.flatMap(\.senses).allSatisfy { $0.text.hasPrefix("see ") || $0.text.hasPrefix("→") } }

    var plain: String {
        var lines = [word + (pronunciation.map { "  |\($0)|" } ?? "")]
        func write(_ sense: Definitions.Sense, _ inset: String) {
            let labels = sense.labels.isEmpty ? "" : "(" + sense.labels.joined(separator: ", ") + ") "
            let hint = sense.hint.isEmpty ? "" : sense.hint + ": "
            if !sense.text.isEmpty { lines.append(inset + (sense.number.isEmpty ? "" : sense.number + ". ") + labels + hint + sense.text) }
            for example in sense.examples { lines.append(inset + "   " + example.text + (example.translation.isEmpty ? "" : " – " + example.translation)) }
            for sub in sense.senses { write(sub, inset + "   ") }
        }
        for group in groups {
            if !group.part.isEmpty { lines.append(group.part + (group.note.isEmpty ? "" : " (\(group.note))")) }
            for sense in group.senses { write(sense, "") }
        }
        for section in sections { lines += ["", section.title, section.text] }
        return lines.joined(separator: "\n")
    }
}
