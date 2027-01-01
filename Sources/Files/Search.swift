import CFiles
import Foundation
import Synchronization

extension Names {
    /// The bytes an entry is found by.
    private func withSearched(_ i: UInt32, _ use: (UnsafeBufferPointer<UInt8>) -> Void) {
        parts { part in
            guard i >= part.base, Int(i - part.base) < part.count else { return }
            let j = Int(i - part.base), start = Int(part.starts[j])
            use(UnsafeBufferPointer(start: part.text + start, count: Int(part.starts[j + 1]) - start - 1))
        }
    }

    /// What is looked for, and where.
    private struct Search {
        let words: [[UInt8]], whole: [UInt8]
        /// For each folder, the words that are in neither its name nor those above it; the top bit for one on a disk that isn't there.
        let missing: [UInt32]?
        let folders: UnsafeBufferPointer<Folder>
        let habits: Habits
        let limit: Int, strong: Bool, now: Double
    }

    /// The best matches for what is typed. Each word is in the name or in its folders', in any order, and one at least in the
    /// name. Every name is looked at, by several cores at once, and every match is scored: nothing is left out because there
    /// were many. `strong`: only names with a word that starts with what was typed. `slips`: if little is found, words that are
    /// one slip from it as well.
    ///
    /// - Parameter offline: roots whose disk isn't there now.
    func search(_ typed: String, limit: Int, strong: Bool, slips: Bool = false, habits: Habits = Habits(), offline: Set<UInt32> = [], now: Date = Date(), cancelled: @Sendable () -> Bool) -> [Best.Hit] {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines).folded, words = typed.split(separator: " ").prefix(31).map { Array($0.utf8) }
        guard !words.isEmpty, words.allSatisfy({ $0.count <= 255 }) else { return [] }
        let missing = words.count == 1 && offline.isEmpty ? nil : reach(words, offline: offline)
        return folders.withUnsafeBufferPointer { folders in
            let search = Search(words: words, whole: Array(typed.utf8), missing: missing, folders: folders, habits: habits, limit: limit, strong: strong, now: now.timeIntervalSince1970 / 60)
            var found = run(search, cancelled) { part, range, floor in
                // Each word in turn: a name that has an earlier one as well was met with that.
                var best = Best(limit)
                for n in words.indices { Self.scan(part, range, search, word: n, floor: floor, longer: writtenLength, &best) }
                return best
            }
            // Nothing has a word that starts like that: what was typed may have a slip in it.
            if slips, !found.heap.contains(where: { $0.match > .within }) {
                let had = Set(found.heap.map(\.entry)), letters = words.map { word -> [UInt64]? in
                    var has = [UInt64](repeating: 0, count: 256)
                    return word.count > 3 && files_places(word, word.count, &has) ? has : nil
                }
                guard letters.contains(where: { $0 != nil }) else { return cancelled() ? [] : found.sorted }
                let near = run(search, cancelled) { part, range, floor in Self.near(part, range, search, letters, floor: floor, longer: writtenLength) }
                for hit in near.heap where !had.contains(hit.entry) { found.offer(hit) }
            }
            return cancelled() ? [] : found.sorted
        }
    }

    /// Goes through all names, in pieces small enough that the cores finish together.
    private func run(_ search: Search, _ cancelled: @Sendable () -> Bool, _ look: (Part, Range<Int>, Float) -> Best) -> Best {
        let best = Mutex(Best(search.limit))
        withoutActuallyEscaping(look) { look in
            parts { part in
                nonisolated(unsafe) let (part, look) = (part, look)
                let size = 1 << 15, pieces = (part.count + size - 1) / size
                @Sendable func piece(_ n: Int) {
                    guard !cancelled() else { return }
                    let found = look(part, n * size..<min(part.count, (n + 1) * size), best.withLock { $0.floor })
                    guard !found.heap.isEmpty else { return }
                    best.withLock { best in for hit in found.heap { best.offer(hit) } }
                }
                if pieces < 3 { for n in 0..<pieces { piece(n) } } else { DispatchQueue.concurrentPerform(iterations: pieces, execute: piece) }
            }
        }
        return best.withLock { $0 }
    }

    private static func scan(_ part: Part, _ range: Range<Int>, _ search: Search, word: Int, floor: Float, longer: (UInt32) -> Int, _ best: inout Best) {
        let find = search.words[word], k = find.count
        let end = Int(part.starts[range.upperBound])
        var at = Int(part.starts[range.lowerBound]), i = range.lowerBound
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 1024) { places in
            while at < end {
                let count = files_find(part.text, at, end, find, k, places.baseAddress, 1024, &at)
                for place in places[..<count] {
                    // The entry the place is in: a little further on than the last.
                    if part.starts[i] > place { continue }  // this name's first place has been had
                    if part.starts[i + 1] <= place {
                        var step = 1
                        while i + step < range.upperBound, part.starts[i + step] <= place { i += step; step *= 2 }
                        var high = min(i + step, range.upperBound)
                        while high - i > 1 { let middle = (i + high) / 2; if part.starts[middle] <= place { i = middle } else { high = middle } }
                    }
                    let start = Int(part.starts[i]), name = UnsafeBufferPointer(start: part.text + start, count: Int(part.starts[i + 1]) - start - 1)
                    defer { i += 1 }
                    guard part.flags[i] & Names.gone == 0 else { continue }
                    let parent = part.parents[i], missing = parent == Names.none ? .max >> 1 : search.missing?[Int(parent)] ?? 1
                    if missing >> 31 == 1 { continue }
                    var places = 0, here = 0, top = 0, isAll = true
                    for (n, other) in search.words.enumerated() {
                        let place = n == word ? Self.place(name, other, from: Int(place) - start) : Self.place(name, other)
                        if place > 0 {
                            if n < word { isAll = false; break }
                            places += place; here += 1; top = max(top, place)
                        } else if missing >> UInt32(n) & 1 == 1 { isAll = false; break }
                    }
                    guard isAll, !search.strong || top > Rank.within else { continue }
                    let count = Float(search.words.count), whole = Self.isWhole(name, search.whole)
                    let fit = (whole ? Rank.whole : 0) + (top == Rank.start ? Rank.prefix : top == Rank.word ? Rank.wordStart : 0)
                        + Float(places) / count * Rank.places + Float(here) / count * Rank.inName
                    offer(part, i, search, fit, whole ? .whole : top == Rank.start ? .start : top == Rank.word ? .word : .within, max(floor, best.floor), longer, &best)
                }
            }
        }
    }

    /// Names with a word that is one slip from one that was typed.
    private static func near(_ part: Part, _ range: Range<Int>, _ search: Search, _ letters: [[UInt64]?], floor: Float, longer: (UInt32) -> Int) -> Best {
        var best = Best(search.limit)
        let count = Float(search.words.count)
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 1024) { found in
            // The word with the slip is in the name; the others are where they may be, letter for letter.
            for (n, letters) in letters.enumerated() {
                guard let letters else { continue }
                var at = range.lowerBound
                while at < range.upperBound {
                    let some = files_near_find(part.text, part.starts, at, range.upperBound, letters, search.words[n].count, found.baseAddress, 1024, &at)
                    next: for i in found[..<some].lazy.map(Int.init) where part.flags[i] & Names.gone == 0 {
                        let parent = part.parents[i], missing = parent == Names.none ? .max >> 1 : search.missing?[Int(parent)] ?? 1
                        if missing >> 31 == 1 || missing >> UInt32(n) & 1 == 0 { continue }
                        let start = Int(part.starts[i]), name = UnsafeBufferPointer(start: part.text + start, count: Int(part.starts[i + 1]) - start - 1)
                        var here = 1, places = files_near(name.baseAddress!, name.count, letters, search.words[n].count) == 0 ? Rank.start : Rank.word
                        for (m, word) in search.words.enumerated() where m != n {
                            let place = Self.place(name, word)
                            if place > 0 { places += place; here += 1 } else if missing >> UInt32(m) & 1 == 1 { continue next }
                        }
                        offer(part, i, search, Rank.slip + Float(places) / count * Rank.places + Float(here) / count * Rank.inName, .slip, max(floor, best.floor), longer, &best)
                    }
                }
            }
        }
        return best
    }

    /// Adds what is known of the file to how well its name fits.
    @inline(__always) private static func offer(_ part: Part, _ i: Int, _ search: Search, _ fit: Float, _ match: Match, _ floor: Float, _ longer: (UInt32) -> Int, _ best: inout Best) {
        let start = Int(part.starts[i]), length = Int(part.starts[i + 1]) - start - 1, flags = part.flags[i], parent = part.parents[i], entry = part.base + UInt32(i)
        var score = fit + (parent == Names.none ? 0 : Int(parent) < search.habits.folders.count ? search.habits.folders[Int(parent)] : Rank.place(search.folders[Int(parent)].look))
        // A name that isn't ASCII counts as long as it is written.
        score += logf(Float(1 + (flags & Names.foreign == 0 ? length : longer(entry)))) * Rank.length + Rank.aged(part.times[i], now: search.now)
        if flags & Names.opened != 0, let minute = search.habits.entries[entry] { score += Rank.lift(opened: minute, now: search.now) }
        guard score + search.habits.most >= floor else { return }
        score += flags & Names.folder != 0 ? search.habits.folder : search.habits.kinds[ending(UnsafeBufferPointer(start: part.text + start, count: length))] ?? search.habits.other
        guard score >= floor else { return }
        best.offer(Best.Hit(entry: entry, score: score, match: match))
    }

    /// The best place a word has in a name.
    @inline(__always) private static func place(_ name: UnsafeBufferPointer<UInt8>, _ word: [UInt8], from: Int = 0) -> Int {
        var best = 0, at = from
        let last = name.count - word.count
        next: while at <= last {
            for j in word.indices {
                let c = name[at + j]
                if (c >= 65 && c <= 90 ? c + 32 : c) != word[j] { at += 1; continue next }
            }
            if at == 0 { return Rank.start }
            if files_starts(name.baseAddress!, at) { return Rank.word }
            best = Rank.within; at += 1
        }
        return best
    }

    /// The name as it is or without its ending.
    private static func isWhole(_ name: UnsafeBufferPointer<UInt8>, _ typed: [UInt8]) -> Bool {
        guard name.count >= typed.count, name.count == typed.count || name[typed.count] == 46 && !name[(typed.count + 1)...].contains(46) else { return false }
        return typed.indices.allSatisfy { let c = name[$0]; return (c >= 65 && c <= 90 ? c + 32 : c) == typed[$0] }
    }

    /// For each folder, which of the words are in neither its name nor those above it, a bit each; the top bit for a
    /// folder on a disk that isn't there.
    private func reach(_ words: [[UInt8]], offline: Set<UInt32>) -> [UInt32] {
        let all: UInt32 = UInt32.max >> UInt32(32 - words.count)
        var missing = [UInt32](repeating: 0, count: folders.count)
        for number in folders.indices {
            let entry = folders[number].entry, up = parent(entry)
            var left = up == Self.none ? (offline.contains(entry) ? all | 1 << 31 : all) : missing[Int(up)]
            if left & all != 0 {
                withSearched(entry) { name in
                    for (n, word) in words.enumerated() where left >> UInt32(n) & 1 == 1 && Self.place(name, word) > 0 { left &= ~(1 << UInt32(n)) }
                }
            }
            missing[number] = left
        }
        return missing
    }
}
