import Foundation

public extension String {
    /// Lower case, without accents, narrow: the form text is compared in.
    var folded: String { folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }
}

/// How files found by name are ordered: how likely it is that this is the one meant, as the sum of what speaks for it.
///
/// The numbers are fitted, not chosen: macOS notes when a file was last opened, and each file its owner opened, searched for
/// by parts of its name among 80,000 others, was to come first (`docs/architecture.md`). What tells one person's files
/// apart isn't in them but in `Habits`, which are worked out on the Mac itself.
enum Rank {
    /// Where a word stands in the name: nowhere but in the path, inside a word, at the start of a word, at the start of the name.
    static let within = 1, word = 2, start = 3
    /// All of the name that was typed is the name, with or without its ending; a word at its start, or at the start of a word.
    static let whole: Float = 0.74, prefix: Float = 1.36, wordStart: Float = 1.37
    /// The words' places, taken together, and how many of them are in the name itself and not only in its folders.
    static let places: Float = 3.85 / 3, inName: Float = 1.8
    /// For each folder it lies deeper, for lying among made things, for each time longer the name and older the file is.
    static let depth: Float = -0.78, made: Float = -1.13, length: Float = -0.53, age: Float = -0.12
    /// How often files of its kind, and of its project, are opened; how many there are in the project.
    static let kind: Float = 0.43, habit: Float = 0.57, crowd: Float = -0.43
    /// Recent work fades over a day, longer-term familiarity over 64 days.
    static let opened: Float = 1
    /// On a server or inside a Linux machine: after everything on this Mac.
    static let far: Float = -1024
    /// Found in spite of a slip.
    static let slip: Float = -2

    /// Folders whose files tools make.
    private static let lower: [[UInt8]] = ["Library", "build", "vendor", "dist", "out", "cache", "tmp"].map { Array($0.utf8) }

    /// How deep a folder's files are and which of those it is in, in one number.
    static func look(_ parent: UInt32, _ name: some Collection<UInt8>) -> UInt32 {
        var look = (parent >> 8 + 1) << 8 | parent & 255
        if (3...7).contains(name.count), let bit = lower.firstIndex(where: { $0.elementsEqual(name) }) { look |= 1 << UInt32(bit) }
        return look
    }

    static func look(root path: String) -> UInt32 { path.utf8.split(separator: 47).reduce(1 << 8) { look($0, $1) } }

    /// What is known of a folder from where it lies alone.
    @inline(__always) static func place(_ look: UInt32) -> Float { Float(look >> 8) * depth + (look & 255 != 0 ? made : 0) }

    /// How old a file is, both in minutes since 1970.
    @inline(__always) static func aged(_ changed: UInt32, now: Float64) -> Float {
        logf(1 + (changed == 0 ? 2048 : max(0, Float(now - Double(changed)) / 1440))) * age
    }

    static func lift(opened minute: UInt32, now: Double) -> Float {
        let days = max(0, Float(now - Double(minute)) / 1440)
        return opened + exp2f(-days / 64) + exp2f(-days)
    }
}

/// The best few of many, the worst of them at hand.
struct Best {
    struct Hit { let entry: UInt32; let score: Float; var match = Match.within }
    private(set) var heap: [Hit] = []
    let limit: Int

    init(_ limit: Int) { self.limit = limit; heap.reserveCapacity(limit) }

    /// What a hit must beat.
    @inline(__always) var floor: Float { heap.count < limit ? -.infinity : heap[0].score }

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

/// How a name was found, best last.
public enum Match: UInt8, Sendable, Comparable {
    case slip, within, word, start, whole
    public static func < (a: Match, b: Match) -> Bool { a.rawValue < b.rawValue }
}
