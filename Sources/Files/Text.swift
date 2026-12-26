import CFiles
import Foundation
import Synchronization

/// The text in the files, so one can be found by what it says.
///
/// For every run of three letters (a trigram) it lists the files that have it; a search reads only the files with
/// every trigram typed. Plain files are read fresh from the disk, so a line shown is what the file says now. The text
/// of PDFs and documents is kept, since getting it out again is slow. Letters match in either case, and any space or
/// line break matches any other.
///
/// It is made of segments: files that are written once. Changed files are read directly until there are enough for a
/// segment of their own, and segments are merged as they gather, so one changed file never costs reading the others.
struct Text {
    /// Reads the text out of PDFs and documents, in a process of its own: a big one takes a lot of memory.
    typealias Reader = @Sendable ([String]) -> [String]

    private(set) var segments: [Segment] = []
    /// Files changed since they were read, by path, with their size and time.
    private(set) var fresh: [String: Walk.File] = [:]
    private var documents: Set<String> = []
    private(set) var changed = false

    /// Most files read directly by a search.
    static let most = 128

    var count: Int { segments.reduce(fresh.count) { $0 + $1.alive } }

    /// A file is there, new or changed or as it was.
    /// Whether it is new or has changed.
    @discardableResult mutating func touch(_ file: Walk.File, below root: Int) -> Bool {
        guard let document = TextKinds.kind(name: (file.path as NSString).lastPathComponent, size: file.size), !Self.isMade(file.path, below: root) else {
            remove(file.path); return false
        }
        for segment in segments { if let doc = segment.find(file.path) { if segment.same(doc, file) { fresh[file.path] = nil; return false }; break } }
        if fresh[file.path]?.stamp == file.stamp { return false }
        remove(file.path)
        fresh[file.path] = file
        if document { documents.insert(file.path) }
        return true
    }

    /// In a folder of files made by tools.
    static func isMade(_ path: String, below root: Int) -> Bool {
        path.utf8.dropFirst(root).split(separator: 47).dropLast().contains { TextKinds.made.contains(String(decoding: $0, as: UTF8.self)) }
    }

    /// Whether a walk should tell of this file.
    static func wants(_ file: Walk.File, below roots: [String]) -> Bool {
        TextKinds.kind(name: (file.path as NSString).lastPathComponent, size: file.size) != nil
            && !isMade(file.path, below: roots.first { file.path.hasPrefix($0 + "/") }?.utf8.count ?? 0)
    }

    mutating func remove(_ path: String) {
        fresh[path] = nil
        documents.remove(path)
        for segment in segments { if let doc = segment.find(path) { segment.bury(doc); changed = true } }
    }

    /// After a walk of the whole disk: these are the files there are.
    mutating func reconcile(_ files: [Walk.File]) {
        var there = segments.map { [Bool](repeating: false, count: $0.docs) }
        fresh = [:]; documents = []
        next: for file in files {
            for (n, segment) in segments.enumerated() {
                if let doc = segment.find(file.path), segment.same(doc, file) { there[n][doc] = true; continue next }
            }
            fresh[file.path] = file
            if TextKinds.kind(name: (file.path as NSString).lastPathComponent, size: file.size) == true { documents.insert(file.path) }
        }
        for (n, segment) in segments.enumerated() { for doc in 0..<segment.docs where !there[n][doc] { segment.bury(doc) } }
        changed = true
    }

    var isDue: Bool { fresh.count > Self.most || !documents.isEmpty }

    /// What to read into segments now, and what each piece became.
    var due: [Walk.File] { fresh.values.sorted { $0.path < $1.path } }

    mutating func put(_ made: [Segment], for files: [Walk.File]) {
        for file in files where fresh[file.path].map({ $0.stamp == file.stamp }) ?? false {
            fresh[file.path] = nil
            documents.remove(file.path)
        }
        segments += made
        changed = true
    }

    mutating func replace(_ old: [Segment], with new: Segment?) {
        let first = segments.firstIndex { $0 === old[0] } ?? segments.count
        segments.removeAll { segment in old.contains { $0 === segment } }
        if let new { segments.insert(new, at: min(first, segments.count)) }
        changed = true
    }

    /// Segments worth joining: many small ones, or one where much is gone.
    var mergeable: [Segment]? {
        if let half = segments.first(where: { $0.alive * 4 < $0.docs * 3 }) { return [half] }
        guard segments.count > 8 else { return nil }
        // The smallest, as long as they come to about as much as the next.
        let sorted = segments.sorted { $0.docs < $1.docs }
        var take = 2, sum = sorted[0].docs + sorted[1].docs
        while take < sorted.count, sorted[take].docs <= sum { sum += sorted[take].docs; take += 1 }
        return Array(sorted[..<max(take, segments.count - 7)])
    }

    // MARK: Which segments there are

    private struct List: Codable { var signature: UInt64, segments: [One]; struct One: Codable { let name: String, dead: Data } }

    static func open(_ folder: URL, signature: UInt64) -> Text? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("text.json")), let list = try? JSONDecoder().decode(List.self, from: data),
              list.signature == signature else { return nil }
        var text = Text()
        for one in list.segments {
            guard let segment = Segment(folder.appendingPathComponent(one.name)), segment.exhume(one.dead) else { return nil }
            text.segments.append(segment)
        }
        return text
    }

    /// Writes down which segments count, then removes those that don't.
    mutating func save(_ folder: URL, signature: UInt64) throws {
        let list = List(signature: signature, segments: segments.map { .init(name: $0.file.lastPathComponent, dead: $0.dead) })
        let data = try JSONEncoder().encode(list)
        try Safely.write(folder.appendingPathComponent("text.json")) { try $0.write(data) }
        changed = false
        Self.tidy(folder, keeping: Set(segments.map(\.file.lastPathComponent)))
    }

    static func tidy(_ folder: URL, keeping: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("text-") && !keeping.contains(name) {
            unlink(folder.path + "/" + name)
        }
    }

    // MARK: Searching

    struct Hit: Sendable { let path: String; let line: String; let modified: Int }

    static func folded(_ typed: String) -> [UInt8] {
        let raw = Array(typed.utf8)
        var out = [UInt8](repeating: 0, count: raw.count)
        files_fold(raw, raw.count, &out)
        return Array(out.drop { $0 == 32 }.reversed().drop { $0 == 32 }.reversed())
    }

    /// Files that may hold the text, newest first: read, they mostly do.
    func candidates(_ query: [UInt8]) -> [Candidate] {
        var found = fresh.values.filter { !documents.contains($0.path) }.map { Candidate(modified: $0.modified, place: .file($0.path)) }
        for segment in segments { for doc in segment.having(query) { found.append(Candidate(modified: segment.modified(doc), place: .doc(segment, doc))) } }
        found.sort { $0.modified > $1.modified }
        // At most this many are read: a text whose letters are everywhere but which is nowhere.
        return Array(found.prefix(1 << 12))
    }

    struct Candidate: Sendable {
        enum Place { case file(String), doc(Segment, Int) }
        let modified: Int, place: Place
        /// Put together only for those that are read.
        var path: String { switch place { case .file(let path): path; case .doc(let segment, let doc): segment.path(doc) } }
        var kept: (Segment, Int)? { if case .doc(let segment, let doc) = place, segment.kept(doc) > 0 { (segment, doc) } else { nil } }
    }

    /// Reads candidates, several at once, until enough hold the text.
    static func read(_ candidates: [Candidate], for query: [UInt8], limit: Int, offline: [String],
                     cancelled: @Sendable () -> Bool) -> [Hit] {
        var hits: [Hit] = [], at = 0
        while at < candidates.count, hits.count < limit, !cancelled() {
            let batch = candidates[at..<min(candidates.count, at + 32)]
            at += batch.count
            let found = Mutex([Hit?](repeating: nil, count: batch.count))
            DispatchQueue.concurrentPerform(iterations: (batch.count + 3) / 4) { four in
                var reader = FileReader()
                for n in four * 4..<min(batch.count, four * 4 + 4) {
                    let one = batch[batch.startIndex + n], path = one.path
                    if offline.contains(where: { path.hasPrefix($0 + "/") }) { continue }
                    var line: String?
                    if let (segment, doc) = one.kept {
                        if access(path, F_OK) == 0 { line = segment.withKept(doc) { reader.line($0, query) } }
                    } else {
                        line = reader.read(path).flatMap { reader.line($0, query) }
                    }
                    if let line { found.withLock { $0[n] = Hit(path: path, line: line, modified: one.modified) } }
                }
            }
            hits += found.withLock { $0.compactMap(\.self) }
        }
        return Array(hits.prefix(limit))
    }
}

/// Reads files into one buffer, over and over.
struct FileReader {
    private final class Memory {
        let raw = UnsafeMutablePointer<UInt8>.allocate(capacity: TextKinds.maxText + 1), folded = UnsafeMutablePointer<UInt8>.allocate(capacity: TextKinds.maxText + 2048)
        deinit { raw.deallocate(); folded.deallocate() }
    }
    private let memory = Memory()

    /// A text file's bytes; nil for one that can't be read or isn't text.
    func read(_ path: String, building: Bool = false) -> UnsafeBufferPointer<UInt8>? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        // Past the file cache: reading everything shouldn't push out what is in use.
        if building { _ = fcntl(fd, F_NOCACHE, 1) }
        var total = 0
        while total < TextKinds.maxText {
            let n = Darwin.read(fd, memory.raw + total, TextKinds.maxText - total)
            if n <= 0 { break }
            total += n
        }
        guard total > 0, memchr(memory.raw, 0, min(total, 8192)) == nil else { return nil }
        return UnsafeBufferPointer(start: memory.raw, count: total)
    }

    /// The line the text is on, if it is there.
    mutating func line(_ text: UnsafeBufferPointer<UInt8>, _ query: [UInt8]) -> String? {
        guard text.count >= query.count, query.count < 1024 else { return nil }
        files_fold(text.baseAddress!, text.count, memory.folded)
        memset(memory.folded + text.count, 0, 1024 + 64)
        var places = [UInt32](repeating: 0, count: 64), next = 0
        while next < text.count {
            if files_find(memory.folded, next, text.count, query, query.count, &places, 64, &next) > 0 { return Snippet.line(text, at: Int(places[0]), length: query.count) }
        }
        return nil
    }
}
