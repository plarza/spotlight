import CFiles
import Foundation
import Synchronization

/// The trigrams of some files, written once and mapped: a header; each file's path, time, size and kept text; the
/// files by a number made of their path; the paths; the kept text; each trigram's files, as differences in bytes of
/// seven bits; and where each trigram's are.
final class Segment: @unchecked Sendable {
    let file: URL
    private let base: UnsafeRawPointer, size: Int
    private let header: Header
    var docs: Int { Int(header.docs) }
    /// Files gone or changed since, a bit each. Changed on the index's own queue, under its lock.
    private var buried: [UInt64]
    private(set) var alive: Int

    struct Header {
        var magic: UInt32 = good, docs: UInt32 = 0
        var names: UInt64 = 0, paths: UInt64 = 0, text: UInt64 = 0, postings: UInt64 = 0, keys: UInt64 = 0, end: UInt64 = 0  // where each starts
        var sum: UInt64 = 0
        static let good: UInt32 = 0x5350_5435  // SPT5
    }

    struct Doc { var path: UInt32, length: UInt32, modified: UInt32, stamp: UInt32, text: UInt32, kept: UInt32 }
    struct Name { var number: UInt64, doc: UInt64 }
    struct Key { var trigram: UInt32, count: UInt32, start: UInt64 }

    init?(_ file: URL) {
        let fd = open(file.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= MemoryLayout<Header>.size,
              let mapped = mmap(nil, Int(info.st_size), PROT_READ, MAP_PRIVATE, fd, 0), mapped != MAP_FAILED else { return nil }
        (base, size, self.file) = (UnsafeRawPointer(mapped), Int(info.st_size), file)
        header = mapped.load(as: Header.self)
        buried = [UInt64](repeating: 0, count: (Int(header.docs) + 63) / 64)
        alive = Int(header.docs)
        // The header is written last and the whole flushed before the file gets its name: a file with one is whole.
        guard header.magic == Header.good, header.end == UInt64(size), header.sum == header.check else { return nil }
    }

    deinit { munmap(UnsafeMutableRawPointer(mutating: base), size) }

    // MARK: Files

    private func doc(_ i: Int) -> Doc { base.load(fromByteOffset: MemoryLayout<Header>.size + i * 24, as: Doc.self) }
    func isBuried(_ i: Int) -> Bool { buried[i >> 6] >> UInt64(i & 63) & 1 == 1 }
    func bury(_ i: Int) { if !isBuried(i) { buried[i >> 6] |= 1 << UInt64(i & 63); alive -= 1 } }
    var dead: Data { buried.withUnsafeBytes { Data($0) } }

    func exhume(_ dead: Data) -> Bool {
        guard dead.count == buried.count * 8 else { return false }
        _ = buried.withUnsafeMutableBytes { dead.copyBytes(to: $0) }
        alive = docs - buried.reduce(0) { $0 + $1.nonzeroBitCount }
        return true
    }

    private func bytes(_ start: UInt64, _ at: UInt32, _ count: UInt32) -> UnsafeBufferPointer<UInt8> {
        UnsafeBufferPointer(start: (base + Int(start) + Int(at)).assumingMemoryBound(to: UInt8.self), count: Int(count))
    }
    func path(_ i: Int) -> String { let d = doc(i); return String(decoding: bytes(header.paths, d.path, d.length), as: UTF8.self) }
    func modified(_ i: Int) -> Int { Int(doc(i).modified) }
    func kept(_ i: Int) -> Int { Int(doc(i).kept) }
    func withKept<T>(_ i: Int, _ use: (UnsafeBufferPointer<UInt8>) -> T) -> T { let d = doc(i); return use(bytes(header.text, d.text, d.kept)) }
    func same(_ i: Int, _ file: Walk.File) -> Bool { doc(i).stamp == file.stamp }

    static func number(_ path: some Sequence<UInt8>) -> UInt64 { path.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } }

    /// The file of a path, unless it is gone.
    func find(_ path: String) -> Int? {
        let number = Self.number(path.utf8)
        var low = 0, high = docs
        func name(_ i: Int) -> Name { base.load(fromByteOffset: Int(header.names) + i * 16, as: Name.self) }
        while low < high { let middle = (low + high) / 2; if name(middle).number < number { low = middle + 1 } else { high = middle } }
        while low < docs, name(low).number == number {
            let doc = Int(name(low).doc)
            if !isBuried(doc), self.path(doc) == path { return doc }
            low += 1
        }
        return nil
    }

    // MARK: Trigrams

    private var keys: UnsafeBufferPointer<Key> {
        UnsafeBufferPointer(start: (base + Int(header.keys)).assumingMemoryBound(to: Key.self), count: (size - Int(header.keys)) / 16)
    }

    private func list(_ key: Key, _ use: (UInt32) -> Bool) {
        var p = (base + Int(header.postings) + Int(key.start)).assumingMemoryBound(to: UInt8.self), doc: UInt32 = 0
        for _ in 0..<key.count {
            var value: UInt32 = 0, shift: UInt32 = 0
            while true { let byte = p.pointee; p += 1; value |= UInt32(byte & 0x7F) << shift; if byte < 0x80 { break }; shift += 7 }
            doc &+= value
            if !use(doc) { return }
        }
    }

    /// The files with every trigram of the text.
    func having(_ text: [UInt8]) -> [Int] {
        guard text.count >= 3 else { return [] }
        let keys = keys
        var lists: [Key] = []
        for trigram in Set((2..<text.count).map { UInt32(text[$0 - 2]) << 16 | UInt32(text[$0 - 1]) << 8 | UInt32(text[$0]) }) {
            var low = 0, high = keys.count
            while low < high { let middle = (low + high) / 2; if keys[middle].trigram < trigram { low = middle + 1 } else { high = middle } }
            guard low < keys.count, keys[low].trigram == trigram else { return [] }
            lists.append(keys[low])
        }
        lists.sort { $0.count < $1.count }
        var docs: [UInt32] = []
        docs.reserveCapacity(Int(lists[0].count))
        list(lists[0]) { docs.append($0); return true }
        for key in lists.dropFirst() where !docs.isEmpty {
            var kept = 0, i = 0
            list(key) { doc in
                while i < docs.count, docs[i] < doc { i += 1 }
                if i < docs.count, docs[i] == doc { docs[kept] = doc; kept += 1; i += 1 }
                return i < docs.count
            }
            docs.removeLast(docs.count - kept)
        }
        return docs.lazy.map(Int.init).filter { !self.isBuried($0) }
    }

    // MARK: Writing

    private struct Table {
        var docs: [Doc] = [], names: [Name] = [], paths: [UInt8] = [], text: [UInt8] = []
        mutating func add(_ path: some Collection<UInt8>, modified: UInt32, stamp: UInt32, kept: UnsafeBufferPointer<UInt8>?) {
            names.append(Name(number: Segment.number(path), doc: UInt64(docs.count)))
            docs.append(Doc(path: UInt32(paths.count), length: UInt32(path.count), modified: modified, stamp: stamp, text: UInt32(text.count), kept: UInt32(kept?.count ?? 0)))
            paths.append(contentsOf: path)
            if let kept { text.append(contentsOf: kept) }
        }
    }

    private static func put(_ delta: UInt32, _ out: inout [UInt8]) {
        var v = delta
        while v >= 0x80 { out.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        out.append(UInt8(v))
    }

    /// Writes a segment; `lists` calls back with each trigram in order and its files.
    private static func write(_ table: consuming Table, to file: URL, lists: ((UInt32, ArraySlice<UInt32>) throws -> Void) throws -> Void) throws -> Segment {
        table.names.sort { $0.number < $1.number }
        var header = Header()
        header.docs = UInt32(table.docs.count)
        try Safely.write(file) { out in
            var at = 0
            func put(_ bytes: UnsafeRawBufferPointer) throws { try out.write(bytes); at += bytes.count }
            func even() throws { if at & 7 != 0 { try [UInt8](repeating: 0, count: 8 - at & 7).withUnsafeBytes(put) } }
            try withUnsafeBytes(of: header, put)
            try table.docs.withUnsafeBytes(put); try even()
            header.names = UInt64(at); try table.names.withUnsafeBytes(put)
            header.paths = UInt64(at); try table.paths.withUnsafeBytes(put)
            header.text = UInt64(at); try table.text.withUnsafeBytes(put)
            header.postings = UInt64(at)
            var keys: [Key] = [], buffer: [UInt8] = [], start = at
            buffer.reserveCapacity(1 << 20)
            try lists { trigram, docs in
                keys.append(Key(trigram: trigram, count: UInt32(docs.count), start: UInt64(at - start + buffer.count)))
                var last: UInt32 = 0
                for doc in docs { Self.put(doc - last, &buffer); last = doc }
                if buffer.count >= 1 << 20 { try buffer.withUnsafeBytes(put); buffer.removeAll(keepingCapacity: true) }
            }
            try buffer.withUnsafeBytes(put); try even(); start = at
            header.keys = UInt64(at); try keys.withUnsafeBytes(put)
            header.end = UInt64(at)
            header.sum = header.check
            try out.seek(0)
            try withUnsafeBytes(of: header) { try out.write($0) }
        }
        guard let made = Segment(file) else { throw CocoaError(.fileReadCorruptFile) }
        return made
    }

    /// Trigrams and files held in memory before they are written: 32 MB.
    private static let pairs = 1 << 22

    /// Reads files, several at once, into as many segments as they take. `next` gives each its name.
    static func build(_ files: [Walk.File], reader: Text.Reader, next: () -> URL, cancelled: () -> Bool) throws -> [Segment] {
        var made: [Segment] = [], pairs: [UInt64] = [], table = Table()
        pairs.reserveCapacity(min(Self.pairs * 5 / 4, files.count * 2048 + 1024))
        func flush() throws {
            guard !table.docs.isEmpty else { return }
            let sorted = sort(pairs)
            made.append(try write(table, to: next()) { list in
                var docs: [UInt32] = [], i = 0
                while i < sorted.count {
                    let trigram = sorted[i] >> 32
                    docs.removeAll(keepingCapacity: true)
                    while i < sorted.count, sorted[i] >> 32 == trigram { docs.append(UInt32(truncatingIfNeeded: sorted[i])); i += 1 }
                    try list(UInt32(trigram), docs[...])
                }
            })
            table = Table()
            pairs.removeAll(keepingCapacity: true)
        }
        final class Worker: @unchecked Sendable {
            let reader = FileReader()
            // Only the parts used take memory.
            let seen = calloc(1 << 18, 8)!.assumingMemoryBound(to: UInt64.self), out = UnsafeMutablePointer<UInt32>.allocate(capacity: TextKinds.maxText + 1)
            deinit { free(seen); out.deallocate() }
        }
        struct Read { var trigrams: [UInt32]; var kept: [UInt8]? }
        let workers = Mutex<[Worker]>([]), group = 64
        var texts: [String: String] = [:]
        var waiting = files.filter { TextKinds.kind(name: ($0.path as NSString).lastPathComponent, size: $0.size) == true }.map(\.path)[...]
        for start in stride(from: 0, to: files.count, by: group) {
            if cancelled() { throw CancellationError() }
            let batch = Array(files[start..<min(files.count, start + group)])
            let documents = batch.indices.filter { TextKinds.kind(name: (batch[$0].path as NSString).lastPathComponent, size: batch[$0].size) == true }
            var kept: [Int: String] = [:]
            for n in documents {
                // Enough of those to come at once that starting the reader is worth it.
                if texts[batch[n].path] == nil {
                    let next = Array(waiting.prefix(128))
                    waiting.removeFirst(next.count)
                    texts = Dictionary(zip(next, reader(next))) { first, _ in first }
                }
                kept[n] = texts[batch[n].path]
            }
            let results = Mutex([Read?](repeating: nil, count: batch.count))
            DispatchQueue.concurrentPerform(iterations: min(4, batch.count)) { lane in
                let worker = workers.withLock { $0.popLast() } ?? Worker()
                for n in stride(from: lane, to: batch.count, by: 4) {
                    func trigrams(_ text: UnsafeBufferPointer<UInt8>) -> [UInt32] {
                        Array(UnsafeBufferPointer(start: worker.out, count: files_trigrams(text.baseAddress!, text.count, worker.seen, worker.out)))
                    }
                    var read: Read?
                    if documents.contains(n) {
                        // Also one with no text: so it isn't asked for again.
                        var text = Array((kept[n] ?? "").utf8.prefix(TextKinds.maxKept))
                        while let last = text.last, text.count == TextKinds.maxKept, last & 0x80 != 0 { text.removeLast() }
                        read = Read(trigrams: text.isEmpty ? [] : text.withUnsafeBufferPointer(trigrams), kept: text)
                    } else if let text = worker.reader.read(batch[n].path, building: true) {
                        read = Read(trigrams: trigrams(text), kept: nil)
                    } else {
                        read = Read(trigrams: [], kept: nil)
                    }
                    results.withLock { $0[n] = read }
                }
                workers.withLock { $0.append(worker) }
            }
            for (n, read) in results.withLock({ $0 }).enumerated() {
                guard let read else { continue }
                let doc = UInt64(table.docs.count)
                for trigram in read.trigrams { pairs.append(UInt64(trigram) << 32 | doc) }
                let file = batch[n], path = Array(file.path.utf8)
                let modified = UInt32(clamping: max(0, file.modified))
                if let kept = read.kept { kept.withUnsafeBufferPointer { table.add(path, modified: modified, stamp: file.stamp, kept: $0) } } else { table.add(path, modified: modified, stamp: file.stamp, kept: nil) }
            }
            if pairs.count >= Self.pairs || table.text.count > 1 << 30 { try flush() }
        }
        try flush()
        return made
    }

    /// By trigram; the files of each stay in order. Three passes over a byte each, where comparing takes twenty.
    private static func sort(_ pairs: [UInt64]) -> [UInt64] {
        var from = pairs, to = [UInt64](repeating: 0, count: pairs.count)
        for shift in [32, 40, 48] as [UInt64] {
            var starts = [Int](repeating: 0, count: 257)
            for pair in from { starts[Int(pair >> shift & 255) + 1] += 1 }
            for i in 1...256 { starts[i] += starts[i - 1] }
            for pair in from { let byte = Int(pair >> shift & 255); to[starts[byte]] = pair; starts[byte] += 1 }
            swap(&from, &to)
        }
        return from
    }

    /// Several segments as one, without the files that are gone. Reads none of the files again.
    static func merge(_ segments: [Segment], to file: URL) throws -> Segment? {
        var table = Table(), numbers: [[UInt32]] = []
        for segment in segments {
            numbers.append((0..<segment.docs).map { i in
                guard !segment.isBuried(i) else { return .max }
                let d = segment.doc(i)
                table.add(segment.bytes(segment.header.paths, d.path, d.length), modified: d.modified, stamp: d.stamp,
                          kept: d.kept > 0 ? segment.bytes(segment.header.text, d.text, d.kept) : nil)
                return UInt32(table.docs.count - 1)
            })
        }
        guard !table.docs.isEmpty else { return nil }
        return try write(table, to: file) { list in
            var places = [Int](repeating: 0, count: segments.count), docs: [UInt32] = []
            let keys = segments.map(\.keys)
            while true {
                var smallest = UInt32.max
                for n in segments.indices where places[n] < keys[n].count { smallest = min(smallest, keys[n][places[n]].trigram) }
                if smallest == .max { return }
                docs.removeAll(keepingCapacity: true)
                for n in segments.indices where places[n] < keys[n].count && keys[n][places[n]].trigram == smallest {
                    segments[n].list(keys[n][places[n]]) { let new = numbers[n][Int($0)]; if new != .max { docs.append(new) }; return true }
                    places[n] += 1
                }
                if !docs.isEmpty { try list(smallest, docs[...]) }
            }
        }
    }
}

private extension Segment.Header {
    var check: UInt64 { var copy = self; copy.sum = 0; return UInt64(withUnsafeBytes(of: copy) { files_sum(0, $0.baseAddress, $0.count) }) | 1 << 32 }
}
