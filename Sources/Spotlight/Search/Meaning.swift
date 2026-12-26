import Accelerate
import Foundation

/// How near two texts are in what they mean: "make text bigger" and "Zoom In". Each of 29,528 pieces of words has a place among
/// the others, 256 numbers made ahead of time (`Scripts/gen-meaning.py`); a text's is the sum of its pieces'. No model runs:
/// a text takes microseconds.
nonisolated final class Meaning: Sendable {
    static let shared = Meaning()
    typealias Vector = [Float]
    static let width = 256

    private let data: Data
    private let pieces: [Substring.UTF8View: Int32]
    private let rows = 8

    private init() {
        let url = Bundle.main.url(forResource: "meaning", withExtension: "words")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../Resources/meaning.words").standardizedFileURL
        let data = (try? Data(contentsOf: url, options: .alwaysMapped)) ?? Data()
        guard data.count > 8 else { (self.data, pieces) = (Data(), [:]); return }
        let count = data.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
        var pieces: [Substring.UTF8View: Int32] = [:]
        pieces.reserveCapacity(count)
        let text = String(decoding: data[(8 + count * Self.width)...], as: UTF8.self)
        for (n, piece) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() { pieces[piece.utf8] = Int32(n) }
        (self.data, self.pieces) = (data, pieces)
    }

    /// Where a text lies, one long; nil if none of it is known.
    func vector(_ text: some StringProtocol) -> Vector? {
        var sum = Vector(repeating: 0, count: Self.width), found = false
        data.withUnsafeBytes { bytes in
            each(text) { row in
                found = true
                let from = bytes.baseAddress!.advanced(by: rows + Int(row) * Self.width).assumingMemoryBound(to: Int8.self)
                for d in 0..<Self.width { sum[d] += Float(from[d]) }
            }
        }
        guard found else { return nil }
        let length = vDSP.sumOfSquares(sum).squareRoot()
        return length > 0 ? vDSP.divide(sum, length) : nil
    }

    /// Whole words by how common they are: the pieces stand in that order.
    var ranks: [String: Int] {
        var out: [String: Int] = [:]
        for (piece, row) in pieces { let word = String(Substring(piece)); if word.count > 1, word.allSatisfy({ $0.isASCII && $0.isLetter }) { out[word] = Int(row) } }
        for one in ["a", "i"] { out[one] = 0 }
        return out
    }

    static func near(_ a: Vector, _ b: Vector) -> Double { Double(vDSP.dot(a, b)) }

    /// The pieces of a text, the longest known at each place: "zooming" is "zoom" and "##ing".
    private func each(_ text: some StringProtocol, _ body: (Int32) -> Void) {
        let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
        var word = Substring()
        func end() {
            defer { word = Substring() }
            guard !word.isEmpty, word.utf8.count <= 64 else { return }
            var from = word.startIndex, first = true, rows: [Int32] = []
            while from < word.endIndex {
                var to = word.endIndex, row: Int32?
                while to > from {
                    let part = first ? word[from..<to] : Substring("##" + word[from..<to])
                    if let known = pieces[part.utf8] { row = known; break }
                    to = word.index(before: to)
                }
                guard let row else { return }
                rows.append(row); from = to; first = false
            }
            rows.forEach(body)
        }
        for c in plain {
            if c.isLetter || c.isNumber { word.append(c) } else {
                end()
                if !c.isWhitespace, let row = pieces[Substring(String(c)).utf8] { body(row) }
            }
        }
        end()
    }
}

nonisolated extension Substring.UTF8View: @retroactive Hashable {
    public static func == (a: Self, b: Self) -> Bool { a.elementsEqual(b) }
    public func hash(into hasher: inout Hasher) { for byte in self { hasher.combine(byte) } }
}
