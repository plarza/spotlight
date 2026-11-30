import AppKit
import CoreServices
import Synchronization

/// Word definitions from the Mac's own dictionaries, looked up off the main
/// thread and kept for the searches that follow.
nonisolated enum Definitions {
    struct Entry: Sendable {
        let word: String
        let pronunciation: String?
        /// The first sense, short: for the answer in the launcher.
        let summary: String
        /// The whole entry, laid out.
        let blocks: [Block]
        let raw: String
    }

    enum Block: Sendable {
        case heading(String)
        case sense(number: String?, text: String)
        case subsense(String)
        case section(title: String, text: String)
    }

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
        var entries: [String: Entry?] = [:]
        var guesses: [String: [String]] = [:]
        var order: [String] = []
    }

    private static let cache = Mutex(Cache())
    /// Dictionary Services, one question at a time.
    private static let dictionary = Mutex(())

    /// What is known about a word: nil if it has not been looked up yet.
    static func known(_ word: String) -> Entry?? { cache.withLock { $0.entries[word.lowercased()] } }

    /// The close spellings that have entries, for a word with none; nil
    /// until they have been looked up.
    static func suggestions(for word: String) -> [String]? {
        cache.withLock { cache in cache.guesses[word.lowercased()].map { $0.filter { cache.entries[$0.lowercased()] != nil } } }
    }

    /// The entry, looked up now if it is not known.
    static func lookup(_ word: String) -> Entry? {
        if let known = known(word) { return known }
        let range = CFRange(location: 0, length: (word as NSString).length)
        let text = dictionary.withLock { _ in DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String? }
        let entry = text.map { parse($0, word: word) }
        cache.withLock { cache in
            let key = word.lowercased()
            if cache.entries.updateValue(entry, forKey: key) == nil { cache.order.append(key) }
            if cache.order.count > 400 {
                for old in cache.order.prefix(100) {
                    cache.entries[old] = nil
                    cache.guesses[old] = nil
                }
                cache.order.removeFirst(100)
            }
        }
        return entry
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

    private static let partsOfSpeech = [
        "noun", "verb", "adjective", "adverb", "pronoun", "preposition", "conjunction", "exclamation", "abbreviation",
        "prefix", "suffix", "determiner", "symbol", "combining form", "contraction", "plural noun", "modal verb", "interjection",
    ]
    private static let sectionTitles = ["ORIGIN", "PHRASES", "PHRASAL VERBS", "DERIVATIVES", "USAGE", "NOTE", "SYNONYMS"]
    /// A part of speech at the start or after a full stop: where a new
    /// part of the entry begins.
    nonisolated(unsafe) private static let partOfSpeech = try! Regex("(?:^|[.)\\]] )(" + partsOfSpeech.joined(separator: "|") + ")(?= )", as: (Substring, Substring).self)
    /// A numbered sense: " 1 ", " 2 " before its text. Regex is not marked
    /// Sendable, but matching does not change it.
    nonisolated(unsafe) private static let sense = /(?:^| )(\d{1,2}) (?=[\[(a-zA-Z])/
    /// The labels a sense starts with: "[mass noun]".
    nonisolated(unsafe) private static let labels = /^(\[[^\]]*\]\s*)+/

    private static func parse(_ raw: String, word: String) -> Entry {
        var text = raw
        var headword = word
        var pronunciation: String?
        // "word | pronunciation | rest"
        let pieces = raw.components(separatedBy: " | ")
        if pieces.count >= 3, pieces[0].count < 60 {
            headword = pieces[0]
            pronunciation = pieces[1]
            text = pieces.dropFirst(2).joined(separator: " | ")
        } else if let bar = raw.range(of: " | "), raw.distance(from: raw.startIndex, to: bar.lowerBound) < 60 {
            headword = String(raw[..<bar.lowerBound])
            text = String(raw[bar.upperBound...])
        }

        // Cut off the trailing sections first.
        var sections: [(String, String)] = []
        for title in sectionTitles.reversed() {
            if let range = text.range(of: " \(title) ", options: .backwards) ?? (text.hasPrefix(title + " ") ? text.range(of: title + " ") : nil) {
                sections.insert((title.capitalized, String(text[range.upperBound...]).trimmed), at: 0)
                text = String(text[..<range.lowerBound])
            }
        }

        var blocks: [Block] = []
        // Split on parts of speech at the start or after a full stop.
        var cuts = text.matches(of: partOfSpeech).map { $0.output.1.startIndex }
        if cuts.first != text.startIndex { cuts.insert(text.startIndex, at: 0) }
        let chunks = cuts.indices.map { i in String(text[cuts[i]..<(i + 1 < cuts.count ? cuts[i + 1] : text.endIndex)]).trimmed }
            .filter { !$0.isEmpty }
        var summary = ""
        for chunk in chunks {
            var body = chunk
            if let pos = partsOfSpeech.first(where: { chunk.hasPrefix($0 + " ") }) {
                // The part of speech and its grammar note: "verb (runs) (, running)".
                let rest = String(chunk.dropFirst(pos.count)).trimmed
                var note = ""
                var remainder = Substring(rest)
                while remainder.hasPrefix("(") || remainder.hasPrefix("[") {
                    let close: Character = remainder.first == "(" ? ")" : "]"
                    guard let end = remainder.firstIndex(of: close) else { break }
                    note += remainder[...end] + " "
                    remainder = remainder[remainder.index(after: end)...].drop { $0 == " " }
                }
                blocks.append(.heading(note.isEmpty ? pos : "\(pos)  \(note.trimmed)"))
                body = String(remainder)
            }
            // Numbered senses: " 1 ", " 2 " at the start of a sense.
            let senses = body.split(on: sense)
            for sense in senses {
                let parts = sense.text.components(separatedBy: " • ")
                guard let first = parts.first?.trimmed, !first.isEmpty else { continue }
                blocks.append(.sense(number: sense.number, text: first))
                if summary.isEmpty { summary = first }
                for sub in parts.dropFirst() where !sub.trimmed.isEmpty { blocks.append(.subsense(sub.trimmed)) }
            }
        }
        for (title, body) in sections { blocks.append(.section(title: title, text: body)) }
        if summary.isEmpty { summary = text }
        // The summary without its examples: up to the first colon.
        var short = summary
        if let colon = short.range(of: ": ") { short = String(short[..<colon.lowerBound]) }
        short = short.replacing(labels, with: "")
        return Entry(word: headword, pronunciation: pronunciation, summary: short, blocks: blocks, raw: raw)
    }

    static func openInDictionary(_ word: String) {
        let escaped = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word
        if let url = URL(string: "dict://\(escaped)") { NSWorkspace.shared.open(url) }
    }
}

private nonisolated extension String {
    /// Pieces between matches, each with the number the match captured.
    func split(on regex: Regex<(Substring, Substring)>) -> [(number: String?, text: String)] {
        let matches = self.matches(of: regex)
        guard let first = matches.first else { return [(nil, self)] }
        var result: [(String?, String)] = []
        let head = String(self[..<first.range.lowerBound]).trimmed
        if !head.isEmpty { result.append((nil, head)) }
        for (i, match) in matches.enumerated() {
            let end = i + 1 < matches.count ? matches[i + 1].range.lowerBound : endIndex
            result.append((String(match.output.1), String(self[match.range.upperBound..<end]).trimmed))
        }
        return result
    }
}
