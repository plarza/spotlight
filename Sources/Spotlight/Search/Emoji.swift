import AppKit
import NaturalLanguage

/// Every emoji macOS can draw, with its name and keywords, in the order the
/// emoji keyboard shows them. Loaded on first use.
enum EmojiCatalog {
    struct Emoji {
        let character: String
        let group: String
        let name: String
        let keywords: [String]
        /// Light to dark, for emoji that take a skin tone.
        let toned: [String]
        fileprivate let names: [Fuzzy.Name]

        /// In the skin tone chosen in Settings.
        var preferred: String {
            let tone = Pref.int(Pref.emojiSkinTone)
            return tone > 0 && toned.count == 5 ? toned[tone - 1] : character
        }
    }

    static let all: [Emoji] = {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Resources/emoji.tsv").standardizedFileURL
        let url = Bundle.main.url(forResource: "emoji", withExtension: "tsv") ?? source
        guard let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 4 else { return nil }
            let keywords = fields[3].split(separator: " ").map { $0.replacingOccurrences(of: "_", with: " ") }
            let toned = fields.count > 4 ? fields[4].split(separator: " ").map(String.init) : []
            let name = String(fields[2])
            return Emoji(character: String(fields[0]), group: String(fields[1]), name: name, keywords: keywords, toned: toned,
                         names: [Fuzzy.Name(name)] + keywords.map(Fuzzy.Name.init))
        }
    }()

    static let groups: [String] = {
        var seen: [String] = []
        for emoji in all where seen.last != emoji.group { if !seen.contains(emoji.group) { seen.append(emoji.group) } }
        return seen
    }()

    /// Best matches first: by name and keyword, then by meaning.
    ///
    /// A misspelled word is corrected first ("quriky" is "quirky"). Then
    /// each emoji is matched by its name (most) and keywords; and by meaning,
    /// through the English word vectors built into macOS: "quirky" is close
    /// to "zany", "goofy" and "wacky", so 🤪 and 😜 come up though neither
    /// has "quirky" among its keywords.
    static func search(_ text: String, limit: Int = 200) -> [Emoji] {
        var typed = text.replacingOccurrences(of: ":", with: "").trimmed.lowercased()
        guard !typed.isEmpty else { return all }
        let words = Meaning.words(in: typed)
        let corrected = words.map(Meaning.corrected)
        if corrected != words { typed = corrected.joined(separator: " ") }
        let query = Fuzzy.Query(typed)
        let meaning = Meaning.scores(for: corrected)
        var scored: [(Emoji, Double)] = []
        for (index, emoji) in all.enumerated() {
            // The name counts most, above all when it ends in the word typed
            // ("red heart" for "heart"); keywords count less, and only when
            // they match well.
            var best = Fuzzy.score(query, emoji.names[0]) * 1.1
            if emoji.name.split(separator: " ").last.map(String.init) == typed { best += 0.15 }
            for name in emoji.names.dropFirst() where best < 0.85 {
                let score = Fuzzy.score(query, name)
                if score >= 0.6 { best = max(best, min(score, 0.85)) }
            }
            if let close = meaning[index] { best = max(best, close) }
            if best >= 0.5 { scored.append((emoji, best + Usage.shared.boost(emoji.character))) }
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// Matching by meaning, with the word vectors macOS ships for English:
    /// a 300-number position for each of 57,000 words, where words used
    /// alike sit close. Loaded on first use in a few milliseconds; it costs
    /// about 2 MB.
    private enum Meaning {
        static let embedding = NLEmbedding.wordEmbedding(for: .english)

        private static let stopWords: Set<String> = ["with", "and", "the", "for", "of", "on", "in", "a", "an", "to", "emoji", "emojis"]

        static func words(in text: String) -> [String] {
            text.lowercased().split { !$0.isLetter }.map(String.init).filter { !stopWords.contains($0) }
        }

        /// Each emoji's words, from its name and keywords, that the vectors
        /// know; and every distinct such word once, so a search measures
        /// each word once however many emoji share it.
        private static let index: (emoji: [[Int]], vocabulary: [String]) = {
            guard let embedding else { return ([], []) }
            var vocabulary: [String] = []
            var position: [String: Int] = [:]
            let emoji = all.map { emoji -> [Int] in
                let words = Set(Meaning.words(in: emoji.name + " " + emoji.keywords.joined(separator: " ")).filter { $0.count >= 3 })
                return words.compactMap { word in
                    if let known = position[word] { return known }
                    guard embedding.contains(word) else { return nil }
                    position[word] = vocabulary.count
                    vocabulary.append(word)
                    return vocabulary.count - 1
                }
            }
            return (emoji, vocabulary)
        }()

        /// A word the vectors do not know, spelled as the spelling checker
        /// thinks it was meant.
        static func corrected(_ word: String) -> String {
            guard word.count >= 3, let embedding, !embedding.contains(word) else { return word }
            let range = NSRange(location: 0, length: (word as NSString).length)
            let fix = NSSpellChecker.shared.correction(forWordRange: range, in: word, language: "en", inSpellDocumentWithTag: 0)
            guard let fix, embedding.contains(fix.lowercased()) else { return word }
            return fix.lowercased()
        }

        /// How close in meaning each emoji is to the words typed, as a score
        /// on the same scale as a name match (at most 0.75, so a real name
        /// or keyword match stays ahead), by emoji index. Only emoji close
        /// enough to count are in it.
        static func scores(for typed: [String]) -> [Int: Double] {
            guard let embedding else { return [:] }
            let words = typed.filter { $0.count >= 3 && embedding.contains($0) }
            guard !words.isEmpty else { return [:] }
            let (emoji, vocabulary) = index
            // Distance from each typed word to each known word, once.
            let distances = words.map { word in vocabulary.map { embedding.distance(between: word, and: $0) } }
            var result: [Int: Double] = [:]
            for (index, ids) in emoji.enumerated() where !ids.isEmpty {
                // Every word typed should be near one of the emoji's words.
                var total = 0.0
                for row in distances { total += ids.map { row[$0] }.min() ?? 2 }
                let distance = total / Double(words.count)
                // About 0.6 is a near synonym, 1.05 barely related.
                guard distance < 1.05 else { continue }
                result[index] = 0.75 - max(0, distance - 0.6) * 0.6
            }
            return result
        }
    }

    /// Emoji you pick often come first.
    final class Usage {
        static let shared = Usage()
        private(set) var counts: [String: Int] = Store.load([String: Int].self, from: "emoji.json") ?? [:]

        func used(_ emoji: String) {
            counts[emoji, default: 0] += 1
            Store.save(counts, to: "emoji.json")
        }

        func boost(_ emoji: String) -> Double { min(0.3, Double(counts[emoji] ?? 0) * 0.03) }

        var frequent: [String] { counts.sorted { $0.value > $1.value }.prefix(16).map(\.key) }
    }
}
