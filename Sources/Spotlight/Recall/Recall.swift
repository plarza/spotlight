import AppKit
import Foundation
import IOKit.ps
import SQLite3

/// What everything kept on this Mac is about: documents, clips, Rewind and what was dictated, in one place, found by meaning.
/// It holds a few lines of each and where it is; the things themselves stay where they are, and what is deleted there goes here too.
actor Recall {
    static let shared = Recall(Store.folder("Recall"))
    enum Source: Int, Sendable, CaseIterable { case file, clip, rewind, said }

    /// Something to know: where it is, how it was when it was read, and how to read it.
    struct Thing: Sendable { let source: Source, key: String, stamp: String, title: String?; let text: @Sendable () async -> String? }
    struct Found: Sendable { let source: Source, key: String, part: String, near: Double }

    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ folder: URL) {
        let file = folder.appendingPathComponent("recall.db").path
        guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { db = nil; return }
        // A page let go of is written over: what was deleted isn't left lying in the file.
        for step in ["PRAGMA secure_delete=ON", "PRAGMA journal_mode=WAL", "PRAGMA synchronous=NORMAL", "PRAGMA busy_timeout=2000",
                     "CREATE TABLE IF NOT EXISTS things(id INTEGER PRIMARY KEY, source INTEGER, key TEXT, stamp TEXT, UNIQUE(source, key))",
                     "CREATE TABLE IF NOT EXISTS parts(id INTEGER PRIMARY KEY, thing INTEGER, text TEXT, meaning BLOB)", "CREATE INDEX IF NOT EXISTS parts_thing ON parts(thing)"] { Self.run(db, step) }
        chmod(file, 0o600)
    }

    private enum Value { case int(Int64), text(String), blob([Int8]) }
    @discardableResult private static func run(_ db: OpaquePointer?, _ sql: String, _ values: [Value] = [], _ row: (OpaquePointer) -> Void = { _ in }) -> Bool {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        for (n, value) in values.enumerated() {
            switch value {
            case .int(let v): sqlite3_bind_int64(statement, Int32(n + 1), v)
            case .text(let v): sqlite3_bind_text(statement, Int32(n + 1), v, -1, transient)
            case .blob(let v): _ = v.withUnsafeBytes { sqlite3_bind_blob(statement, Int32(n + 1), $0.baseAddress, Int32($0.count), transient) }
            }
        }
        while true { switch sqlite3_step(statement) { case SQLITE_ROW: row(statement); case SQLITE_DONE: return true; default: return false } }
    }
    private static func text(_ s: OpaquePointer, _ n: Int32) -> String { sqlite3_column_text(s, n).map { String(cString: $0) } ?? "" }

    // MARK: Keeping

    /// What is known of a source, and how it was.
    func known(_ source: Source) -> [String: String] {
        var out: [String: String] = [:]
        Self.run(db, "SELECT key, stamp FROM things WHERE source = ?", [.int(Int64(source.rawValue))]) { out[Self.text($0, 0)] = Self.text($0, 1) }
        return out
    }

    func forget(_ source: Source, _ keys: [String]) {
        guard !keys.isEmpty else { return }
        Self.run(db, "BEGIN IMMEDIATE")
        for key in keys {
            Self.run(db, "DELETE FROM parts WHERE thing IN (SELECT id FROM things WHERE source = ? AND key = ?)", [.int(Int64(source.rawValue)), .text(key)])
            Self.run(db, "DELETE FROM things WHERE source = ? AND key = ?", [.int(Int64(source.rawValue)), .text(key)])
        }
        Self.run(db, "COMMIT")
        dropAll()
    }

    func forgetAll() { Self.run(db, "DELETE FROM parts"); Self.run(db, "DELETE FROM things"); Self.run(db, "VACUUM"); dropAll() }

    /// Reads a thing and keeps what it's about. False if the model isn't to be had.
    func learn(_ thing: Thing, most: Int) async -> Bool {
        let text = await thing.text() ?? ""
        var made: [(String, [Int8])] = []
        for part in Self.parts(text, most: most) {
            guard let meaning = await Embedder.shared.thing(part, title: thing.title) else { return false }
            made.append((String(part.prefix(400)), meaning))
        }
        Self.run(db, "BEGIN IMMEDIATE")
        Self.run(db, "DELETE FROM parts WHERE thing IN (SELECT id FROM things WHERE source = ? AND key = ?)", [.int(Int64(thing.source.rawValue)), .text(thing.key)])
        Self.run(db, "INSERT INTO things(source, key, stamp) VALUES(?, ?, ?) ON CONFLICT(source, key) DO UPDATE SET stamp = excluded.stamp", [.int(Int64(thing.source.rawValue)), .text(thing.key), .text(thing.stamp)])
        var id: Int64 = 0
        Self.run(db, "SELECT id FROM things WHERE source = ? AND key = ?", [.int(Int64(thing.source.rawValue)), .text(thing.key)]) { id = sqlite3_column_int64($0, 0) }
        for (text, meaning) in made { Self.run(db, "INSERT INTO parts(thing, text, meaning) VALUES(?, ?, ?)", [.int(id), .text(text), .blob(meaning)]) }
        Self.run(db, "COMMIT")
        changed = true
        return true
    }

    /// Some 160 words each, cut between lines or sentences where it can be.
    nonisolated static func parts(_ text: String, most: Int) -> [String] {
        var out: [String] = [], part = "", count = 0
        func end() { let done = part.trimmed; if done.contains(where: \.isLetter), done.count > 2 { out.append(done) }; (part, count) = ("", 0) }
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { sentence, _, _, stop in
            guard let sentence else { return }
            var rest = sentence.split(whereSeparator: \.isWhitespace)[...]
            while !rest.isEmpty {
                let room = 160 - count, take = rest.prefix(max(rest.count <= room ? room : count == 0 ? 160 : 0, 0))
                if take.isEmpty { end(); if out.count >= most { break }; continue }
                part += take.joined(separator: " ") + (sentence.last?.isNewline == true ? "\n" : " "); count += take.count
                rest = rest.dropFirst(take.count)
                if count >= 160 { end() }
                if out.count >= most { break }
            }
            if out.count >= most { stop = true }
        }
        if out.count < most { end() }
        return out
    }

    var count: Int { var n = 0; Self.run(db, "SELECT count(*) FROM things") { n = Int(sqlite3_column_int64($0, 0)) }; return n }

    // MARK: Finding

    /// Every meaning, one after another, while something is searched for; a hundred thousand are gone through in milliseconds.
    private var all: [Int8] = [], ids: [Int64] = [], sources: [UInt8] = [], owners: [Int64] = [], changed = true
    private var leaving: Task<Void, Never>?
    private func dropAll() { (all, ids, sources, owners) = ([], [], [], []); changed = true }

    private func gather() {
        guard changed else { return }
        dropAll(); changed = false
        Self.run(db, "SELECT p.id, t.source, t.id, p.meaning FROM parts p JOIN things t ON t.id = p.thing") { s in
            guard sqlite3_column_bytes(s, 3) == Embedder.width, let bytes = sqlite3_column_blob(s, 3) else { return }
            ids.append(sqlite3_column_int64(s, 0)); sources.append(UInt8(sqlite3_column_int(s, 1))); owners.append(sqlite3_column_int64(s, 2))
            all.append(contentsOf: UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Int8.self), count: Embedder.width))
        }
    }

    /// The things nearest in meaning, best first, each by its nearest part.
    func find(_ text: String, in wanted: Set<Source> = Set(Source.allCases), limit: Int = 64, least: Double = 0.34) async -> [Found] {
        guard let query = await Embedder.shared.query(text)?.map(Int32.init), !Task.isCancelled else { return [] }
        gather()
        leaving?.cancel()
        leaving = Task { guard (try? await Task.sleep(for: .seconds(64))) != nil else { return }; self.dropAll() }
        let width = Embedder.width, floor = Int32(least * 65536), masks = Source.allCases.map { wanted.contains($0) }
        var best: [Int64: (row: Int, near: Int32)] = [:]
        all.withUnsafeBufferPointer { all in query.withUnsafeBufferPointer { query in
            for n in ids.indices where masks[Int(sources[n])] {
                var sum: Int32 = 0
                let from = n * width
                for d in 0..<width { sum &+= query[d] &* Int32(all[from + d]) }
                if sum > floor, sum > best[owners[n]]?.near ?? 0 { best[owners[n]] = (n, sum) }
            }
        } }
        return best.values.sorted { $0.near > $1.near }.prefix(limit).compactMap { row, near in
            var found: Found?
            Self.run(db, "SELECT t.source, t.key, p.text FROM parts p JOIN things t ON t.id = p.thing WHERE p.id = ?", [.int(ids[row])]) { s in
                found = Source(rawValue: Int(sqlite3_column_int(s, 0))).map { Found(source: $0, key: Self.text(s, 1), part: Self.text(s, 2), near: Double(near) / 65536) }
            }
            return found
        }
    }
}

/// Keeps `Recall` in step with what there is: a little at a time, and never while he waits for something else.
@Observable final class RecallFeature: Feature {
    static let shared = RecallFeature()
    let setting = Pref.recall, needsAccessibility = false
    /// Things still to be read.
    private(set) var left = 0
    private(set) var isReady = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var filesAt = Date.distantPast

    func start() {
        guard work == nil else { return }
        work = Task(priority: .utility) {
            while !Task.isCancelled {
                if SpeechModels.shared[Embedder.model] == .there { await self.round() }
                try? await Task.sleep(for: .seconds(64), tolerance: .seconds(16))
            }
        }
    }
    /// The model has just come: now, not in a minute.
    func again() { work?.cancel(); work = nil; if Pref.recall.value { start() } }
    func stop() { work?.cancel(); work = nil; left = 0; Task { await Embedder.shared.free() } }

    /// A clip, a stay or a dictation that was deleted is forgotten at once, not with the next round.
    func deleted(_ source: Recall.Source, _ keys: [String]) { guard !keys.isEmpty else { return }; Task { await Recall.shared.forget(source, keys) } }

    /// Much to read waits for the charger; a few things don't.
    private func mayWork(_ left: Int) -> Bool {
        guard !Launcher.shared.isVisible, !DictationState.isOn, !DictationState.isWorking, ProcessInfo.processInfo.thermalState.rawValue <= ProcessInfo.ThermalState.fair.rawValue else { return false }
        return left <= 32 || Self.isPluggedIn && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }
    private static var isPluggedIn: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let kind = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return true }
        return kind == kIOPSACPowerValue
    }

    private func round() async {
        var due = await Self.due(.clip, Self.clips()) + Self.due(.said, Self.said())
        if Pref.rewind.value { due += await Self.due(.rewind, Rewind.shared.stays()) }
        // Looking at every document's date takes a moment: four times an hour.
        if FileIndex.shared.isSearchable, Date.now.timeIntervalSince(filesAt) > 1024 { filesAt = .now; files = await Self.due(.file, FileIndex.shared.documents()) }
        due += files
        left = due.count; isReady = true
        for (n, thing) in due.enumerated() {
            while !mayWork(due.count - n) { if Task.isCancelled { return }; try? await Task.sleep(for: .seconds(8)) }
            let from = ContinuousClock.now
            guard await Recall.shared.learn(thing, most: thing.source == .file ? 16 : 6), !Task.isCancelled else { return }
            if thing.source == .file { files.removeFirst() }
            left = due.count - n - 1
            // Half of the time the graphics chip is someone else's.
            try? await Task.sleep(for: ContinuousClock.now - from)
        }
    }
    /// Documents not read yet, kept from one round to the next.
    @ObservationIgnored private var files: [Recall.Thing] = []

    /// Those that are new or have changed; what is there no more is forgotten.
    @concurrent private nonisolated static func due(_ source: Recall.Source, _ there: [Recall.Thing]) async -> [Recall.Thing] {
        let known = await Recall.shared.known(source), keys = Set(there.map(\.key))
        await Recall.shared.forget(source, known.keys.filter { !keys.contains($0) })
        return there.filter { known[$0.key] != $0.stamp }
    }

    private static func clips() -> [Recall.Thing] {
        guard Pref.clipboard.value else { return [] }
        return ClipboardHistory.shared.all.compactMap { clip in
            guard clip.kind == .text || clip.recognized != nil else { return nil }
            let text = String((clip.recognized ?? ClipboardHistory.shared.fullText(clip) ?? "").prefix(8192))
            return text.count < 3 ? nil : Recall.Thing(source: .clip, key: clip.id.uuidString, stamp: clip.recognized == nil ? "0" : "1", title: nil) { text }
        }
    }
    private static func said() -> [Recall.Thing] { Transcripts.shared.all.map { one in Recall.Thing(source: .said, key: one.id.uuidString, stamp: "\(one.text.count)-\(one.model)", title: nil) { one.text } } }
}

extension FileIndex {
    /// Notes, letters and papers, the newest first: what people write, not code.
    nonisolated static let prose: Set<String> = ["txt", "text", "md", "markdown", "rst", "org", "tex", "rtf", "pdf", "docx", "doc", "odt", "eml"]

    func documents() async -> [Recall.Thing] { await Self.documents(paths(Self.prose)) }

    @concurrent private nonisolated static func documents(_ all: [(path: String, modified: Date)]) async -> [Recall.Thing] {
        all.sorted { $0.modified > $1.modified }.prefix(1 << 14).map { path, modified in
            Recall.Thing(source: .file, key: path, stamp: "\(Int(modified.timeIntervalSince1970))", title: ((path as NSString).lastPathComponent as NSString).deletingPathExtension) {
                switch (path as NSString).pathExtension.lowercased() {
                case "pdf", "docx", "doc", "odt", "rtf": Documents.read([path]).first
                default: (try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)))?.readData(ofLength: 1 << 18).withUnsafeBytes { String(decoding: $0, as: UTF8.self) }
                }
            }
        }
    }
}
