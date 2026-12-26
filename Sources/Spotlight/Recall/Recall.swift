import AppKit
import Foundation
import IOKit.ps
import SQLite3
import Synchronization

/// What everything kept on this Mac is about: documents, pictures, clips, Rewind and what was dictated, in one place, found by meaning.
/// It holds a few lines of each and where it is; the things themselves stay where they are, and what is deleted there goes here too.
actor Recall {
    static let shared = Recall(Store.folder("Recall"))
    /// `shot`: a picture that was copied.
    enum Source: Int, Sendable, CaseIterable { case file, clip, rewind, said, code, picture, shot; var isSeen: Bool { self == .picture || self == .shot } }

    /// Something to know: where it is, how it was when it was read, and how to read it.
    struct Thing: Sendable {
        let source: Source, key: String, stamp: String, title: String?
        /// `true`: its beginning will do.
        var text: @Sendable (Bool) async -> String? = { _ in nil }
        /// A picture is looked at, not read.
        var picture: URL? = nil
    }
    struct Found: Sendable { let source: Source, key: String, part: String, near: Double }

    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ folder: URL) {
        let file = folder.appendingPathComponent("recall.db").path
        guard sqlite3_open_v2(file, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { db = nil; return }
        // A page let go of is written over: what was deleted isn't left lying in the file.
        for step in ["PRAGMA secure_delete=ON", "PRAGMA journal_mode=WAL", "PRAGMA synchronous=NORMAL", "PRAGMA busy_timeout=2000",
                     "CREATE TABLE IF NOT EXISTS things(id INTEGER PRIMARY KEY, source INTEGER, key TEXT, stamp TEXT, UNIQUE(source, key))"] { Self.run(db, step) }
        Self.make(db)
        // Another model puts things elsewhere: what the one before made of them says nothing to this one.
        var version = 0
        Self.run(db, "PRAGMA user_version") { version = Int(sqlite3_column_int($0, 0)) }
        if version < 2 { Self.run(db, "DROP TABLE parts"); Self.run(db, "DELETE FROM things"); Self.make(db); Self.run(db, "PRAGMA user_version = 2") }
        chmod(file, 0o600)
    }

    private static func make(_ db: OpaquePointer?) {
        run(db, "CREATE TABLE IF NOT EXISTS parts(id INTEGER PRIMARY KEY, thing INTEGER, text TEXT, meaning BLOB)"); run(db, "CREATE INDEX IF NOT EXISTS parts_thing ON parts(thing)")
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
        var gone: Set<Int64> = []
        for key in keys { if let id = id(source, key) { gone.insert(id); Self.run(db, "DELETE FROM parts WHERE thing = ?", [.int(id)]); Self.run(db, "DELETE FROM things WHERE id = ?", [.int(id)]) } }
        Self.run(db, "COMMIT")
        bury(gone)
    }
    private func id(_ source: Source, _ key: String) -> Int64? {
        var id: Int64?
        Self.run(db, "SELECT id FROM things WHERE source = ? AND key = ?", [.int(Int64(source.rawValue)), .text(key)]) { id = sqlite3_column_int64($0, 0) }
        return id
    }

    func forgetAll() { Self.run(db, "DELETE FROM parts"); Self.run(db, "DELETE FROM things"); Self.run(db, "VACUUM"); dropAll() }

    /// A thing as it was read: `isWhole` if there is no more of it.
    struct Made: Sendable { let thing: Thing, parts: [String], isWhole: Bool; var sight: Sight? = nil }

    /// Its text in parts, off the main thread. The beginning is 48 words, enough to be found by.
    @concurrent nonisolated static func read(_ thing: Thing, beginning: Bool) async -> Made {
        if let picture = thing.picture {
            let sight = autoreleasepool { Sight.open(picture, in: Sight.most) }
            return Made(thing: thing, parts: sight == nil ? [] : [""], isWhole: true, sight: sight)
        }
        let text = await thing.text(beginning) ?? ""
        guard beginning else { return Made(thing: thing, parts: parts(text, most: thing.source == .code ? 16 : 512), isWhole: true) }
        let some = parts(String(text.prefix(1024)), most: 1, words: 48)
        return Made(thing: thing, parts: some, isWhole: text.count < 1000 && text.split(whereSeparator: \.isWhitespace).count <= 48 && ![.file, .code].contains(thing.source))
    }

    /// Keeps what things are about, in place of what was known of them.
    func keep(_ all: [(Made, [[Int8]?])]) {
        Self.run(db, "BEGIN IMMEDIATE")
        var old: Set<Int64> = [], rows: [(Int64, Int64, Source, [Int8])] = []
        for (made, meanings) in all {
            let thing = made.thing
            Self.run(db, "INSERT INTO things(source, key, stamp) VALUES(?, ?, ?) ON CONFLICT(source, key) DO UPDATE SET stamp = excluded.stamp", [.int(Int64(thing.source.rawValue)), .text(thing.key), .text((made.isWhole ? "" : "~") + thing.stamp)])
            guard let id = id(thing.source, thing.key) else { continue }
            Self.run(db, "DELETE FROM parts WHERE thing = ?", [.int(id)]); old.insert(id)
            for (text, meaning) in zip(made.parts, meanings) {
                guard let meaning else { continue }
                Self.run(db, "INSERT INTO parts(thing, text, meaning) VALUES(?, ?, ?)", [.int(id), .text(String(text.prefix(400))), .blob(meaning)])
                rows.append((sqlite3_last_insert_rowid(db), id, thing.source, meaning))
            }
        }
        Self.run(db, "COMMIT")
        guard isGathered else { return }
        bury(old)
        for (id, owner, source, meaning) in rows { ids.append(id); owners.append(owner); sources.append(UInt8(source.rawValue)); self.all.append(contentsOf: meaning) }
    }

    /// So many words each, cut between lines or sentences where it can be.
    nonisolated static func parts(_ text: String, most: Int, words: Int = 160) -> [String] {
        var out: [String] = [], part = "", count = 0
        func end() { let done = part.trimmed; if done.contains(where: \.isLetter), done.count > 2 { out.append(done) }; (part, count) = ("", 0) }
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { sentence, _, _, stop in
            guard let sentence else { return }
            var rest = sentence.split(whereSeparator: \.isWhitespace)[...]
            while !rest.isEmpty {
                let room = words - count, take = rest.prefix(max(rest.count <= room ? room : count == 0 ? words : 0, 0))
                if take.isEmpty { end(); if out.count >= most { break }; continue }
                part += take.joined(separator: " ") + (sentence.last?.isNewline == true ? "\n" : " "); count += take.count
                rest = rest.dropFirst(take.count)
                if count >= words { end() }
                if out.count >= most { break }
            }
            if out.count >= most { stop = true }
        }
        if out.count < most { end() }
        return out
    }

    var count: Int { var n = 0; Self.run(db, "SELECT count(*) FROM things") { n = Int(sqlite3_column_int64($0, 0)) }; return n }

    // MARK: Finding

    /// Every meaning, one after another, from when the launcher opens; what is read or deleted meanwhile is put right in place.
    private var all: [Int8] = [], ids: [Int64] = [], sources: [UInt8] = [], owners: [Int64] = [], isGathered = false
    private var leaving: Task<Void, Never>?
    private static let none: UInt8 = 255
    private func dropAll() { (all, ids, sources, owners) = ([], [], [], []); isGathered = false }
    private func bury(_ gone: Set<Int64>) {
        guard isGathered, !gone.isEmpty else { return }
        for n in owners.indices where gone.contains(owners[n]) { sources[n] = Self.none }
    }

    /// The launcher is open: all is in memory before he has typed.
    func warm() {
        leaving?.cancel()
        leaving = Task { guard (try? await Task.sleep(for: .seconds(512))) != nil else { return }; self.dropAll() }
        guard !isGathered else { return }
        dropAll(); isGathered = true
        var count = 0
        Self.run(db, "SELECT count(*) FROM parts") { count = Int(sqlite3_column_int64($0, 0)) + 4096 }
        ids.reserveCapacity(count); sources.reserveCapacity(count); owners.reserveCapacity(count); all.reserveCapacity(count * Embedder.width)
        Self.run(db, "SELECT p.id, t.source, t.id, p.meaning FROM parts p JOIN things t ON t.id = p.thing") { s in
            guard sqlite3_column_bytes(s, 3) == Embedder.width, let bytes = sqlite3_column_blob(s, 3) else { return }
            ids.append(sqlite3_column_int64(s, 0)); sources.append(UInt8(sqlite3_column_int(s, 1))); owners.append(sqlite3_column_int64(s, 2))
            all.append(contentsOf: UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: Int8.self), count: Embedder.width))
        }
    }

    /// The model puts unrelated things at 0.6 and what is meant at 0.8, for words and pictures alike: here that is 0.1 and 0.6.
    private nonisolated static func scaled(_ near: Double) -> Double { (near - 0.567) * 2.53 }
    private nonisolated static func raw(_ near: Double) -> Double { near / 2.53 + 0.567 }

    /// The things nearest in meaning, best first, each by its nearest part.
    func find(_ text: String, in wanted: Set<Source> = Set(Source.allCases), limit: Int = 64, least: Double = 0.34) async -> [Found] {
        await MainActor.run { RecallFeature.shared.askedAt = .now }
        guard let query = await Embedder.shared.query(text)?.map(Int32.init), !Task.isCancelled else { return [] }
        warm()
        let width = Embedder.width, floor = Int32(Self.raw(least) * 65536), masks = (0..<256).map { Source(rawValue: $0).map(wanted.contains) ?? false }
        // Eight stretches of it at once.
        let count = ids.count, stretch = count / 8 + 1
        let near = Mutex<[(row: Int, near: Int32)]>([])
        all.withUnsafeBufferPointer { all in sources.withUnsafeBufferPointer { sources in query.withUnsafeBufferPointer { query in
            nonisolated(unsafe) let (all, sources, query) = (all, sources, query)
            DispatchQueue.concurrentPerform(iterations: 8) { part in
                var some: [(Int, Int32)] = []
                for n in min(count, part * stretch)..<min(count, (part + 1) * stretch) where masks[Int(sources[n])] {
                    var sum: Int32 = 0
                    let from = n * width
                    for d in 0..<width { sum &+= query[d] &* Int32(all[from + d]) }
                    if sum > floor { some.append((n, sum)) }
                }
                near.withLock { $0 += some }
            }
        } } }
        var best: [Int64: (row: Int, near: Int32)] = [:]
        for (n, sum) in near.withLock({ $0 }) where sum > best[owners[n]]?.near ?? 0 { best[owners[n]] = (n, sum) }
        return best.values.sorted { $0.near > $1.near }.prefix(limit).compactMap { row, near in
            var found: Found?
            Self.run(db, "SELECT t.source, t.key, p.text FROM parts p JOIN things t ON t.id = p.thing WHERE p.id = ?", [.int(ids[row])]) { s in
                found = Source(rawValue: Int(sqlite3_column_int(s, 0))).map { Found(source: $0, key: Self.text(s, 1), part: Self.text(s, 2), near: Self.scaled(Double(near) / 65536)) }
            }
            return found
        }
    }
}

/// Keeps `Recall` in step with what there is: what is new at once, and the first time the beginning of everything before the
/// whole of anything, so all can be found within minutes.
@Observable final class RecallFeature: Feature {
    static let shared = RecallFeature()
    let setting = Pref.recall, needsAccessibility = false
    /// Things still to be read, for checks: it is never his to wait for.
    @ObservationIgnored private(set) var left = 0
    @ObservationIgnored private(set) var isReady = false
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var nap: Task<Void, Never>?
    @ObservationIgnored private var filesAt = Date.distantPast
    /// Files that changed, waiting to be read before anything else.
    @ObservationIgnored private var fresh: Set<String> = []
    @ObservationIgnored private var isPoked = false
    @ObservationIgnored private var isQuick = false
    /// How long reading from the disk, reading for meaning and keeping it took so far: for checks.
    @ObservationIgnored private(set) var spent = (disk: Duration.zero, meaning: Duration.zero, keeping: Duration.zero)

    func start() {
        guard work == nil else { return }
        // The one before was asked for: this one comes in its place, and the half that sees after the words.
        let old = Store.folder("Models").appendingPathComponent(Embedder.old), files = FileManager.default
        if SpeechModels.shared[Embedder.model] == .there {
            try? files.removeItem(at: old)
            if SpeechModels.shared[Embedder.sight] == .missing, Store.isInstalled { SpeechModels.shared.fetch(Embedder.sight) }
        } else if files.fileExists(atPath: old.path), Store.isInstalled { SpeechModels.shared.fetch(Embedder.model) }
        work = Task(priority: .utility) {
            while !Task.isCancelled {
                if SpeechModels.shared[Embedder.model] == .there { await self.round() }
                guard !Task.isCancelled else { return }
                let nap = Task { _ = try? await Task.sleep(for: .seconds(64), tolerance: .seconds(16)) }
                self.nap = nap
                await nap.value
                self.nap = nil
            }
        }
    }
    /// The model has just come: now, not in a minute.
    func again() { stop(); filesAt = .distantPast; if Pref.recall.value { start() } }
    func stop() { work?.cancel(); nap?.cancel(); work = nil; nap = nil; left = 0; fresh = []; Task { await Embedder.shared.free(); await Embedder.reader.free() } }

    /// Something was copied, said or saved: it is read now.
    func poke() {
        guard work != nil else { return }
        isPoked = true
        Task { await quick() }
    }
    func changed(_ path: String) { guard work != nil, FileIndex.source(path) != nil else { return }; fresh.insert(path); poke() }

    /// The launcher is opening: the model and all it knows are there before the first letter.
    func opening() {
        guard Pref.recall.value, Embedder.model.isThere else { return }
        Task { async let a: Void = Recall.shared.warm(); _ = await Embedder.shared.load(); await Embedder.shared.rest(); await a }
        poke()
    }

    /// A clip, a stay or a dictation that was deleted is forgotten at once, not with the next round.
    func deleted(_ source: Recall.Source, _ keys: [String]) { guard !keys.isEmpty else { return }; Task { await Recall.shared.forget(source, keys) } }

    /// When he last searched: while he types the graphics chip is his.
    @ObservationIgnored var askedAt = ContinuousClock.now - .seconds(8)

    /// How much to read next, once nothing else needs the chip; none: stop. `took`: the last lot, `much`: hours of it may lie ahead.
    private func turn(_ took: Duration, much: Bool, isQuick: Bool) async -> Int {
        while !Task.isCancelled {
            let state = ProcessInfo.processInfo
            let isBusy = DictationState.isOn || DictationState.isWorking || !isQuick && ContinuousClock.now - askedAt < .milliseconds(512) || state.thermalState.rawValue > ProcessInfo.ThermalState.fair.rawValue
            if !isBusy, !much || Self.isPluggedIn && !state.isLowPowerModeEnabled { break }
            try? await Task.sleep(for: isBusy ? .milliseconds(256) : .seconds(8))
        }
        // While he works at the Mac, half of the time is someone else's.
        if much, CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 8 { try? await Task.sleep(for: took) }
        // Little at a time while he searches: a search waits for what the chip is at.
        return Task.isCancelled ? 0 : ContinuousClock.now - askedAt < .seconds(8) || Launcher.shared.isVisible ? 512 : 2048
    }
    private static var isPluggedIn: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let kind = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return true }
        return kind == kIOPSACPowerValue
    }

    private func round() async {
        isPoked = true; Task { await quick() }
        // Looking at every document's date takes a moment: four times an hour. What changes meanwhile tells of itself.
        if FileIndex.shared.isSearchable, Date.now.timeIntervalSince(filesAt) > 1024 { filesAt = .now; files = await Self.due([.file, .code, .picture], FileIndex.shared.documents()) }
        left = files.count; isReady = true
        // The beginning of every text, so all can be found; then pictures, documents whole and code whole.
        let isMuch = files.count > 64
        if isMuch { guard await learn(files.filter { !$0.hasStart && !$0.thing.source.isSeen }.map(\.thing), beginning: true, much: false) else { return } }
        // A picture isn't found at all before it is looked at: some thousands of them come before the rest of long documents.
        let pictures = files.filter { $0.thing.source.isSeen }.map(\.thing)
        func whole(_ source: Recall.Source) -> [Recall.Thing] { files.filter { $0.thing.source == source }.map(\.thing) }
        guard await learn(Array(pictures.prefix(8192)), beginning: false, much: isMuch), await learn(whole(.file), beginning: false, much: isMuch),
              await learn(Array(pictures.dropFirst(8192)), beginning: false, much: isMuch) else { return }
        _ = await learn(whole(.code), beginning: false, much: isMuch)
    }

    /// What is new: clips, what was said, stays, files just saved, 64 at a time, beside a long read and never in its place:
    /// where something writes files all day, everything else still has its turn.
    private func quick() async {
        guard !isQuick, SpeechModels.shared[Embedder.model] == .there else { return }
        isQuick = true
        defer { isQuick = false }
        while isPoked, work != nil {
            isPoked = false
            // What he saves himself before code, which tools write by the hundred.
            let own = fresh.filter { FileIndex.source($0) != .code }, changed = Set((own.isEmpty ? fresh : own).prefix(64))
            fresh.subtract(changed)
            var due = await Self.due([.clip, .shot], Self.clips()) + Self.due([.said], Self.said())
            if Pref.rewind.value { due += await Self.due([.rewind], Rewind.shared.stays()) }
            var all = due.prefix(64).map(\.thing)
            if !changed.isEmpty { all += await FileIndex.changed(changed) }
            let isMore = due.count > 64 || !fresh.isEmpty
            if !all.isEmpty { guard await learn(all, beginning: false, much: isMore && own.isEmpty, isQuick: !isMore || !own.isEmpty && all.count <= 8, isNew: true) else { return } }
            if isMore { isPoked = true }
        }
    }

    /// Reads things and keeps what they're about, some at a time, the next being read from the disk meanwhile. False if stopped.
    private func learn(_ things: [Recall.Thing], beginning: Bool, much: Bool, isQuick: Bool = false, isNew: Bool = false) async -> Bool {
        let lot = things.first?.source.isSeen == true ? 8 : beginning ? 64 : 8
        var next = Task { await Self.read(things.prefix(lot), beginning) }, at = 0
        while at < things.count {
            var from = ContinuousClock.now
            let made = await next.value
            spent.disk += .now - from; from = .now
            let after = things.dropFirst(at + lot).prefix(lot)
            next = Task { await Self.read(after, beginning) }
            let turn: @Sendable (Duration) async -> Int = { await RecallFeature.shared.turn($0, much: much, isQuick: isQuick) }
            let texts = made.filter { $0.sight == nil }.flatMap { one in one.parts.map { (title: one.thing.title, text: $0) } }, sights = made.compactMap(\.sight)
            guard let read = texts.isEmpty ? [] : await Embedder.reader.things(texts, most: beginning ? 64 : 512, turn: turn), let seen = sights.isEmpty ? [] : await Embedder.reader.looks(sights, turn: turn), !Task.isCancelled else {
                next.cancel()
                return false
            }
            spent.meaning += .now - from; from = .now
            var n = 0, k = 0
            await Recall.shared.keep(made.map { one in
                if one.sight != nil { defer { k += 1 }; return (one, [seen[k]]) }
                defer { n += one.parts.count }
                return (one, Array(read[n..<(n + one.parts.count)]))
            })
            spent.keeping += .now - from
            at += lot
            if !isNew {
                // What was read whole is done with; of the others the beginning is known.
                let whole = Set(made.filter(\.isWhole).map(\.thing.key)), some = Set(made.map(\.thing.key))
                files = files.compactMap { whole.contains($0.thing.key) ? nil : some.contains($0.thing.key) ? ($0.thing, true) : $0 }
                left = files.count
            }
        }
        return true
    }
    @concurrent private nonisolated static func read(_ things: ArraySlice<Recall.Thing>, _ beginning: Bool) async -> [Recall.Made] {
        await withTaskGroup(of: (Int, Recall.Made).self) { group in
            for (n, thing) in things.enumerated() { group.addTask { (n, await Recall.read(thing, beginning: beginning)) } }
            var out: [(Int, Recall.Made)] = []
            for await one in group { out.append(one) }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
    /// Files not read yet, kept from one round to the next, and whether their beginning was.
    @ObservationIgnored private var files: [(thing: Recall.Thing, hasStart: Bool)] = []

    /// Those that are new or have changed; what is there no more is forgotten.
    @concurrent private nonisolated static func due(_ sources: [Recall.Source], _ there: [Recall.Thing]) async -> [(thing: Recall.Thing, hasStart: Bool)] {
        var out: [(Recall.Thing, Bool)] = [], known: [Recall.Source: [String: String]] = [:]
        for source in sources {
            known[source] = await Recall.shared.known(source)
            let keys = Set(there.lazy.filter { $0.source == source }.map(\.key))
            await Recall.shared.forget(source, known[source]!.keys.filter { !keys.contains($0) })
        }
        for thing in there { let was = known[thing.source]?[thing.key]; if was != thing.stamp { out.append((thing, was == "~" + thing.stamp)) } }
        return out
    }

    private static func clips() -> [Recall.Thing] {
        guard Pref.clipboard.value else { return [] }
        return ClipboardHistory.shared.all.compactMap { clip in
            if let picture = ClipboardHistory.shared.imageURL(clip) { return Embedder.sight.isThere ? Recall.Thing(source: .shot, key: clip.id.uuidString, stamp: "0", title: nil, picture: picture) : nil }
            guard clip.kind == .text else { return nil }
            let text = String((ClipboardHistory.shared.fullText(clip) ?? "").prefix(8192))
            return text.count < 3 ? nil : Recall.Thing(source: .clip, key: clip.id.uuidString, stamp: "0", title: nil) { _ in text }
        }
    }
    private static func said() -> [Recall.Thing] { Transcripts.shared.all.map { one in Recall.Thing(source: .said, key: one.id.uuidString, stamp: "\(one.text.count)-\(one.model)", title: nil) { _ in one.text } } }
}

extension FileIndex {
    /// Notes, letters and papers: what people write.
    nonisolated static let prose: Set<String> = ["txt", "text", "md", "markdown", "rst", "org", "tex", "rtf", "pdf", "docx", "doc", "odt", "eml"]
    /// What programmers write, but not data or what tools make.
    nonisolated static let code: Set<String> = ["swift", "rs", "go", "py", "rb", "php", "java", "kt", "scala", "c", "h", "cc", "cpp", "hpp", "m", "mm", "cs", "sh", "bash", "zsh", "fish", "lua", "sql", "js", "mjs", "ts", "tsx", "jsx",
                                                "vue", "svelte", "astro", "zig", "nim", "hs", "ml", "ex", "exs", "erl", "clj", "dart", "r", "jl", "nix", "tf", "proto", "metal", "glsl", "wgsl", "css", "scss", "html", "v", "sol", "el", "vim"]

    nonisolated static func source(_ path: String) -> Recall.Source? {
        let ending = (path as NSString).pathExtension.lowercased()
        return prose.contains(ending) ? .file : code.contains(ending) ? .code : FilesIndex.pictures.contains(ending) ? .picture : nil
    }

    /// Documents, then code, then pictures, the newest of each first.
    func documents() async -> [Recall.Thing] {
        let found = await paths([Self.prose, Self.code, FilesIndex.pictures])
        return await Self.things([(.file, found[0]), (.code, found[1])] + (Embedder.sight.isThere ? [(.picture, found[2])] : []))
    }
    @concurrent private nonisolated static func things(_ all: [(Recall.Source, [(path: String, modified: Date)])]) async -> [Recall.Thing] {
        let far = far
        return all.flatMap { source, files in fair(files.filter { file in !far.contains { file.path.hasPrefix($0) } }).prefix(1 << 18).map { thing($0.path, source, Int($0.modified.timeIntervalSince1970) / 60) } }
    }

    /// The newest first, but a thousand of one project at a time: sixty thousand textures of a game don't come before every photograph.
    private nonisolated static func fair(_ files: [(path: String, modified: Date)]) -> [(path: String, modified: Date)] {
        let home = NSHomeDirectory().split(separator: "/").count
        var had: [Substring: Int] = [:]
        let placed = files.sorted { $0.modified > $1.modified }.map { file -> (Int, (path: String, modified: Date)) in
            // As far as the second folder under his own.
            var end = file.path.startIndex, left = home + 3
            while left > 0, let next = file.path[end...].dropFirst().firstIndex(of: "/") { end = next; left -= 1 }
            defer { had[file.path[..<end], default: 0] += 1 }
            return (had[file.path[..<end], default: 0] >> 10, file)
        }
        return placed.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1)
    }

    /// Where disks are that aren't in this Mac: servers, and the inside of Linux machines, which come and go with thousands of files
    /// nobody wrote. Found by name all the same.
    nonisolated static var far: [String] {
        var all: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&all, MNT_NOWAIT)
        defer { free(all) }
        return (0..<Int(max(0, count))).compactMap { n in
            guard let one = all?[n], one.f_flags & UInt32(MNT_LOCAL) == 0 else { return nil }
            return withUnsafeBytes(of: one.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) } + "/"
        }
    }

    /// Files the index says have changed, those of them that have: it tells of all beside one that did.
    @concurrent nonisolated static func changed(_ paths: Set<String>) async -> [Recall.Thing] {
        var known: [Recall.Source: [String: String]] = [:]
        for source in Set(paths.compactMap(source)) { known[source] = await Recall.shared.known(source) }
        let far = far, all = known
        return paths.compactMap { path in
            var info = stat()
            guard let source = source(path), source != .picture || Embedder.sight.isThere, !far.contains(where: path.hasPrefix), lstat(path, &info) == 0 else { return nil }
            let made = thing(path, source, info.st_mtimespec.tv_sec / 60)
            // An old one beside it comes with the listing, if it's among those kept.
            return all[source]?[path] == made.stamp || Date.now.timeIntervalSince1970 - Double(info.st_mtimespec.tv_sec) > 86400 ? nil : made
        }
    }

    private nonisolated static func thing(_ path: String, _ source: Recall.Source, _ minute: Int) -> Recall.Thing {
        let name = (path as NSString).lastPathComponent
        if source == .picture { return Recall.Thing(source: source, key: path, stamp: "\(minute)", title: nil, picture: URL(fileURLWithPath: path)) }
        return Recall.Thing(source: source, key: path, stamp: "\(minute)", title: source == .code ? name : (name as NSString).deletingPathExtension) { beginning in
            switch (path as NSString).pathExtension.lowercased() {
            case "pdf", "docx", "doc", "odt", "rtf": return Documents.read([path]).first
            default: return (try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)))?.readData(ofLength: beginning ? 1 << 12 : 1 << 20).withUnsafeBytes { String(decoding: $0, as: UTF8.self) }
            }
        }
    }
}
