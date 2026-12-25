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

    struct Found { let entry: UInt32; let score: Double }

    /// The best matches for what is typed. Several words narrow it down: the last is in the name, the others anywhere
    /// in the path. Every name is looked at, by several cores at once, and every match is scored: nothing is left out
    /// because there were many. `strong`: only names that start with the text or have a word that does.
    ///
    /// - Parameter offline: roots whose disk isn't there now.
    func search(_ typed: String, limit: Int, strong: Bool, offline: Set<UInt32> = [], now: Date = Date(), cancelled: @Sendable () -> Bool) -> [Found] {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines).folded.split(separator: " ").map { Array($0.utf8) }
        guard let last = words.last, last.count <= 255 else { return [] }
        let minutes = now.timeIntervalSince1970 / 60
        let others = Array(words.dropLast())
        // Folders whose files may be found: those on a disk that is there, with the other words in their path.
        let within = others.isEmpty && offline.isEmpty ? nil : reach(others, offline: offline)
        let best = Mutex(Best(limit))
        folders.withUnsafeBufferPointer { folders in
            nonisolated(unsafe) let folders = folders
            parts { part in
                nonisolated(unsafe) let part = part
                // Pieces small enough that the cores finish together.
                let size = 1 << 15, pieces = (part.count + size - 1) / size
                func piece(_ n: Int) {
                    guard !cancelled() else { return }
                    let found = Self.scan(part, n * size..<min(part.count, (n + 1) * size), for: last, others: others, folders: folders, within: within,
                                          limit: limit, strong: strong, now: minutes, floor: best.withLock { $0.floor }, longer: writtenLength)
                    guard !found.isEmpty else { return }
                    best.withLock { best in
                        for hit in found { best.offer(hit) }
                    }
                }
                if pieces < 3 { for n in 0..<pieces { piece(n) } } else { DispatchQueue.concurrentPerform(iterations: pieces, execute: piece) }
            }
        }
        return cancelled() ? [] : best.withLock { $0.sorted.map { Found(entry: $0.entry, score: $0.score) } }
    }

    private static func scan(_ part: Part, _ range: Range<Int>, for find: [UInt8], others: [[UInt8]], folders: UnsafeBufferPointer<Folder>,
                             within: [UInt32]?, limit: Int, strong: Bool, now: Double, floor: Double, longer: (UInt32) -> Int) -> [Best.Hit] {
        var best = Best(limit)
        let k = find.count
        let end = Int(part.starts[range.upperBound])
        var at = Int(part.starts[range.lowerBound]), i = range.lowerBound
        withUnsafeTemporaryAllocation(of: UInt32.self, capacity: 1024) { places in
            while at < end {
                let count = files_find(part.text, at, end, find, k, places.baseAddress, 1024, &at)
                for place in places[..<count] {
                    // The entry the place is in: a little further on than the last.
                    if part.starts[i + 1] <= place {
                        var step = 1
                        while i + step < range.upperBound, part.starts[i + step] <= place { i += step; step *= 2 }
                        var high = min(i + step, range.upperBound)
                        while high - i > 1 { let middle = (i + high) / 2; if part.starts[middle] <= place { i = middle } else { high = middle } }
                    } else if part.starts[i] > place {
                        continue  // this name's first place has been had
                    }
                    let start = Int(part.starts[i]), length = Int(part.starts[i + 1]) - start - 1
                    defer { i += 1 }
                    let flags = part.flags[i]
                    guard flags & Names.gone == 0 else { continue }
                    let match = Rank.match(part.text + start, count: length, at: Int(place) - start, length: k)
                    if strong, match < 0.8 { continue }
                    let parent = part.parents[i]
                    var cost = 0.0
                    if parent == Names.none {
                        cost = Double(UnsafeBufferPointer(start: part.text + start, count: length).split(separator: 47).count) * 0.006
                    } else {
                        cost = Rank.cost(folders[Int(parent)].look)
                    }
                    // A name that isn't ASCII counts as long as it is written.
                    let written = flags & Names.foreign == 0 ? length : longer(part.base + UInt32(i))
                    let score = match - Double(written - k) * 0.004 - cost + Rank.recency(part.times[i], now: now)
                    guard score > floor, score >= best.floor else { continue }
                    if let within, parent != Names.none, case let missing = within[Int(parent)], missing != 0 {
                        if missing >> 31 == 1 { continue }
                        // Words the folders don't have may be in the name itself.
                        let name = UnsafeBufferPointer(start: part.text + start, count: length)
                        guard others.indices.allSatisfy({ missing >> UInt32($0) & 1 == 0 || Names.holds(name, others[$0]) }) else { continue }
                    }
                    best.offer(Best.Hit(entry: part.base + UInt32(i), score: score))
                }
            }
        }
        return best.heap
    }

    static func holds(_ name: UnsafeBufferPointer<UInt8>, _ word: [UInt8]) -> Bool {
        guard name.count >= word.count, !word.isEmpty else { return false }
        return (0...name.count - word.count).contains { at in
            word.indices.allSatisfy { j in
                let c = name[at + j]
                return (c >= 65 && c <= 90 ? c + 32 : c) == word[j]
            }
        }
    }

    /// For each folder, which of the words are in neither its name nor those above it, a bit each; the top bit for a
    /// folder on a disk that isn't there.
    private func reach(_ words: [[UInt8]], offline: Set<UInt32>) -> [UInt32] {
        let words = Array(words.prefix(31)), all: UInt32 = words.isEmpty ? 0 : UInt32.max >> UInt32(32 - words.count)
        var missing = [UInt32](repeating: 0, count: folders.count)
        for number in folders.indices {
            let entry = folders[number].entry, up = parent(entry)
            var left = up == Self.none ? (offline.contains(entry) ? all | 1 << 31 : all) : missing[Int(up)]
            if left & all != 0 {
                withSearched(entry) { name in
                    for (n, word) in words.enumerated() where left >> UInt32(n) & 1 == 1 && Self.holds(name, word) { left &= ~(1 << UInt32(n)) }
                }
            }
            missing[number] = left
        }
        return missing
    }
}
