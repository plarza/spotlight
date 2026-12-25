import Foundation

enum Snippet {
    /// The line around a match, cut to a little before it and more after,
    /// on whole characters, with its spaces run together.
    static func line(_ raw: UnsafeBufferPointer<UInt8>, at position: Int, length: Int) -> String {
        var start = position, end = min(raw.count, position + length)
        while start > 0, position - start < 50, raw[start - 1] != 10, raw[start - 1] != 13 { start -= 1 }
        while end < raw.count, end - position < 140, raw[end] != 10, raw[end] != 13 { end += 1 }
        while start > 0, start < raw.count, raw[start] & 0xC0 == 0x80 { start -= 1 }
        while end < raw.count, end > 0, raw[end] & 0xC0 == 0x80 { end -= 1 }
        let cutBefore = start > 0 && raw[start - 1] != 10 && raw[start - 1] != 13
        let text = String(decoding: UnsafeBufferPointer(rebasing: raw[start..<end]), as: UTF8.self)
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return cutBefore ? "…" + line : line
    }
}
