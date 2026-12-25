import Foundation

public extension String {
    /// Lower case, without accents, narrow: the form text is compared in.
    var folded: String { folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
}

/// How files found by name are ordered: how the name matches, then short names, shallow folders and recent files
/// first, and libraries and made files last.
enum Rank {
    /// Folders whose files rank lower, by how much. Each counts once.
    private static let lower: [(name: [UInt8], by: Double)] = [("Library", 0.15), ("build", 0.1), ("vendor", 0.1), ("dist", 0.1), ("out", 0.1),
                                                               ("cache", 0.1), ("tmp", 0.1)].map { (Array($0.utf8), $1) }

    /// What each set of those takes away.
    static let penalties: [Double] = (0..<128).map { set in lower.indices.reduce(0) { set >> $1 & 1 == 1 ? $0 + lower[$1].by : $0 } }

    /// How deep a folder's files are and which of those it is in, in one number.
    static func look(_ parent: UInt32, _ name: some Collection<UInt8>) -> UInt32 {
        var look = parent + 1 << 8
        if (3...7).contains(name.count), let bit = lower.firstIndex(where: { $0.name.elementsEqual(name) }) { look |= 1 << UInt32(bit) }
        return look
    }

    static func look(root path: String) -> UInt32 { path.utf8.split(separator: 47).reduce(1 << 8) { look($0, $1) } }

    @inline(__always) static func cost(_ look: UInt32) -> Double { Double(look >> 8) * 0.006 + penalties[Int(look & 127)] }

    /// All of the name, its start, a word in it, or anywhere.
    @inline(__always) static func match(_ name: UnsafePointer<UInt8>, count: Int, at start: Int, length: Int) -> Double {
        if count == length { return 1 }
        if start == 0 { return 0.9 }
        let before = name[start - 1]
        return before == 32 || before == 45 || before == 95 || before == 46 || before == 40 ? 0.8 : 0.6
    }

    /// Up to 0.12 for a file changed in the last 60 days. Both in minutes since 1970.
    @inline(__always) static func recency(_ changed: UInt32, now: Double) -> Double {
        changed == 0 ? 0 : max(0, 0.12 * (1 - (now - Double(changed)) / 1440 / 60))
    }
}

/// The best few of many, the worst of them at hand.
struct Best {
    struct Hit { let entry: UInt32; let score: Double }
    private(set) var heap: [Hit] = []
    let limit: Int

    init(_ limit: Int) { self.limit = limit; heap.reserveCapacity(limit) }

    /// What a hit must beat.
    @inline(__always) var floor: Double { heap.count < limit ? -.infinity : heap[0].score }

    @inline(__always) static func worse(_ a: Hit, _ b: Hit) -> Bool { a.score != b.score ? a.score < b.score : a.entry > b.entry }

    mutating func offer(_ hit: Hit) {
        if heap.count < limit {
            heap.append(hit)
            var i = heap.count - 1
            while i > 0, Self.worse(heap[i], heap[(i - 1) / 2]) { heap.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
        } else if Self.worse(heap[0], hit) {
            heap[0] = hit
            var i = 0
            while true {
                var least = i
                for child in [2 * i + 1, 2 * i + 2] where child < heap.count && Self.worse(heap[child], heap[least]) { least = child }
                if least == i { break }
                heap.swapAt(i, least)
                i = least
            }
        }
    }

    var sorted: [Hit] { heap.sorted { Self.worse($1, $0) } }
}
