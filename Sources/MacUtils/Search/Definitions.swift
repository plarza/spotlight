import AppKit
import CoreServices

/// Word definitions from the Mac's own dictionaries.
enum Definitions {
    struct Entry {
        let word: String
        let pronunciation: String?
        /// The first sense, short: for the answer in the launcher.
        let summary: String
        /// The whole entry, laid out.
        let blocks: [Block]
        let raw: String
    }

    enum Block {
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

    private static var cache: [String: Entry?] = [:]

    static func lookup(_ word: String) -> Entry? {
        let key = word.lowercased()
        if let cached = cache[key] { return cached }
        let range = CFRange(location: 0, length: (word as NSString).length)
        let text = DCSCopyTextDefinition(nil, word as CFString, range)?.takeRetainedValue() as String?
        let entry = text.map { parse($0, word: word) }
        if cache.count > 64 { cache.removeAll() }
        cache[key] = entry
        return entry
    }

    /// Close spellings, for a word with no entry.
    static func suggestions(for word: String) -> [String] {
        let checker = NSSpellChecker.shared
        let range = NSRange(location: 0, length: (word as NSString).length)
        let guesses = checker.guesses(forWordRange: range, in: word, language: "en", inSpellDocumentWithTag: 0) ?? []
        return Array(guesses.filter { lookup($0) != nil }.prefix(4))
    }

    private static let partsOfSpeech = [
        "noun", "verb", "adjective", "adverb", "pronoun", "preposition", "conjunction", "exclamation", "abbreviation",
        "prefix", "suffix", "determiner", "symbol", "combining form", "contraction", "plural noun", "modal verb", "interjection",
    ]
    private static let sectionTitles = ["ORIGIN", "PHRASES", "PHRASAL VERBS", "DERIVATIVES", "USAGE", "NOTE", "SYNONYMS"]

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
        let pattern = "(?:^|(?<=[.)\\]] ))(" + partsOfSpeech.joined(separator: "|") + ")(?= )"
        let regex = try? NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        var cuts = regex?.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range.location) ?? []
        if cuts.first != 0 { cuts.insert(0, at: 0) }
        var chunks: [String] = []
        for (i, start) in cuts.enumerated() {
            let end = i + 1 < cuts.count ? cuts[i + 1] : ns.length
            let chunk = ns.substring(with: NSRange(location: start, length: end - start)).trimmed
            if !chunk.isEmpty { chunks.append(chunk) }
        }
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
            let senses = body.split(usingRegex: "(?:^| )(\\d{1,2}) (?=[\\[(a-zA-Z])")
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
        short = short.replacingOccurrences(of: #"^(\[[^\]]*\]\s*)+"#, with: "", options: .regularExpression)
        return Entry(word: headword, pronunciation: pronunciation, summary: short, blocks: blocks, raw: raw)
    }

    static func openInDictionary(_ word: String) {
        let escaped = word.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? word
        if let url = URL(string: "dict://\(escaped)") { NSWorkspace.shared.open(url) }
    }
}

private extension String {
    /// Pieces between matches, each with the number the match captured.
    func split(usingRegex pattern: String) -> [(number: String?, text: String)] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [(nil, self)] }
        let ns = self as NSString
        let matches = regex.matches(in: self, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return [(nil, self)] }
        var result: [(String?, String)] = []
        let head = ns.substring(to: matches[0].range.location).trimmed
        if !head.isEmpty { result.append((nil, head)) }
        for (i, match) in matches.enumerated() {
            let start = match.range.location + match.range.length
            let end = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
            result.append((ns.substring(with: match.range(at: 1)), ns.substring(with: NSRange(location: start, length: end - start)).trimmed))
        }
        return result
    }
}
