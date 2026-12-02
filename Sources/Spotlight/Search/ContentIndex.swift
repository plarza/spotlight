import AppKit
import PDFKit

/// The text inside your files, so a file can be found by what it says.
///
/// Built with the file index, from the files its walk found: text files up
/// to a megabyte, and the text of PDFs and Word, RTF and OpenDocument files.
/// For every run of three letters (a trigram) the index lists the files
/// holding it, so a search reads only the files holding every trigram of
/// what was typed, and nearly every one it reads matches. Plain files are
/// read fresh from disk, so what a result says is what the file says now;
/// the text of PDFs and documents is kept in the index, since getting it out
/// again is slow. Files changed since the build are read directly.
///
/// Letters are matched without case, and any space, tab or line break
/// matches any other: "baby driver" finds it split across two lines.
///
/// The index is one file, mapped rather than read, laid out as:
/// a header; per file its path, size, time and kept text (24 bytes); the
/// trigrams in order, each with where its list is (16 bytes); the lists,
/// as differences between file numbers in variable-length bytes; the paths;
/// the kept text.
nonisolated enum ContentIndex {
    /// A file the walk found that may hold text.
    struct Candidate: Sendable {
        let path: String
        let size: Int
        let modified: Int
        let isDocument: Bool
    }

    struct Hit: Sendable {
        let path: String
        /// The line the text is on, cut down around it.
        let line: String
        let modified: Date
    }

    struct Mapped: Sendable {
        let data: Data
        let docs: Int
        let keys: Int
        let keysStart: Int
        let postingsStart: Int
        let pathsStart: Int
        let textStart: Int
        let builtAt: Date
    }

    static let file = Store.url("contents.idx")
    private static let magic: UInt32 = 0x5350_4354  // SPCT
    private static let version: UInt32 = 1
    private static let headerSize = 64
    private static let docSize = 24
    private static let keySize = 16

    /// Largest text file read.
    static let maxText = 1 << 20
    /// Largest PDF or document read.
    static let maxDocument = 64 << 20
    /// The most text kept from one PDF or document.
    static let maxKept = 512 << 10
    /// Trigram pairs held before they go to disk: 32 MB.
    private static let runPairs = 1 << 22

    // MARK: Which files

    private static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "mdx", "rst", "org", "tex", "csv", "tsv", "json", "jsonl", "yaml", "yml", "toml", "ini",
        "cfg", "conf", "xml", "plist", "html", "htm", "css", "scss", "sass", "less", "js", "mjs", "cjs", "ts", "tsx", "jsx", "mts",
        "cts", "swift", "rs", "go", "py", "pyi", "rb", "php", "java", "kt", "kts", "scala", "c", "h", "cc", "cpp", "cxx", "hpp",
        "hh", "m", "mm", "cs", "fs", "sh", "bash", "zsh", "fish", "lua", "sql", "vue", "svelte", "astro", "zig", "nim", "hs", "ml",
        "mli", "ex", "exs", "erl", "clj", "dart", "r", "jl", "nix", "tf", "hcl", "proto", "graphql", "gql", "gradle", "cmake", "mk",
        "dockerfile", "env", "properties", "srt", "vtt", "diff", "patch", "pl", "pm", "ps1", "bat", "vim", "el", "lisp", "scm",
        "elm", "sol", "asm", "s", "metal", "glsl", "wgsl", "hlsl", "eml", "ics", "vcf", "tsbuildinfo", "lock",
    ]
    private static let documentExtensions: Set<String> = ["pdf", "docx", "doc", "odt", "rtf"]
    private static let plainNames: Set<String> = [
        "readme", "license", "makefile", "dockerfile", "changelog", "gemfile", "procfile", "brewfile", "justfile", "notes", "todo",
    ]
    /// Folders whose files are made by tools, not written: their names are
    /// still indexed, their text is not.
    static let generatedFolders: Set<String> = ["vendor", "dist", "build", "out", "coverage", "Caches", "cache", "tmp", "logs"]

    /// Whether a file's text is worth indexing, from its name and size; nil
    /// if not, else whether it is a PDF or document whose text must be got
    /// out of it.
    static func kind(name: String, size: Int) -> Bool? {
        guard size > 0 else { return nil }
        let lower = name.lowercased()
        guard let dot = lower.lastIndex(of: "."), dot != lower.startIndex else {
            return plainNames.contains(lower) && size <= maxText ? false : nil
        }
        let ext = String(lower[lower.index(after: dot)...])
        if documentExtensions.contains(ext) { return size <= maxDocument ? true : nil }
        guard textExtensions.contains(ext), size <= maxText else { return nil }
        // Made by tools: lockfiles, minified and bundled code, data dumps.
        if ext == "lock" || lower.hasSuffix("-lock.json") || lower.hasSuffix("-lock.yaml") || lower.hasSuffix(".min.js")
            || lower.hasSuffix(".min.css") || lower.hasSuffix(".bundle.js") || lower == "tsconfig.tsbuildinfo" || ext == "tsbuildinfo" {
            return nil
        }
        if ext == "json" || ext == "jsonl" || ext == "csv" || ext == "tsv" || ext == "xml" || ext == "plist" {
            return size <= 100 << 10 ? false : nil
        }
        return false
    }

    /// For files FSEvents reported: plain text files outside generated folders.
    static func isPlainText(path: String) -> Bool {
        let parts = path.split(separator: "/")
        guard !parts.dropLast().contains(where: { generatedFolders.contains(String($0)) }) else { return false }
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int else { return false }
        return kind(name: String(parts.last ?? ""), size: size) == false
    }

    // MARK: Folding

    /// Letters lower-cased, and every kind of space one space: the same
    /// length, so a place in the folded text is the same place in the file.
    private static let foldTable: [UInt8] = (0..<256).map { byte in
        switch byte {
        case 65...90: UInt8(byte + 32)
        case 9...13: 32
        default: UInt8(byte)
        }
    }

    private static func fold(_ bytes: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) {
        out.removeAll(keepingCapacity: true)
        foldTable.withUnsafeBufferPointer { table in
            for byte in bytes { out.append(table[Int(byte)]) }
        }
    }

    // MARK: Building

    /// Writes the index of `candidates` to `file`. Returns how many files it
    /// holds, or -1 when it could not be written. The text of documents
    /// that have not changed is taken from the index already there.
    static func build(_ candidates: [Candidate], to file: URL = ContentIndex.file, progress: (Int) -> Void) -> Int {
        let old = open(file)
        var kept: [String: (modified: Int, size: Int, offset: Int, length: Int)] = [:]
        if let old {
            old.data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                for doc in 0..<old.docs {
                    let record = Self.doc(doc, base: base)
                    guard record.textLength > 0 else { continue }
                    kept[path(record, base: base, map: old)] = (Int(record.modified), Int(record.size), Int(record.textOffset),
                                                                 Int(record.textLength))
                }
            }
        }

        let temp = file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".building")
        guard let docs = FileIndex.Spill(temp.appendingPathExtension("docs")),
              let paths = FileIndex.Spill(temp.appendingPathExtension("paths")),
              let texts = FileIndex.Spill(temp.appendingPathExtension("text")),
              let runs = FileIndex.Spill(temp.appendingPathExtension("runs")),
              let keys = FileIndex.Spill(temp.appendingPathExtension("keys")),
              let postings = FileIndex.Spill(temp.appendingPathExtension("postings"))
        else { return -1 }

        var pairs: [UInt64] = []
        pairs.reserveCapacity(runPairs + (maxKept + maxText))
        var runBounds: [(start: Int, end: Int)] = []
        // One bit per possible trigram: which this file has had already.
        var seen = [UInt64](repeating: 0, count: 1 << 18)
        var touched: [UInt32] = []
        touched.reserveCapacity(1 << 16)
        var buffer = [UInt8](repeating: 0, count: maxText)
        var folded: [UInt8] = []
        folded.reserveCapacity(maxText + maxKept)
        var count: UInt32 = 0

        func put<T>(_ value: T, _ spill: FileIndex.Spill) { withUnsafeBytes(of: value) { spill.buffer.append(contentsOf: $0) } }

        /// The pairs so far, in order, to the runs file: per trigram, how
        /// many files, then their numbers.
        func flushRun() {
            guard !pairs.isEmpty else { return }
            pairs.sort()
            let start = runs.count
            var i = 0
            while i < pairs.count {
                let trigram = UInt32(pairs[i] >> 32)
                var j = i
                while j < pairs.count, UInt32(pairs[j] >> 32) == trigram { j += 1 }
                put(trigram, runs)
                put(UInt32(j - i), runs)
                var last: UInt32 = 0
                for k in i..<j {
                    let doc = UInt32(truncatingIfNeeded: pairs[k])
                    putVarint(doc - last, into: &runs.buffer)
                    last = doc
                }
                runs.flushIfFull()
                i = j
            }
            runBounds.append((start, runs.count))
            pairs.removeAll(keepingCapacity: true)
        }

        /// The trigrams of one file's text, as pairs.
        func add(_ text: UnsafeBufferPointer<UInt8>) {
            fold(text, into: &folded)
            guard folded.count >= 3 else { return }
            folded.withUnsafeBufferPointer { f in
                var t = UInt32(f[0]) << 8 | UInt32(f[1])
                for i in 2..<f.count {
                    t = (t << 8 | UInt32(f[i])) & 0xFF_FFFF
                    let word = Int(t >> 6), bit = UInt64(1) << UInt64(t & 63)
                    if seen[word] & bit == 0 {
                        seen[word] |= bit
                        touched.append(t)
                    }
                }
            }
            for t in touched {
                pairs.append(UInt64(t) << 32 | UInt64(count))
                seen[Int(t >> 6)] = 0
            }
            touched.removeAll(keepingCapacity: true)
        }

        func record(_ candidate: Candidate, textOffset: Int, textLength: Int) {
            let bytes = Array(candidate.path.utf8)
            put(UInt32(paths.count), docs)
            put(UInt32(bytes.count), docs)
            put(UInt32(clamping: max(0, candidate.modified)), docs)
            put(UInt32(clamping: candidate.size), docs)
            put(UInt32(textOffset), docs)
            put(UInt32(textLength), docs)
            paths.buffer.append(contentsOf: bytes)
            docs.flushIfFull()
            paths.flushIfFull()
            count += 1
        }

        for (number, candidate) in candidates.enumerated() {
            if number % 500 == 0 { progress(number) }
            if count == UInt32.max - 1 || texts.count > 3 << 30 { break }
            if candidate.isDocument {
                // Kept from the last build if the file is as it was then.
                var text: [UInt8]
                if let old, let previous = kept[candidate.path], previous.modified == candidate.modified, previous.size == candidate.size {
                    let start = old.textStart + previous.offset
                    text = old.data.withUnsafeBytes { Array($0[start..<start + previous.length]) }
                } else {
                    text = autoreleasepool { Array(extract(candidate.path).utf8) }
                }
                if text.count > maxKept {
                    var end = maxKept
                    while end > 0, text[end] & 0xC0 == 0x80 { end -= 1 }
                    text.removeLast(text.count - end)
                }
                guard !text.isEmpty else { continue }
                let offset = texts.count
                texts.buffer.append(contentsOf: text)
                texts.flushIfFull()
                text.withUnsafeBufferPointer { add($0) }
                record(candidate, textOffset: offset, textLength: text.count)
            } else {
                let length = read(candidate.path, into: &buffer, building: true)
                guard length > 0 else { continue }
                let isText = buffer.withUnsafeBufferPointer { b in
                    // A zero byte near the start: not text (or UTF-16).
                    memchr(b.baseAddress!, 0, min(length, 8192)) == nil
                }
                guard isText else { continue }
                buffer.withUnsafeBufferPointer { add(UnsafeBufferPointer(rebasing: $0[..<length])) }
                record(candidate, textOffset: 0, textLength: 0)
            }
            if pairs.count >= runPairs { flushRun() }
        }
        flushRun()
        progress(candidates.count)
        let total = merge(runs: runs, bounds: runBounds, keys: keys, postings: postings)

        FileManager.default.createFile(atPath: temp.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: temp) else { return -1 }
        var header = Data()
        func head<T>(_ value: T) { withUnsafeBytes(of: value) { header.append(contentsOf: $0) } }
        head(magic)
        head(version)
        head(count)
        head(UInt32(total))
        head(UInt64(postings.count))
        head(UInt64(paths.count))
        head(UInt64(texts.count))
        head(Date().timeIntervalSinceReferenceDate)
        header.append(Data(count: headerSize - header.count))
        out.write(header)
        for spill in [docs, keys, postings, paths, texts] { spill.append(to: out) }
        try? out.close()
        _ = try? FileManager.default.replaceItemAt(file, withItemAt: temp)
        if !FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.moveItem(at: temp, to: file) }
        return Int(count)
    }

    /// Builds in a process of its own (this app, run with
    /// `--build-contents`), at background priority: reading a textbook's
    /// PDF takes hundreds of megabytes, and all of it goes back to macOS
    /// when the process ends, not some time after. The process is the app
    /// itself, so it reads with the app's Full Disk Access.
    @concurrent static func buildApart(_ candidates: [Candidate], progress: @escaping @MainActor (Int) -> Void) async {
        let list = file.deletingLastPathComponent().appendingPathComponent("contents.candidates")
        var data = Data()
        for candidate in candidates {
            data.append(contentsOf: "\(candidate.isDocument ? 1 : 0)\t\(candidate.size)\t\(candidate.modified)\t\(candidate.path)".utf8)
            data.append(0)
        }
        guard (try? data.write(to: list)) != nil, let executable = Bundle.main.executableURL else { return }
        defer { try? FileManager.default.removeItem(at: list) }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--build-contents", list.path]
        process.qualityOfService = .background
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Each line it writes is how many files it has read.
        output.fileHandleForReading.readabilityHandler = { handle in
            let text = String(decoding: handle.availableData, as: UTF8.self)
            if let done = text.split(separator: "\n").last.flatMap({ Int($0) }) { Task { @MainActor in progress(done) } }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in done.resume() }
            if (try? process.run()) == nil {
                process.terminationHandler = nil
                done.resume()
            }
        }
        output.fileHandleForReading.readabilityHandler = nil
    }

    /// `Spotlight --build-contents <list>`: the build `buildApart` asks for.
    static func buildFromList(_ path: String) -> Int {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return -1 }
        let candidates = data.split(separator: 0).compactMap { record -> Candidate? in
            let fields = record.split(separator: UInt8(ascii: "\t"), maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, let size = Int(String(decoding: fields[1], as: UTF8.self)),
                  let modified = Int(String(decoding: fields[2], as: UTF8.self)) else { return nil }
            return Candidate(path: String(decoding: fields[3], as: UTF8.self), size: size, modified: modified,
                             isDocument: fields[0].first == UInt8(ascii: "1"))
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        return build(candidates) { print($0) }
    }

    /// Joins the runs into one list per trigram. The files in each run come
    /// after those in the one before, so a trigram's list is its lists in
    /// the runs one after another. Returns how many trigrams there are.
    private static func merge(runs: FileIndex.Spill, bounds: [(start: Int, end: Int)], keys: FileIndex.Spill,
                              postings: FileIndex.Spill) -> Int {
        guard let data = runs.mapped() else { return 0 }
        var total = 0
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            struct Cursor { var at: Int; let end: Int; var trigram: UInt32; var count: Int }
            func load(_ cursor: inout Cursor) -> Bool {
                guard cursor.at < cursor.end else { return false }
                let p = UnsafeRawPointer(base + cursor.at)
                cursor.trigram = p.loadUnaligned(as: UInt32.self)
                cursor.count = Int(p.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                cursor.at += 8
                return true
            }
            var cursors: [Cursor] = []
            for bound in bounds {
                var cursor = Cursor(at: bound.start, end: bound.end, trigram: 0, count: 0)
                if load(&cursor) { cursors.append(cursor) }
            }
            while !cursors.isEmpty {
                var smallest = UInt32.max
                for cursor in cursors where cursor.trigram < smallest { smallest = cursor.trigram }
                let offset = UInt64(postings.count)
                var length: UInt32 = 0
                var last: UInt32 = 0
                var first = true
                var index = 0
                while index < cursors.count {
                    guard cursors[index].trigram == smallest else { index += 1; continue }
                    var doc: UInt32 = 0
                    for _ in 0..<cursors[index].count {
                        doc &+= readVarint(base, &cursors[index].at)
                        putVarint(first ? doc : doc - last, into: &postings.buffer)
                        first = false
                        last = doc
                    }
                    length += UInt32(cursors[index].count)
                    postings.flushIfFull()
                    if load(&cursors[index]) { index += 1 } else { cursors.remove(at: index) }
                }
                withUnsafeBytes(of: smallest) { keys.buffer.append(contentsOf: $0) }
                withUnsafeBytes(of: length) { keys.buffer.append(contentsOf: $0) }
                withUnsafeBytes(of: offset) { keys.buffer.append(contentsOf: $0) }
                keys.flushIfFull()
                total += 1
            }
        }
        return total
    }

    /// The start of a file, up to `maxText` bytes, into `buffer`. Returns
    /// how many bytes were read; 0 when it could not be.
    private static func read(_ path: String, into buffer: inout [UInt8], building: Bool = false) -> Int {
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return 0 }
        defer { close(fd) }
        // A build reads past the file cache: it should not push out what
        // you are using.
        if building { _ = fcntl(fd, F_NOCACHE, 1) }
        var total = 0
        buffer.withUnsafeMutableBytes { raw in
            while total < raw.count {
                let n = Darwin.read(fd, raw.baseAddress! + total, raw.count - total)
                if n <= 0 { break }
                total += n
            }
        }
        return total
    }

    /// The text of a PDF or document.
    private static func extract(_ path: String) -> String {
        let url = URL(fileURLWithPath: path)
        if url.pathExtension.lowercased() == "pdf" {
            // Page by page, until there is as much as is kept: a textbook's
            // text at once takes hundreds of megabytes.
            guard let document = PDFDocument(url: url), !document.isLocked else { return "" }
            var text = ""
            for index in 0..<document.pageCount where text.utf8.count < maxKept {
                autoreleasepool {
                    if let page = document.page(at: index)?.string { text += page + "\n" }
                }
            }
            return text
        }
        return (try? NSAttributedString(url: url, options: [:], documentAttributes: nil))?.string ?? ""
    }

    private static func putVarint(_ value: UInt32, into out: inout [UInt8]) {
        var v = value
        while v >= 0x80 {
            out.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        out.append(UInt8(v))
    }

    private static func readVarint(_ base: UnsafePointer<UInt8>, _ at: inout Int) -> UInt32 {
        var value: UInt32 = 0, shift: UInt32 = 0
        while true {
            let byte = base[at]
            at += 1
            value |= UInt32(byte & 0x7F) << shift
            if byte < 0x80 { return value }
            shift += 7
        }
    }

    // MARK: Opening

    /// Maps the index file, if there is a good one.
    static func open(_ file: URL = ContentIndex.file) -> Mapped? {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped), data.count >= headerSize else { return nil }
        return data.withUnsafeBytes { raw -> Mapped? in
            guard raw.load(fromByteOffset: 0, as: UInt32.self) == magic, raw.load(fromByteOffset: 4, as: UInt32.self) == version
            else { return nil }
            let docs = Int(raw.load(fromByteOffset: 8, as: UInt32.self))
            let keys = Int(raw.load(fromByteOffset: 12, as: UInt32.self))
            let postings = Int(raw.loadUnaligned(fromByteOffset: 16, as: UInt64.self))
            let paths = Int(raw.loadUnaligned(fromByteOffset: 24, as: UInt64.self))
            let texts = Int(raw.loadUnaligned(fromByteOffset: 32, as: UInt64.self))
            let builtAt = raw.loadUnaligned(fromByteOffset: 40, as: Double.self)
            let keysStart = headerSize + docs * docSize
            let postingsStart = keysStart + keys * keySize
            let pathsStart = postingsStart + postings
            let textStart = pathsStart + paths
            guard data.count >= textStart + texts else { return nil }
            return Mapped(data: data, docs: docs, keys: keys, keysStart: keysStart, postingsStart: postingsStart, pathsStart: pathsStart,
                          textStart: textStart, builtAt: Date(timeIntervalSinceReferenceDate: builtAt))
        }
    }

    private struct Doc {
        let pathOffset: UInt32, pathLength: UInt32, modified: UInt32, size: UInt32, textOffset: UInt32, textLength: UInt32
    }

    private static func doc(_ index: Int, base: UnsafeRawPointer) -> Doc {
        let p = base.advanced(by: headerSize + index * docSize)
        return Doc(pathOffset: p.loadUnaligned(as: UInt32.self), pathLength: p.loadUnaligned(fromByteOffset: 4, as: UInt32.self),
                   modified: p.loadUnaligned(fromByteOffset: 8, as: UInt32.self), size: p.loadUnaligned(fromByteOffset: 12, as: UInt32.self),
                   textOffset: p.loadUnaligned(fromByteOffset: 16, as: UInt32.self),
                   textLength: p.loadUnaligned(fromByteOffset: 20, as: UInt32.self))
    }

    private static func path(_ doc: Doc, base: UnsafeRawPointer, map: Mapped) -> String {
        let p = base.advanced(by: map.pathsStart + Int(doc.pathOffset)).assumingMemoryBound(to: UInt8.self)
        return String(decoding: UnsafeBufferPointer(start: p, count: Int(doc.pathLength)), as: UTF8.self)
    }

    // MARK: Searching

    /// The files holding `text`, newest first. `fresh` are files changed
    /// since the index was built: read directly, and listed first.
    /// Stops early, with what it has, when `cancelled` says so.
    static func search(_ text: String, in map: Mapped?, fresh: [String], limit: Int, cancelled: () -> Bool) -> [Hit] {
        var query: [UInt8] = []
        Array(text.utf8).withUnsafeBufferPointer { fold($0, into: &query) }
        // Spaces at the ends are not what was meant.
        while query.first == 32 { query.removeFirst() }
        while query.last == 32 { query.removeLast() }
        guard query.count >= 3 else { return [] }

        var hits: [Hit] = []
        var done: Set<String> = []
        var buffer = [UInt8](repeating: 0, count: maxText)
        var folded: [UInt8] = []

        /// The line holding the text in `raw`, if it does.
        func match(_ raw: UnsafeBufferPointer<UInt8>) -> String? {
            fold(raw, into: &folded)
            var found: Int?
            folded.withUnsafeBufferPointer { f in
                query.withUnsafeBufferPointer { q in
                    FileIndex.occurrences(of: q, in: f.baseAddress!, count: f.count) { found = $0; return false }
                }
            }
            return found.map { snippet(raw, at: $0, length: query.count) }
        }

        // Changed since the build: read as they are now.
        for path in fresh.prefix(400) {
            guard hits.count < limit, !cancelled() else { break }
            done.insert(path)
            let length = read(path, into: &buffer)
            guard length > 0 else { continue }
            if let line = buffer.withUnsafeBufferPointer({ b in
                memchr(b.baseAddress!, 0, min(length, 8192)) == nil ? match(UnsafeBufferPointer(rebasing: b[..<length])) : nil
            }) {
                let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? Date()
                hits.append(Hit(path: path, line: line, modified: modified))
            }
        }

        guard let map, map.docs > 0, hits.count < limit else { return hits }
        map.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let bytes = base.assumingMemoryBound(to: UInt8.self)

            // Each trigram's list, shortest first: the files with all of them.
            var trigrams: Set<UInt32> = []
            for i in 2..<query.count { trigrams.insert(UInt32(query[i - 2]) << 16 | UInt32(query[i - 1]) << 8 | UInt32(query[i])) }
            var lists: [(count: Int, offset: Int)] = []
            for trigram in trigrams {
                guard let list = lookup(trigram, base: base, map: map) else { return }
                lists.append(list)
            }
            lists.sort { $0.count < $1.count }
            var candidates = decode(lists[0], bytes: bytes, map: map)
            for list in lists.dropFirst() where !candidates.isEmpty {
                candidates = intersect(candidates, list, bytes: bytes, map: map)
            }

            // Newest first, read until there are enough.
            let records = candidates.map { doc(Int($0), base: base) }
            let order = records.indices.sorted { records[$0].modified > records[$1].modified }
            var reads = 0
            for index in order {
                guard hits.count < limit, reads < 4000 else { break }
                if reads % 32 == 0, cancelled() { break }
                reads += 1
                let record = records[index]
                let path = path(record, base: base, map: map)
                guard !done.contains(path) else { continue }
                var line: String?
                if record.textLength > 0 {
                    guard FileManager.default.fileExists(atPath: path) else { continue }
                    line = match(UnsafeBufferPointer(start: bytes + map.textStart + Int(record.textOffset), count: Int(record.textLength)))
                } else {
                    let length = read(path, into: &buffer)
                    guard length > 0 else { continue }
                    line = buffer.withUnsafeBufferPointer { match(UnsafeBufferPointer(rebasing: $0[..<length])) }
                }
                if let line {
                    hits.append(Hit(path: path, line: line, modified: Date(timeIntervalSince1970: Double(record.modified))))
                }
            }
        }
        return hits
    }

    /// A trigram's list: how many files, and where it starts.
    private static func lookup(_ trigram: UInt32, base: UnsafeRawPointer, map: Mapped) -> (count: Int, offset: Int)? {
        var low = 0, high = map.keys - 1
        while low <= high {
            let middle = (low + high) / 2
            let p = base.advanced(by: map.keysStart + middle * keySize)
            let key = p.loadUnaligned(as: UInt32.self)
            if key == trigram {
                return (Int(p.loadUnaligned(fromByteOffset: 4, as: UInt32.self)), Int(p.loadUnaligned(fromByteOffset: 8, as: UInt64.self)))
            }
            if key < trigram { low = middle + 1 } else { high = middle - 1 }
        }
        return nil
    }

    private static func decode(_ list: (count: Int, offset: Int), bytes: UnsafePointer<UInt8>, map: Mapped) -> [UInt32] {
        var out: [UInt32] = []
        out.reserveCapacity(list.count)
        var at = map.postingsStart + list.offset
        var doc: UInt32 = 0
        for _ in 0..<list.count {
            doc &+= readVarint(bytes, &at)
            out.append(doc)
        }
        return out
    }

    /// The files in both, the list read as it is walked.
    private static func intersect(_ docs: [UInt32], _ list: (count: Int, offset: Int), bytes: UnsafePointer<UInt8>, map: Mapped) -> [UInt32] {
        var out: [UInt32] = []
        var at = map.postingsStart + list.offset
        var doc: UInt32 = 0
        var read = 0
        var i = 0
        while read < list.count, i < docs.count {
            doc &+= readVarint(bytes, &at)
            read += 1
            while i < docs.count, docs[i] < doc { i += 1 }
            if i < docs.count, docs[i] == doc {
                out.append(doc)
                i += 1
            }
        }
        return out
    }

    /// The line around a match, cut to a little before it and more after,
    /// on whole characters, with its spaces run together.
    private static func snippet(_ raw: UnsafeBufferPointer<UInt8>, at position: Int, length: Int) -> String {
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
