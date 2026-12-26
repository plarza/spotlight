import Foundation

/// Every emoji macOS can draw, with its name and keywords, in the order the
/// emoji keyboard shows them. Loaded on first use.
nonisolated enum EmojiCatalog {
    struct Emoji: Sendable {
        let character: String
        let group: String
        let name: String
        /// Light to dark, for emoji that take a skin tone.
        let toned: [String]
        fileprivate let plainName: String
        fileprivate let keywords: [String]

        /// In the skin tone chosen in Settings.
        var preferred: String {
            let tone = Pref.emojiSkinTone.value
            return tone > 0 && toned.count == 5 ? toned[tone - 1] : character
        }
    }

    static let all: [Emoji] = {
        guard let text = String(data: resource("emoji.tsv"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 4 else { return nil }
            let toned = fields.count > 4 ? fields[4].split(separator: " ").map(String.init) : []
            let name = String(fields[2]), plain = Self.plain(name)
            return Emoji(character: String(fields[0]), group: String(fields[1]), name: name, toned: toned, plainName: plain,
                         keywords: Set(fields[3].split(separator: " ").map { Self.plain(String($0)) }).subtracting([plain, ""]).sorted())
        }
    }()

    static let groups: [String] = {
        var seen: [String] = []
        for emoji in all where seen.last != emoji.group { if !seen.contains(emoji.group) { seen.append(emoji.group) } }
        return seen
    }()

    private static func resource(_ file: String) -> Data {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../Resources/" + file).standardizedFileURL
        let url = Bundle.main.resourceURL.map { $0.appendingPathComponent(file) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        return (try? Data(contentsOf: url ?? source, options: .alwaysMapped)) ?? Data()
    }

    /// Lower case, no accents or apostrophes, one space between words: how both sides of a comparison are written.
    /// `Scripts/gen-emoji-meaning.py` does the same.
    fileprivate static func plain(_ text: String) -> String {
        var out = "", gap = false
        for c in text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased() {
            if c == "'" || c == "’" { continue }
            if c.isLetter || c.isNumber || c == "+" { if gap, !out.isEmpty { out.append(" ") }; gap = false; out.append(c) } else { gap = true }
        }
        return out
    }

    // MARK: Searching

    /// Best matches first.
    ///
    /// Three things find an emoji, and the best of them counts:
    /// - what people say when they mean it (`Resources/emoji-said.txt`: "huh" is 🤨 😕 🤔), in the order given there;
    /// - its name and keywords, whole or begun;
    /// - its meaning: every word lies somewhere (`Resources/emoji.meaning`), and words used alike lie close, so
    ///   "flabbergasted" finds what "shocked" does though it stands nowhere.
    /// A word nobody knows is read as the known one it is a slip away from. What you pick often moves up among equals.
    ///
    /// Off the main thread.
    @concurrent static func search(_ text: String, limit: Int = 200) async -> [Emoji] {
        let used = await Usage.shared.counts
        // "?!" is nothing to look up by letters.
        if let exact = all.first(where: { $0.character == text.trimmed || $0.toned.contains(text.trimmed) }) { return [exact] }
        let typed = signs[text.trimmed.lowercased()] ?? plain(text)
        guard !typed.isEmpty else { return text.trimmed.isEmpty || text.trimmed == ":" ? all : [] }
        return Finder.shared.find(typed, used: used).prefix(limit).map { all[$0] }
    }

    /// Typed without letters, and what it says.
    private static let signs = ["?": "question mark", "!": "exclamation mark", "!!": "double exclamation mark", "?!": "what", "!?": "what", "<3": "heart", "</3": "broken heart",
                                ":)": "smile", ":-)": "smile", "(:": "smile", ":d": "grin", "xd": "lol", ":(": "sad", ":-(": "sad", ";)": "wink", ";-)": "wink", ":p": "tongue", ":o": "shocked",
                                ":'(": "crying", ":/": "confused", ":|": "neutral face", ">:(": "angry", ":*": "kiss", "...": "waiting", "100": "hundred", "zzz": "sleep"]

    /// Everything a first search needs, read before there is one.
    static func warm() { Task.detached(priority: .utility) { _ = await search("happy") } }

    private final class Finder: Sendable {
        static let shared = Finder()

        private struct Phrase { let text: String, line: Int }
        private let phrases: [Phrase]
        /// The emoji of each line, best first.
        private let lines: [[Int]]
        /// How common each is: among equals 😂 comes before 😹.
        private let prior: [Double]
        /// Every word of our own names, keywords and phrases, and how often it stands there.
        private let known: [String: Int]
        private let sorted: [String]
        private let meaning: Meaning

        init() {
            func bare(_ s: some StringProtocol) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value != 0xFE0F && !(0x1F3FB...0x1F3FF).contains($0.value) })) }
            let all = EmojiCatalog.all
            let index = Dictionary(all.enumerated().map { (bare($1.character), $0) }) { a, _ in a }
            var phrases: [Phrase] = [], lines: [[Int]] = [], known: [String: Int] = [:], common = [Double](repeating: 0, count: all.count)
            func learn(_ text: String, _ weight: Int) { for word in text.split(separator: " ") { known[String(word), default: 0] += weight } }
            for row in (String(data: resource("emoji-said.txt"), encoding: .utf8) ?? "").split(separator: "\n") where !row.hasPrefix("#") {
                let halves = row.components(separatedBy: ": ")
                guard halves.count == 2 else { continue }
                for text in halves[0].components(separatedBy: ", ") { let text = plain(text); phrases.append(Phrase(text: text, line: lines.count)); learn(text, 8) }
                let emoji = halves[1].compactMap { index[bare(String($0))] }
                for (rank, e) in emoji.enumerated() { common[e] += 1 / Double(rank + 2) }
                lines.append(emoji)
            }
            for emoji in all { learn(emoji.plainName, 4); emoji.keywords.forEach { learn($0, 1) } }
            self.phrases = phrases; self.lines = lines; self.known = known; sorted = known.keys.sorted()
            prior = zip(all, common).map { emoji, common in
                let scalars = Set(emoji.character.unicodeScalars.map(\.value)), joined = scalars.contains(0x200D)
                // "Man running" and "woman running" after "running".
                let oneOfTwo = joined && !scalars.isDisjoint(with: [0x2640, 0x2642, 0x1F468, 0x1F469])
                return 0.0625 * min(log(1 + common) / log(8), 1) - (oneOfTwo ? 0.03125 : 0)
            }
            meaning = Meaning(phrases: phrases.count, lines: lines.count, emoji: all.count)
        }

        func find(_ typed: String, used: [String: Int]) -> [Int] {
            let all = EmojiCatalog.all
            var words = typed.split(separator: " ").map(String.init)
            for n in words.indices { words[n] = corrected(words[n], isLast: n == words.count - 1) }
            let query = words.joined(separator: " ")
            var score = [Double](repeating: 0, count: all.count)
            func raise(_ e: Int, _ s: Double) { if s > score[e] { score[e] = s } }

            for phrase in phrases {
                let share = Double(query.utf8.count) / Double(max(phrase.text.utf8.count, 1)), base: Double, step: Double
                switch Self.stands(query, in: phrase.text) {
                case .all: (base, step) = (1, 0.02)
                case .begins where query.utf8.count > 1: (base, step) = (0.7 + 0.2 * share, 0.02)
                case .inside where query.utf8.count > 2, .startsWord where query.utf8.count > 2: (base, step) = (0.6 + 0.15 * share, 0.03)
                default: continue
                }
                for (rank, e) in lines[phrase.line].enumerated() { raise(e, base - step * Double(rank)) }
            }
            for e in all.indices { raise(e, Self.named(query, all[e])) }
            // Several words, each somewhere on it: "flag aus", "smiling cat".
            let telling = words.filter { !Self.small.contains($0) }
            if words.count > 1, !telling.isEmpty {
                for e in all.indices {
                    var sum = 0.0
                    for word in telling { let s = Self.named(word, all[e]); if s < 0.55 { sum = 0; break }; sum += s }
                    if sum > 0 { raise(e, sum / Double(telling.count) * 0.96) }
                }
            }
            // One letter means nothing yet.
            if query.utf8.count > 1 { meaning.add(telling.isEmpty ? words : telling, lines: lines, phraseLine: phrases.map(\.line), raise) }

            for e in all.indices where score[e] > 0 { score[e] += prior[e] + min(0.1875, 0.0625 * log2(1 + Double(used[all[e].character] ?? 0)) / 2) }
            var found = all.indices.filter { score[$0] >= 0.4 }
            // A word nothing of ours is near, "capybara": the closest there are.
            if found.isEmpty { for (e, near) in meaning.closest(words, 16) { score[e] = near; found.append(e) } }
            return found.sorted { score[$0] != score[$1] ? score[$0] > score[$1] : $0 < $1 }
        }

        // MARK: Letters

        private enum Stands { case no, all, begins, inside, startsWord }

        /// Where `query` stands in `text`: only at the start of a word, so "ass" isn't in "glasses".
        private static func stands(_ query: String, in text: String) -> Stands {
            let q = query.utf8, t = text.utf8
            guard q.count <= t.count else { return .no }
            if t.starts(with: q) { return q.count == t.count ? .all : .begins }
            var from = t.startIndex
            while let gap = t[from...].firstIndex(of: 32) {
                from = t.index(after: gap)
                let rest = t[from...]
                if rest.starts(with: q) { let end = rest.index(from, offsetBy: q.count); return end == t.endIndex || t[end] == 32 ? .inside : .startsWord }
            }
            return .no
        }

        /// How well an emoji's name and keywords match.
        private static func named(_ query: String, _ emoji: Emoji) -> Double {
            func share(_ text: String) -> Double { Double(query.utf8.count) / Double(max(text.utf8.count, 1)) }
            func wholeFirst(_ text: String) -> Bool { let t = text.utf8; return t.count > query.utf8.count && t[t.index(t.startIndex, offsetBy: query.utf8.count)] == 32 }
            var best = 0.0
            switch stands(query, in: emoji.plainName) {
            case .all: return 1.03
            case .inside: best = emoji.plainName.hasSuffix(query) ? 0.88 : 0.84
            case .begins: best = wholeFirst(emoji.plainName) ? 0.84 : query.utf8.count > 1 ? 0.62 + 0.1 * share(emoji.plainName) : 0.5
            case .startsWord: if query.utf8.count > 1 { best = 0.62 + 0.1 * share(emoji.plainName) }
            case .no: break
            }
            for word in emoji.keywords where best < 0.84 {
                switch stands(query, in: word) {
                case .all: best = 0.84
                case .inside: best = max(best, 0.7)
                case .begins: best = max(best, wholeFirst(word) ? 0.7 : query.utf8.count > 1 ? 0.52 + 0.14 * share(word) : 0.45)
                case .startsWord: if query.utf8.count > 1 { best = max(best, 0.52 + 0.14 * share(word)) }
                case .no: break
                }
            }
            return best
        }

        private static let small: Set<String> = ["a", "an", "the", "i", "im", "am", "is", "are", "so", "that", "thats", "you", "your", "youre", "to", "and", "of", "for", "in", "on",
                                                 "it", "its", "my", "me", "lets", "this", "be", "she", "shes", "he", "hes", "was", "were", "with", "emoji", "emojis"]

        /// The word meant by one that nobody knows: "hapy", "birtday", "thubs".
        private func corrected(_ word: String, isLast: Bool) -> String {
            guard word.utf8.count >= 4, known[word] == nil, !meaning.knows(word) else { return word }
            // Still being typed.
            if isLast, let at = begin(word), sorted[at].hasPrefix(word) { return word }
            let letters = Array(word.utf8), most = letters.count < 8 ? 1 : 2
            var best = (cost: Double(most) + 0.75, word: word)
            for (other, count) in known where abs(other.utf8.count - letters.count) <= most {
                let theirs = Array(other.utf8)
                guard let slips = Self.slips(letters, theirs, most) else { continue }
                let cost = Double(slips) + (theirs.first == letters.first ? 0 : 0.5) - Double(min(count, 99)) / 400
                if cost < best.cost || cost == best.cost && other < best.word { best = (cost, other) }
            }
            return best.word
        }

        private func begin(_ word: String) -> Int? {
            var low = 0, high = sorted.count
            while low < high { let mid = (low + high) / 2; if sorted[mid] < word { low = mid + 1 } else { high = mid } }
            return low < sorted.count ? low : nil
        }

        /// Letters left out, put in, changed or swapped with their neighbour; nil past `most`.
        private static func slips(_ a: [UInt8], _ b: [UInt8], _ most: Int) -> Int? {
            var before: [Int] = [], last = Array(0...b.count)
            for i in a.indices {
                var now = [i + 1]; now.reserveCapacity(b.count + 1)
                for j in b.indices {
                    var least = min(last[j + 1] + 1, now[j] + 1, last[j] + (a[i] == b[j] ? 0 : 1))
                    if i > 0, j > 0, a[i] == b[j - 1], a[i - 1] == b[j] { least = min(least, before[j - 1] + 1) }
                    now.append(least)
                }
                if now.min()! > most { return nil }
                before = last; last = now
            }
            return last[b.count] <= most ? last[b.count] : nil
        }
    }

    /// Where words lie in meaning: 131,072 of them, our phrases, the lines they stand in, and every emoji, each in 128
    /// numbers a large model gave them ahead of time. Nothing runs here but sums over a file that is mapped, not read.
    private struct Meaning: Sendable {
        private let data: Data
        private let width: Int, start: Int
        private let counts: [Int]
        /// Where the list of the words' beginnings is, and the words themselves.
        private let starts: Int, letters: Int

        init(phrases: Int, lines: Int, emoji: Int) {
            let data = resource("emoji.meaning")
            func number(_ n: Int) -> Int { data.count >= 20 ? Self.number(data, n * 4) : 0 }
            let width = number(0), counts = (1...4).map(number), rows = 20 + counts.reduce(0, +) * width
            let starts = (rows + 3) / 4 * 4, letters = starts + (counts[0] + 1) * 4
            // Made from other texts than these: better nothing than the wrong emoji.
            guard width > 0, counts[1] == phrases, counts[2] == lines, counts[3] == emoji, data.count > letters else {
                (self.data, self.width, start, self.counts, self.starts, self.letters) = (Data(), 0, 0, [0, 0, 0, 0], 0, 0); return
            }
            (self.data, self.width, start, self.counts, self.starts, self.letters) = (data, width, 20, counts, starts, letters)
        }

        private static func number(_ data: Data, _ at: Int) -> Int { data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: UInt32.self))) } }

        /// The words are sorted in the file: looked up there, none is kept in memory.
        private func row(_ word: String) -> Int? {
            let wanted = Array(word.utf8)
            var low = 0, high = counts[0]
            return data.withUnsafeBytes { bytes in
                func begin(_ n: Int) -> Int { letters + Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: starts + n * 4, as: UInt32.self))) }
                while low < high {
                    let mid = (low + high) / 2, one = bytes[begin(mid)..<begin(mid + 1)]
                    if one.elementsEqual(wanted) { return mid }
                    if one.lexicographicallyPrecedes(wanted) { low = mid + 1 } else { high = mid }
                }
                return nil
            }
        }

        func knows(_ word: String) -> Bool { row(word) != nil }

        /// Hands `work` how near a row of the file is to the words typed; nothing if none of them is known.
        private func compare(_ typed: [String], _ work: ((Int) -> Double) -> Void) {
            let rows = typed.compactMap(row)
            guard !rows.isEmpty else { return }
            data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                let all = UnsafeRawBufferPointer(rebasing: bytes[start...]).bindMemory(to: Int8.self)
                var query = [Float](repeating: 0, count: width)
                for row in rows { for d in 0..<width { query[d] += Float(all[row * width + d]) } }
                let length = query.reduce(0) { $0 + $1 * $1 }.squareRoot() * 127
                guard length > 0 else { return }
                for d in 0..<width { query[d] /= length }
                work { row in
                    var sum: Float = 0
                    let at = row * width
                    for d in 0..<width { sum += query[d] * Float(all[at + d]) }
                    return Double(sum)
                }
            }
        }

        func add(_ typed: [String], lines: [[Int]], phraseLine: [Int], _ raise: (Int, Double) -> Void) {
            compare(typed) { near in
                let phraseAt = counts[0], lineAt = phraseAt + counts[1], emojiAt = lineAt + counts[2]
                // A line is as close as its closest phrase and the whole of it are, taken together.
                var closest = [Double](repeating: -1, count: lines.count)
                for (n, line) in phraseLine.enumerated() { closest[line] = max(closest[line], near(phraseAt + n)) }
                for n in lines.indices { closest[n] = (closest[n] + near(lineAt + n)) / 2 }
                for n in lines.indices.sorted(by: { closest[$0] > closest[$1] }).prefix(8) {
                    for (rank, e) in lines[n].enumerated() { raise(e, Self.score(closest[n]) - 0.02 * Double(rank)) }
                }
                for e in 0..<counts[3] { raise(e, Self.score(near(emojiAt + e) - 0.0625)) }
            }
        }

        /// The emoji nearest to the words typed, however far that is.
        func closest(_ typed: [String], _ most: Int) -> [(Int, Double)] {
            var all: [(Int, Double)] = []
            let from = counts[0] + counts[1] + counts[2]
            compare(typed) { near in all = (0..<counts[3]).map { ($0, near(from + $0)) } }
            return Array(all.sorted { $0.1 > $1.1 }.prefix(most))
        }

        /// On the scale of the letters' matches: below any whole word that matches, above a word merely begun.
        private static func score(_ near: Double) -> Double { near < 0.25 ? 0 : 0.34 + 0.6 * near }
    }

    /// Emoji you pick often come first.
    @MainActor final class Usage {
        static let shared = Usage()
        private(set) var counts: [String: Int] = Store.load([String: Int].self, from: "emoji.json") ?? [:]

        func used(_ emoji: String) {
            counts[emoji, default: 0] += 1
            Store.save(counts, to: "emoji.json")
        }

        var frequent: [String] { counts.sorted { $0.value > $1.value }.prefix(16).map(\.key) }
    }
}
