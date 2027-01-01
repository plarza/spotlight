import Foundation

/// How well typed text matches a name, from 0 (not at all) to 1 (exactly).
///
/// From strongest to weakest: the whole name, the start of the name, the
/// start of a word in it ("code" in "Visual Studio Code"), the initials
/// ("vsc"), anywhere in it, and finally the letters in order with gaps
/// ("sfri" in "Safari"), which counts for less the more scattered they are.
nonisolated enum Fuzzy {
    /// A name prepared once for matching many times.
    struct Name {
        let text: String
        fileprivate let folded: [UInt16]
        /// Where each word starts.
        fileprivate let wordStarts: [Int]

        init(_ text: String) {
            self.text = text
            let folded = Array(text.folded.utf16)
            self.folded = folded
            var starts: [Int] = []
            var previous: UInt16 = 32
            let original = Array(text.utf16)
            for (index, unit) in folded.enumerated() {
                let isAlnum = Fuzzy.isAlphanumeric(unit)
                let wasAlnum = Fuzzy.isAlphanumeric(previous)
                // A word starts after a separator, or at a capital that
                // follows a lowercase letter ("PowerPoint", "iTerm").
                let upper = index < original.count && original[index] >= 65 && original[index] <= 90
                let prevLower = index > 0 && index - 1 < original.count && original[index - 1] >= 97 && original[index - 1] <= 122
                if isAlnum && (!wasAlnum || (upper && prevLower)) { starts.append(index) }
                previous = unit
            }
            wordStarts = starts
        }
    }

    /// A query prepared once for matching many names.
    struct Query {
        let text: String
        fileprivate let folded: [UInt16]
        var isEmpty: Bool { folded.isEmpty }

        init(_ text: String) {
            self.text = text
            folded = Array(text.trimmed.folded.utf16)
        }
    }

    fileprivate static func isAlphanumeric(_ unit: UInt16) -> Bool {
        (unit >= 48 && unit <= 57) || (unit >= 97 && unit <= 122) || (unit >= 65 && unit <= 90) || unit > 127
    }

    static func score(_ query: Query, _ name: Name) -> Double {
        let q = query.folded, n = name.folded
        guard !q.isEmpty, q.count <= n.count + 1 else { return 0 }
        if q == n { return 1 }
        if n.starts(with: q) { return 0.92 - 0.1 * Double(n.count - q.count) / Double(n.count) }
        // At the start of a word.
        for start in name.wordStarts.dropFirst() where start + q.count <= n.count {
            if n[start..<(start + q.count)].elementsEqual(q) {
                return 0.8 - 0.1 * Double(start) / Double(n.count)
            }
        }
        // The initials, possibly followed by more of the last word.
        if q.count >= 2, name.wordStarts.count >= 2, initials(q, name) { return 0.75 }
        // Anywhere.
        if let found = find(q, in: n) {
            return 0.6 - 0.1 * Double(found) / Double(n.count)
        }
        // In order, with gaps: only for a query long enough to mean it.
        guard q.count >= 4 else { return 0 }
        for start in name.wordStarts where isNear(q, n[start...]) { return start == 0 ? 0.58 : 0.5 }
        return scattered(q, name)
    }

    static func score(_ query: String, _ name: String) -> Double { score(Query(query), Name(name)) }

    private static func find(_ q: [UInt16], in n: [UInt16]) -> Int? {
        guard q.count <= n.count else { return nil }
        let first = q[0]
        var index = 0
        while index <= n.count - q.count {
            if n[index] == first, n[index..<(index + q.count)].elementsEqual(q) { return index }
            index += 1
        }
        return nil
    }

    /// "vsc" for Visual Studio Code, "gc" for Google Chrome.
    private static func initials(_ q: [UInt16], _ name: Name) -> Bool {
        var wi = 0, qi = 0
        let n = name.folded
        while qi < q.count, wi < name.wordStarts.count {
            guard n[name.wordStarts[wi]] == q[qi] else { return false }
            qi += 1
            // The last word may be spelled out further: "vscode".
            var position = name.wordStarts[wi] + 1
            let end = wi + 1 < name.wordStarts.count ? name.wordStarts[wi + 1] : n.count
            if wi == name.wordStarts.count - 1 {
                while qi < q.count, position < end, n[position] == q[qi] { qi += 1; position += 1 }
            }
            wi += 1
        }
        return qi == q.count
    }

    /// Whether text starts with what was typed but for one slip: a letter wrong, missing, too many, or two swapped ("sptoify").
    private static func isNear(_ q: [UInt16], _ n: ArraySlice<UInt16>) -> Bool {
        let first = n.startIndex
        var same = 0
        while same < q.count, same < n.count, q[same] == n[first + same] { same += 1 }
        // The first letter is rarely the wrong one.
        guard same > 0, same < q.count else { return same == q.count }
        func rest(_ i: Int, _ j: Int) -> Bool { q.count - i <= n.count - j && (i..<q.count).allSatisfy { q[$0] == n[first + j + $0 - i] } }
        return rest(same + 1, same + 1) || rest(same, same + 1) || rest(same + 1, same)
            || same + 1 < q.count && same + 1 < n.count && q[same] == n[first + same + 1] && q[same + 1] == n[first + same] && rest(same + 2, same + 2)
    }

    private static func scattered(_ q: [UInt16], _ name: Name) -> Double {
        let n = name.folded
        var qi = 0, gaps = 0, last = -1, atWordStart = 0, word = 0
        for (index, unit) in n.enumerated() where qi < q.count && unit == q[qi] {
            if last >= 0, index != last + 1 { gaps += 1 }
            // Word starts are in order: walk them alongside.
            while word < name.wordStarts.count, name.wordStarts[word] < index { word += 1 }
            if word < name.wordStarts.count, name.wordStarts[word] == index { atWordStart += 1 }
            last = index
            qi += 1
        }
        guard qi == q.count else { return 0 }
        let tightness = 1 - Double(gaps) / Double(q.count)
        let value = 0.2 + 0.2 * tightness + 0.1 * Double(atWordStart) / Double(q.count)
        return value
    }
}
