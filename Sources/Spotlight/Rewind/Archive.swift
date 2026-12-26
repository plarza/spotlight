import CoreGraphics
import Foundation
import SQLite3

/// A line of text and where it stood in the window, each side from 0 to 1, from the top left.
nonisolated struct Line: Sendable, Equatable { var text: String, box: CGRect }

/// A stay in one window, on one page: what a search finds.
nonisolated struct Visit: Sendable, Identifiable {
    let id: Int64, app: String, path: String, title: String, place: String
    let start: Date, end: Date
    /// The picture to show of it.
    let frame: Int64
}

/// What was seen: which window and when, each line of it once a stay, and what it was about. Found by its words (SQLite's
/// index) and by its meaning, the two put together by how high it stands in each.
nonisolated final class Archive {
    private var db: OpaquePointer?
    let folder: URL
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init?(_ folder: URL) {
        self.folder = folder
        guard sqlite3_open_v2(folder.appendingPathComponent("rewind.db").path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { return nil }
        for step in ["PRAGMA journal_mode=WAL", "PRAGMA synchronous=NORMAL", "PRAGMA auto_vacuum=INCREMENTAL", "PRAGMA busy_timeout=2000",
                     "CREATE TABLE IF NOT EXISTS visits(id INTEGER PRIMARY KEY, app TEXT, path TEXT, title TEXT, place TEXT, start REAL, stop REAL)",
                     "CREATE INDEX IF NOT EXISTS visits_stop ON visits(stop)",
                     "CREATE TABLE IF NOT EXISTS frames(id INTEGER PRIMARY KEY, visit INTEGER, time REAL, file INTEGER, offset INTEGER, length INTEGER, head INTEGER, whole INTEGER, lines BLOB, meaning BLOB)",
                     "CREATE INDEX IF NOT EXISTS frames_visit ON frames(visit)", "CREATE INDEX IF NOT EXISTS frames_whole ON frames(whole)", "CREATE INDEX IF NOT EXISTS frames_file ON frames(file)",
                     "CREATE VIRTUAL TABLE IF NOT EXISTS said USING fts5(text, content='', contentless_delete=1, prefix='2 3', tokenize='unicode61 remove_diacritics 2')"] {
            guard run(step) else { return nil }
        }
        chmod(folder.appendingPathComponent("rewind.db").path, 0o600)
    }
    deinit { sqlite3_close_v2(db) }

    // MARK: SQL

    private enum Value { case int(Int64), real(Double), text(String), blob(Data), null }
    @discardableResult private func run(_ sql: String, _ values: [Value] = [], _ row: (OpaquePointer) -> Void = { _ in }) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        for (n, value) in values.enumerated() {
            let at = Int32(n + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(statement, at, v)
            case .real(let v): sqlite3_bind_double(statement, at, v)
            case .text(let v): sqlite3_bind_text(statement, at, v, -1, Self.transient)
            case .blob(let v): _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, at, $0.baseAddress, Int32(v.count), Self.transient) }
            case .null: sqlite3_bind_null(statement, at)
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return true
            default: return false
            }
        }
    }
    private static func text(_ s: OpaquePointer, _ n: Int32) -> String { sqlite3_column_text(s, n).map { String(cString: $0) } ?? "" }
    private static func blob(_ s: OpaquePointer, _ n: Int32) -> Data { sqlite3_column_blob(s, n).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(s, n))) } ?? Data() }
    private var lastID: Int64 { sqlite3_last_insert_rowid(db) }

    // MARK: Keeping

    func begin(app: String, path: String, title: String, place: String, at: Date) -> Int64 {
        run("INSERT INTO visits(app, path, title, place, start, stop) VALUES(?, ?, ?, ?, ?, ?)", [.text(app), .text(path), .text(title), .text(place), .real(at.timeIntervalSince1970), .real(at.timeIntervalSince1970)])
        return lastID
    }
    func stay(_ visit: Int64, until: Date) { run("UPDATE visits SET stop = ? WHERE id = ?", [.real(until.timeIntervalSince1970), .int(visit)]) }

    /// `new`: the lines not seen in this stay before; only those are searched for. `whole`: the picture this one builds on.
    @discardableResult func add(visit: Int64, at: Date, picture: Film.Place?, whole: Int64?, lines: [Line], new: String, title: String) -> Int64 {
        run("BEGIN IMMEDIATE")
        run("INSERT INTO frames(visit, time, file, offset, length, head, whole, lines, meaning) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [.int(visit), .real(at.timeIntervalSince1970), picture.map { .int(Int64($0.file)) } ?? .null, .int(Int64(picture?.offset ?? 0)), .int(Int64(picture?.length ?? 0)), .int(Int64(picture?.head ?? 0)),
             whole.map(Value.int) ?? .null, .blob(Self.pack(lines)), Self.meanings(title, new).map(Value.blob) ?? .null])
        let id = lastID
        if picture != nil, whole == nil { run("UPDATE frames SET whole = id WHERE id = ?", [.int(id)]) }
        if !new.isEmpty { run("INSERT INTO said(rowid, text) VALUES(?, ?)", [.int(id), .text(title + "\n" + new)]) }
        run("COMMIT")
        return id
    }

    /// What the title means, and each part of some forty words: a page about many things is found by any of them.
    private static func meanings(_ title: String, _ text: String) -> Data? {
        var parts = [title], part = "", count = 0
        for line in text.split(separator: "\n") {
            part += line + " "; count += line.split(separator: " ").count
            if count >= 40 { parts.append(part); (part, count) = ("", 0) }
            if parts.count == 8 { break }
        }
        if count > 2 { parts.append(part) }
        let all = parts.compactMap { small(Meaning.shared.vector($0)) }
        return all.isEmpty ? nil : all.reduce(Data(), +)
    }

    private static func small(_ v: Meaning.Vector?) -> Data? { v.map { v in Data(v.map { UInt8(bitPattern: Int8(max(-127, min(127, ($0 * 256).rounded())))) }) } }

    /// The lines as they lie: four numbers of two bytes each, then the text, pressed together.
    private static func pack(_ lines: [Line]) -> Data {
        var out = Data()
        withUnsafeBytes(of: UInt32(lines.count).littleEndian) { out.append(contentsOf: $0) }
        for line in lines { for side in [line.box.minX, line.box.minY, line.box.width, line.box.height] { withUnsafeBytes(of: UInt16(max(0, min(1, side)) * 65535).littleEndian) { out.append(contentsOf: $0) } } }
        out.append(Data(lines.map { $0.text.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\n").utf8))
        return (try? (out as NSData).compressed(using: .lzfse) as Data) ?? Data()
    }
    private static func unpack(_ data: Data) -> [Line] {
        guard let plain = try? (data as NSData).decompressed(using: .lzfse) as Data, plain.count >= 4 else { return [] }
        return plain.withUnsafeBytes { bytes in
            let count = Int(bytes.loadUnaligned(as: UInt32.self)), from = 4 + count * 8
            guard from <= bytes.count else { return [] }
            let text = String(decoding: bytes[from...], as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            guard text.count >= count else { return [] }
            return (0..<count).map { n in
                func side(_ k: Int) -> CGFloat { CGFloat(bytes.loadUnaligned(fromByteOffset: 4 + n * 8 + k * 2, as: UInt16.self)) / 65535 }
                return Line(text: String(text[n]), box: CGRect(x: side(0), y: side(1), width: side(2), height: side(3)))
            }
        }
    }

    // MARK: Finding

    private static let visit = "SELECT v.id, v.app, v.path, v.title, v.place, v.start, v.stop, "
    private static func visit(_ s: OpaquePointer) -> Visit {
        Visit(id: sqlite3_column_int64(s, 0), app: text(s, 1), path: text(s, 2), title: text(s, 3), place: text(s, 4), start: Date(timeIntervalSince1970: sqlite3_column_double(s, 5)),
              end: Date(timeIntervalSince1970: sqlite3_column_double(s, 6)), frame: sqlite3_column_int64(s, 7))
    }

    func recent(_ limit: Int) -> [Visit] {
        var out: [Visit] = []
        run(Self.visit + "(SELECT max(id) FROM frames WHERE visit = v.id) FROM visits v WHERE EXISTS(SELECT 1 FROM frames WHERE visit = v.id) ORDER BY v.stop DESC LIMIT ?", [.int(Int64(limit))]) { out.append(Self.visit($0)) }
        return out
    }

    /// `meant`: stays nearest in meaning, from the model where there is one; else what this archive knows of words.
    func find(_ text: String, limit: Int, meant: [Int64]? = nil, exactly: Bool = false) -> [Visit] {
        let words = text.folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return [] }
        var said: [Int64] = []
        func look(_ joined: String) { run("SELECT rowid FROM said WHERE said MATCH ? ORDER BY rank LIMIT 256", [.text(joined)]) { said.append(sqlite3_column_int64($0, 0)) } }
        let each = words.map { "\"\($0)\"*" }
        look(each.joined(separator: " AND "))
        // Not all of it stood anywhere: whatever has most of it.
        if exactly { if said.isEmpty { return [] } } else if said.isEmpty, words.count > 1 { look(each.filter { $0.count > 5 }.joined(separator: " OR ")) }
        // The place in each of the two orders, not the scores: those can't be compared.
        var score: [Int64: Double] = [:]
        for (n, id) in said.enumerated() { score[id, default: 0] += 1 / Double(32 + n) }
        if let meant {
            // By stays, while the words are by looks: the look of a stay that has the words, or its last.
            for (n, visit) in meant.enumerated() {
                var id: Int64 = 0
                run("SELECT max(id) FROM frames WHERE visit = ?", [.int(visit)]) { id = sqlite3_column_int64($0, 0) }
                if id > 0 { score[id, default: 0] += 1 / Double(32 + n) }
            }
        } else if !exactly { for (n, id) in near(text, 128).enumerated() { score[id, default: 0] += (said.isEmpty ? 1 : 0.5) / Double(32 + n) } }
        var out: [Visit] = [], seen: Set<Int64> = []
        for (id, _) in score.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key > $1.key }) {
            run(Self.visit + "f.id FROM frames f JOIN visits v ON v.id = f.visit WHERE f.id = ?", [.int(id)]) { s in let one = Self.visit(s); if seen.insert(one.id).inserted { out.append(one) } }
            if out.count >= limit { break }
        }
        return out
    }

    /// Every meaning there is, one after another in memory while he searches: a hundred thousand are looked through in a few milliseconds.
    private var ids: [Int64] = [], all: [Int8] = []
    func forgetMeanings() { ids = []; all = [] }

    private func near(_ text: String, _ limit: Int) -> [Int64] {
        guard let wanted = Meaning.shared.vector(text) else { return [] }
        run("SELECT id, meaning FROM frames WHERE id > ? AND meaning IS NOT NULL", [.int(ids.last ?? 0)]) { s in
            let count = Int(sqlite3_column_bytes(s, 1)) / Meaning.width
            guard count > 0, let bytes = sqlite3_column_blob(s, 1) else { return }
            ids.append(contentsOf: repeatElement(sqlite3_column_int64(s, 0), count: count))
            all.append(contentsOf: UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Int8.self), count: count * Meaning.width))
        }
        let query = wanted.map { Int32(($0 * 256).rounded()) }, width = Meaning.width
        var best: [(Int64, Int32)] = []
        all.withUnsafeBufferPointer { all in
            query.withUnsafeBufferPointer { query in
                for n in ids.indices {
                    var sum: Int32 = 0
                    let from = n * width
                    for d in 0..<width { sum &+= query[d] &* Int32(all[from + d]) }
                    // About a third of the way to the same meaning; less is chance.
                    if sum > 65536 * 5 / 16 { best.append((ids[n], sum)) }
                }
            }
        }
        var there: Set<Int64> = [], out: [Int64] = []
        for (id, _) in best.sorted(by: { $0.1 > $1.1 }) where there.insert(id).inserted { out.append(id); if out.count == limit { break } }
        return out
    }

    /// Stays that are over, the newest first, to be read for what they were about.
    func stays(before: Date, limit: Int) -> [(id: Int64, title: String, stop: Double)] {
        var out: [(Int64, String, Double)] = []
        run("SELECT id, title, stop FROM visits WHERE stop < ? ORDER BY stop DESC LIMIT ?", [.real(before.timeIntervalSince1970), .int(Int64(limit))]) { out.append((sqlite3_column_int64($0, 0), Self.text($0, 1), sqlite3_column_double($0, 2))) }
        return out
    }
    /// What stood there in a stay, each line once, from up to eight looks at it.
    func words(of visit: Int64) -> String {
        var frames: [Int64] = [], seen: Set<String> = [], out: [String] = []
        run("SELECT id FROM frames WHERE visit = ? ORDER BY id", [.int(visit)]) { frames.append(sqlite3_column_int64($0, 0)) }
        let step = max(1, (frames.count + 7) / 8)
        for n in stride(from: 0, to: frames.count, by: step) { for line in lines(frames[n]) where line.text.count > 3 && seen.insert(line.text.folded).inserted { out.append(line.text) } }
        return out.joined(separator: "\n")
    }
    func visits(_ ids: [Int64]) -> [Visit] {
        var out: [Visit] = []
        for id in ids { run(Self.visit + "(SELECT max(id) FROM frames WHERE visit = v.id) FROM visits v WHERE v.id = ? AND EXISTS(SELECT 1 FROM frames WHERE visit = v.id)", [.int(id)]) { out.append(Self.visit($0)) } }
        return out
    }

    func lines(_ frame: Int64) -> [Line] {
        var out: [Line] = []
        run("SELECT lines FROM frames WHERE id = ?", [.int(frame)]) { out = Self.unpack(Self.blob($0, 0)) }
        return out
    }

    /// The pictures from the whole one to this.
    func run(to frame: Int64) -> [Film.Place] {
        var out: [Film.Place] = []
        run("SELECT file, offset, length, head FROM frames WHERE whole = (SELECT whole FROM frames WHERE id = ?1) AND id <= ?1 AND file IS NOT NULL ORDER BY id", [.int(frame)]) { s in
            out.append(Film.Place(file: Int(sqlite3_column_int64(s, 0)), offset: Int(sqlite3_column_int64(s, 1)), length: Int(sqlite3_column_int64(s, 2)), head: Int(sqlite3_column_int64(s, 3)), isKey: sqlite3_column_int64(s, 3) > 0))
        }
        return out
    }

    // MARK: Forgetting

    /// A file of film has gone: what was read in it stays.
    func lost(_ file: Int) { run("UPDATE frames SET file = NULL, whole = NULL WHERE file = ?", [.int(Int64(file))]) }

    /// Takes stays out, and says where their pictures lie, to be written over. Pictures made on top of those can't be shown
    /// without them and go too.
    func forget(visits: [Int64]) -> [Film.Place] {
        var gone: [Film.Place] = []
        run("BEGIN IMMEDIATE")
        for id in visits {
            run("SELECT file, offset, length FROM frames WHERE visit = ? AND file IS NOT NULL", [.int(id)]) { s in
                gone.append(Film.Place(file: Int(sqlite3_column_int64(s, 0)), offset: Int(sqlite3_column_int64(s, 1)), length: Int(sqlite3_column_int64(s, 2)), head: 0, isKey: false))
            }
            run("UPDATE frames SET file = NULL WHERE EXISTS(SELECT 1 FROM frames g WHERE g.visit = ? AND g.whole = frames.whole AND g.id < frames.id)", [.int(id)])
            run("DELETE FROM said WHERE rowid IN (SELECT id FROM frames WHERE visit = ?)", [.int(id)])
            run("DELETE FROM frames WHERE visit = ?", [.int(id)])
            run("DELETE FROM visits WHERE id = ?", [.int(id)])
        }
        run("COMMIT"); forgetMeanings()
        return gone
    }
    func since(_ date: Date) -> [Int64] { var out: [Int64] = []; run("SELECT id FROM visits WHERE stop >= ?", [.real(date.timeIntervalSince1970)]) { out.append(sqlite3_column_int64($0, 0)) }; return out }
    func oldest(_ count: Int) -> [Int64] { var out: [Int64] = []; run("SELECT id FROM visits ORDER BY stop LIMIT ?", [.int(Int64(count))]) { out.append(sqlite3_column_int64($0, 0)) }; return out }
    func tidy() { run("PRAGMA incremental_vacuum(1024)") }
    var count: (visits: Int, frames: Int) {
        var out = (0, 0)
        run("SELECT (SELECT count(*) FROM visits), (SELECT count(*) FROM frames)") { out = (Int(sqlite3_column_int64($0, 0)), Int(sqlite3_column_int64($0, 1))) }
        return out
    }
}
