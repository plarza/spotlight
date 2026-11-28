import AppKit
import CoreServices

/// A private index of your files, for instant search by name.
///
/// The index is a file Spotlight maps into memory rather than reads: its
/// pages belong to the file cache, which macOS reclaims at will, so even a
/// million files cost the app next to nothing. A search is one pass of
/// `memmem` over the names. Changes since the index was built arrive from
/// FSEvents and are kept beside it until the next rebuild.
final class FileIndex: Feature {
    static let shared = FileIndex()
    let setting = Pref.files
    let needsAccessibility = false

    struct Hit {
        let path: String
        let isDirectory: Bool
        let score: Double
        let modified: Date?
    }

    enum State: Equatable {
        case needsAccess
        case building(Int)
        case ready(Int)
        case off
    }

    @Published private(set) var state = State.off
    /// Called on the main thread when the state changes.
    var onState: (() -> Void)?

    private var map: Data?
    private var count = 0
    private var namesStart = 0
    private var foldedStart = 0
    private var foldedLength = 0
    private var builtAt = Date.distantPast

    private let lock = NSLock()
    /// Changes since the index was built.
    private var added: [String: Bool] = [:]
    private var removed: Set<String> = []
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "file index", qos: .utility)
    private var building = false
    private var running = false
    private var accessTimer: Timer?

    private static let file = Store.url("files.idx")
    private static let magic: UInt32 = 0x5350_4649  // SPFI
    private static let version: UInt32 = 2
    private static let entrySize = 24

    // MARK: Lifecycle

    func start() {
        running = true
        guard Permissions.hasFullDiskAccess else {
            setState(.needsAccess)
            // Granted in System Settings: noticed within a few seconds.
            let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
                guard Permissions.hasFullDiskAccess else { return }
                self?.accessTimer?.invalidate()
                self?.accessTimer = nil
                self?.start()
            }
            RunLoop.main.add(timer, forMode: .common)
            accessTimer = timer
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.open()
            DispatchQueue.main.async {
                self.setState(self.map == nil ? .building(0) : .ready(self.count))
                self.watch()
                if self.map == nil || -self.builtAt.timeIntervalSinceNow > 12 * 3600 { self.rebuild() }
            }
        }
    }

    func stop() {
        running = false
        accessTimer?.invalidate()
        accessTimer = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        queue.async { [weak self] in
            self?.lock.withLock { self?.map = nil }
        }
        setState(.off)
    }

    func refresh() {
        // Scopes or ignored folders may have changed.
        let signature = (Pref.strings(Pref.filesScopes) + ["|"] + Pref.strings(Pref.filesIgnored)).joined(separator: "\u{1}")
        if signature != lastSignature, lastSignature != nil, running { rebuild() }
        lastSignature = signature
    }
    private var lastSignature: String?

    private func setState(_ state: State) {
        self.state = state
        onState?()
    }

    // MARK: Building

    private var scopes: [String] { Pref.strings(Pref.filesScopes).map(\.expandingTilde) }

    /// Rebuilds the whole index in the background, at the lowest priority:
    /// macOS slows its disk reads so nothing you are doing waits on it.
    func rebuild() {
        guard !building, running, Permissions.hasFullDiskAccess else { return }
        building = true
        let scopes = self.scopes
        let ignored = Pref.strings(Pref.filesIgnored)
        let thread = Thread { [weak self] in
            let total = Self.build(scopes: scopes, ignored: ignored) { found in
                DispatchQueue.main.async {
                    if case .ready = self?.state {} else { self?.setState(.building(found)) }
                }
            }
            self?.queue.async {
                guard let self else { return }
                self.open()
                self.lock.withLock {
                    self.added = [:]
                    self.removed = []
                }
                DispatchQueue.main.async {
                    self.building = false
                    if self.running { self.setState(total >= 0 ? .ready(self.count) : .ready(0)) }
                }
            }
        }
        thread.qualityOfService = .background
        thread.name = "file index build"
        thread.start()
    }

    /// The folders not to go into, as names ("node_modules") or full paths
    /// ("~/Library").
    private struct Ignore {
        let names: Set<String>
        let paths: Set<String>

        init(_ list: [String]) {
            var names: Set<String> = [], paths: Set<String> = []
            for item in list {
                if item.contains("/") { paths.insert(item.expandingTilde) } else { names.insert(item) }
            }
            self.names = names
            self.paths = paths
        }

        func skips(name: String, path: String) -> Bool {
            names.contains(name) || paths.contains(path)
        }
    }

    private static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "photoslibrary", "xcodeproj", "xcworkspace", "playground", "pkg", "rtfd", "key",
        "pages", "numbers", "logicx", "band", "fcpbundle", "musiclibrary", "tvlibrary", "imovielibrary", "xcarchive",
        "plugin", "kext", "appex", "lproj", "nib", "xcassets", "scriptd", "workflow", "sparsebundle", "photolibrary",
    ]

    /// Walks the scopes and writes the index. Returns the number of entries.
    private static func build(scopes: [String], ignored: [String], progress: (Int) -> Void) -> Int {
        let ignore = Ignore(ignored)
        let temp = file.deletingLastPathComponent().appendingPathComponent("files.idx.building")
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: temp) else { return -1 }
        var entries = Data(), names = Data(), folded = Data()
        entries.reserveCapacity(1 << 20)
        var count: UInt32 = 0
        // Entries go to the file as they come; the names are kept until the
        // end, then appended.
        out.write(Data(count: 32))

        func add(parent: UInt32, name: UnsafePointer<CChar>, length: Int, isDirectory: Bool, isPackage: Bool, modified: Int) {
            let nameOffset = UInt32(names.count)
            names.append(UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), count: length)
            names.append(0)
            let foldedOffset = UInt32(folded.count)
            let bytes = UnsafeBufferPointer(start: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), count: length)
            if bytes.allSatisfy({ $0 < 128 }) {
                folded.append(contentsOf: bytes.map { $0 >= 65 && $0 <= 90 ? $0 + 32 : $0 })
            } else {
                let text = String(decoding: bytes, as: UTF8.self).folded
                folded.append(contentsOf: Array(text.utf8))
            }
            let foldedCount = folded.count - Int(foldedOffset)
            folded.append(0)
            var record = [UInt8](repeating: 0, count: entrySize)
            func put<T>(_ value: T, _ at: Int) { withUnsafeBytes(of: value) { for (i, b) in $0.enumerated() { record[at + i] = b } } }
            put(parent, 0)
            put(nameOffset, 4)
            put(UInt16(min(length, 65535)), 8)
            put(UInt16((isDirectory ? 1 : 0) | (isPackage ? 2 : 0)), 10)
            put(foldedOffset, 12)
            put(UInt16(min(foldedCount, 65535)), 16)
            put(UInt32(max(0, modified / 60)), 20)
            entries.append(contentsOf: record)
            count += 1
            if entries.count >= 1 << 20 {
                out.write(entries)
                entries.removeAll(keepingCapacity: true)
            }
            if count % 20000 == 0 { progress(Int(count)) }
        }

        for scope in scopes {
            guard FileManager.default.fileExists(atPath: scope) else { continue }
            let root = count
            scope.withCString { add(parent: .max, name: $0, length: strlen($0), isDirectory: true, isPackage: false, modified: 0) }
            var parents: [UInt32] = [root]
            scope.withCString { pointer in
                var paths: [UnsafeMutablePointer<CChar>?] = [strdup(pointer), nil]
                defer { free(paths[0]) }
                guard let fts = fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return }
                defer { fts_close(fts) }
                while let node = fts_read(fts) {
                    let level = Int(node.pointee.fts_level)
                    let info = Int32(node.pointee.fts_info)
                    guard level > 0 else { continue }
                    if info == FTS_DP || info == FTS_DNR || info == FTS_ERR || info == FTS_NS { continue }
                    let name = withUnsafePointer(to: &node.pointee.fts_name) { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) }
                    let length = Int(node.pointee.fts_namelen)
                    let isDirectory = info == FTS_D
                    let nameString = isDirectory ? String(cString: name) : ""
                    if isDirectory {
                        let path = String(cString: node.pointee.fts_path)
                        // Hidden folders and ignored ones are not gone into.
                        // Hidden folders, ignored ones, and ".noindex" ones (the
                        // macOS way of saying "do not index") are not gone into.
                        if nameString.hasPrefix(".") || nameString.hasSuffix(".noindex") || ignore.skips(name: nameString, path: path) {
                            fts_set(fts, node, FTS_SKIP)
                            continue
                        }
                    }
                    let ext = isDirectory ? (nameString as NSString).pathExtension.lowercased() : ""
                    let isPackage = isDirectory && packageExtensions.contains(ext)
                    if isPackage { fts_set(fts, node, FTS_SKIP) }
                    let modified = node.pointee.fts_statp.map { Int($0.pointee.st_mtimespec.tv_sec) } ?? 0
                    while parents.count > level { parents.removeLast() }
                    let parent = parents[level - 1]
                    let index = count
                    add(parent: parent, name: name, length: length, isDirectory: isDirectory && !isPackage, isPackage: isPackage,
                        modified: modified)
                    if isDirectory, !isPackage { parents.append(index) }
                }
            }
        }
        out.write(entries)
        out.write(names)
        out.write(folded)
        var header = Data()
        func put<T>(_ value: T) { withUnsafeBytes(of: value) { header.append(contentsOf: $0) } }
        put(magic)
        put(version)
        put(count)
        put(UInt32(names.count))
        put(UInt32(folded.count))
        put(UInt32(0))
        put(Date().timeIntervalSinceReferenceDate)
        try? out.seek(toOffset: 0)
        out.write(header)
        try? out.close()
        _ = try? FileManager.default.replaceItemAt(file, withItemAt: temp)
        if !FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.moveItem(at: temp, to: file) }
        return Int(count)
    }

    /// Maps the index file. On the index queue.
    private func open() {
        guard let data = try? Data(contentsOf: Self.file, options: .alwaysMapped), data.count >= 32 else {
            lock.withLock { map = nil }
            return
        }
        let header = data.withUnsafeBytes { raw -> (UInt32, UInt32, UInt32, UInt32, UInt32, Double) in
            (raw.load(fromByteOffset: 0, as: UInt32.self), raw.load(fromByteOffset: 4, as: UInt32.self),
             raw.load(fromByteOffset: 8, as: UInt32.self), raw.load(fromByteOffset: 12, as: UInt32.self),
             raw.load(fromByteOffset: 16, as: UInt32.self), raw.load(fromByteOffset: 24, as: Double.self))
        }
        guard header.0 == Self.magic, header.1 == Self.version else { return }
        let count = Int(header.2)
        let namesStart = 32 + count * Self.entrySize
        guard data.count >= namesStart + Int(header.3) + Int(header.4) else { return }
        lock.withLock {
            self.map = data
            self.count = count
            self.namesStart = namesStart
            self.foldedStart = namesStart + Int(header.3)
            self.foldedLength = Int(header.4)
            self.builtAt = Date(timeIntervalSinceReferenceDate: header.5)
        }
    }

    // MARK: Watching

    private func watch() {
        guard stream == nil else { return }
        let paths = scopes as CFArray
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let index = Unmanaged<FileIndex>.fromOpaque(info!).takeUnretainedValue()
            guard let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            index.heard(list, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagIgnoreSelf)
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               1.5, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    /// On the index queue.
    private func heard(_ paths: [String], flags: [FSEventStreamEventFlags]) {
        let ignore = Ignore(Pref.strings(Pref.filesIgnored))
        var rescan = false
        lock.lock()
        for (path, flag) in zip(paths, flags) {
            if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 { rescan = true; continue }
            let components = path.split(separator: "/")
            // Inside something not indexed: hidden folders, ignored ones, packages.
            if components.dropLast().contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".noindex") || ignore.names.contains(String($0))
                || Self.packageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) { continue }
            if ignore.paths.contains(where: { path.hasPrefix($0 + "/") || path == $0 }) { continue }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
                removed.remove(path)
                added[path] = isDirectory.boolValue
            } else {
                added[path] = nil
                removed.insert(path)
            }
        }
        let overflow = added.count + removed.count > 20000
        lock.unlock()
        if rescan || overflow { DispatchQueue.main.async { self.rebuild() } }
    }

    // MARK: Searching

    /// The best matches by name. Several words narrow it down: the last is
    /// matched against the name, the others against the folders above it
    /// ("spotlight readme").
    /// - Parameter strong: only names that start with the text, or have a
    ///   word that does: for the launcher, where a loose match is noise.
    func search(_ text: String, limit: Int = 50, strong: Bool = false, isCancelled: () -> Bool = { false }) -> [Hit] {
        let words = text.trimmed.folded.split(separator: " ").map(String.init)
        guard let last = words.last, !last.isEmpty else { return [] }
        let context = words.dropLast()
        let (data, count, namesStart, foldedStart, foldedLength, added, removed) = lock.withLock {
            (map, self.count, self.namesStart, self.foldedStart, self.foldedLength, self.added, self.removed)
        }
        var hits: [Hit] = []
        var seen: Set<String> = []
        let query = Array(last.utf8)
        // The index keeps times as minutes since 1970.
        let now = Date().timeIntervalSince1970 / 60

        func consider(_ path: String, name: String, isDirectory: Bool, base: Double, modifiedMinutes: Double?) {
            guard !seen.contains(path), !strong || base >= 0.8 else { return }
            if !context.isEmpty {
                let folders = path.folded
                guard context.allSatisfy({ folders.contains($0) }) else { return }
            }
            // Gone since the index was built, or its folder is.
            if !removed.isEmpty {
                var current = path
                while current.count > 1 {
                    if removed.contains(current) { return }
                    current = (current as NSString).deletingLastPathComponent
                }
            }
            seen.insert(path)
            var score = base
            // Shorter names and paths, recent changes, and folders a person
            // keeps things in rank higher.
            score -= Double(name.count - last.count) * 0.004
            score -= Double(path.split(separator: "/").count) * 0.006
            if let modifiedMinutes, modifiedMinutes > 0 {
                let days = (now - modifiedMinutes) / 1440
                score += max(0, 0.12 * (1 - days / 60))
            }
            if path.contains("/Library/") { score -= 0.15 }
            // Generated and downloaded code is rarely what is wanted.
            for marker in ["/build/", "/vendor/", "/dist/", "/out/", "/cache/", "/tmp/"] where path.contains(marker) { score -= 0.1 }
            hits.append(Hit(path: path, isDirectory: isDirectory, score: score,
                            modified: modifiedMinutes.map { Date(timeIntervalSince1970: $0 * 60) }))
        }

        func rank(_ folded: UnsafeBufferPointer<UInt8>, at start: Int) -> Double {
            let n = folded.count
            if n == query.count { return 1 }
            if start == 0 { return 0.9 }
            let before = folded[start - 1]
            let isBoundary = before == 32 || before == 45 || before == 95 || before == 46 || before == 40
            return isBoundary ? 0.8 : 0.6
        }

        if let data {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                let foldedBase = base.advanced(by: foldedStart).assumingMemoryBound(to: UInt8.self)
                // Every occurrence of the query in the folded names.
                var offset = 0
                var candidates: [(index: Int, start: Int)] = []
                query.withUnsafeBufferPointer { q in
                    while offset < foldedLength, candidates.count < 20000 {
                        guard let found = memmem(foldedBase.advanced(by: offset), foldedLength - offset, q.baseAddress, q.count) else { break }
                        let position = foldedBase.distance(to: found.assumingMemoryBound(to: UInt8.self))
                        candidates.append((Self.entry(containing: position, base: base, count: count), position))
                        offset = position + 1
                    }
                }
                var lastIndex = -1
                for candidate in candidates where candidate.index != lastIndex {
                    if candidates.count > 500, isCancelled() { return }
                    lastIndex = candidate.index
                    let entry = Self.read(candidate.index, base: base)
                    let folded = UnsafeBufferPointer(start: foldedBase.advanced(by: Int(entry.foldedOffset)), count: Int(entry.foldedLength))
                    let start = candidate.start - Int(entry.foldedOffset)
                    let score = rank(folded, at: start)
                    let name = Self.name(entry, base: base, namesStart: namesStart)
                    let path = Self.path(candidate.index, base: base, namesStart: namesStart)
                    consider(path, name: name, isDirectory: entry.flags & 1 != 0, base: score, modifiedMinutes: Double(entry.modified))
                }
            }
        }
        // What changed since the build.
        for (path, isDirectory) in added {
            let name = (path as NSString).lastPathComponent
            let folded = name.folded
            guard let range = folded.range(of: last) else { continue }
            let start = folded.distance(from: folded.startIndex, to: range.lowerBound)
            let base = folded == last ? 1 : start == 0 ? 0.9 : 0.6
            consider(path, name: name, isDirectory: isDirectory, base: base + 0.05, modifiedMinutes: now)
        }
        hits.sort { $0.score > $1.score }
        // Files that have gone without the index hearing are dropped.
        var result: [Hit] = []
        for hit in hits where result.count < limit {
            if FileManager.default.fileExists(atPath: hit.path) { result.append(hit) }
        }
        return result
    }

    private struct Entry {
        let parent: UInt32, nameOffset: UInt32, nameLength: UInt16, flags: UInt16, foldedOffset: UInt32, foldedLength: UInt16
        let modified: UInt32
    }

    private static func read(_ index: Int, base: UnsafeRawPointer) -> Entry {
        let p = base.advanced(by: 32 + index * entrySize)
        return Entry(parent: p.loadUnaligned(as: UInt32.self), nameOffset: p.loadUnaligned(fromByteOffset: 4, as: UInt32.self),
                     nameLength: p.loadUnaligned(fromByteOffset: 8, as: UInt16.self), flags: p.loadUnaligned(fromByteOffset: 10, as: UInt16.self),
                     foldedOffset: p.loadUnaligned(fromByteOffset: 12, as: UInt32.self),
                     foldedLength: p.loadUnaligned(fromByteOffset: 16, as: UInt16.self),
                     modified: p.loadUnaligned(fromByteOffset: 20, as: UInt32.self))
    }

    /// The entry whose folded name holds `position`: entries are in the
    /// order their names were written.
    private static func entry(containing position: Int, base: UnsafeRawPointer, count: Int) -> Int {
        var low = 0, high = count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if Int(read(middle, base: base).foldedOffset) <= position { low = middle } else { high = middle - 1 }
        }
        return low
    }

    private static func name(_ entry: Entry, base: UnsafeRawPointer, namesStart: Int) -> String {
        let pointer = base.advanced(by: namesStart + Int(entry.nameOffset)).assumingMemoryBound(to: UInt8.self)
        return String(decoding: UnsafeBufferPointer(start: pointer, count: Int(entry.nameLength)), as: UTF8.self)
    }

    private static func path(_ index: Int, base: UnsafeRawPointer, namesStart: Int) -> String {
        var parts: [String] = []
        var current = index
        for _ in 0..<64 {
            let entry = read(current, base: base)
            parts.append(name(entry, base: base, namesStart: namesStart))
            if entry.parent == .max { break }
            current = Int(entry.parent)
        }
        return parts.reversed().joined(separator: "/")
    }
}
