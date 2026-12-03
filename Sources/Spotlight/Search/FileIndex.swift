import AppKit
import CoreServices
import Synchronization

/// A private index of your files, for instant search by name, and by the
/// text inside them (`ContentIndex`, built after the names).
///
/// The index is a file Spotlight maps into memory rather than reads: its
/// pages belong to the file cache, which macOS reclaims at will, so even a
/// million files cost the app next to nothing. A search is one pass of
/// `memmem` over the names. Changes since the index was built arrive from
/// FSEvents and are kept beside it until the next rebuild.
@Observable final class FileIndex: Feature {
    static let shared = FileIndex()
    let setting = Pref.files
    let needsAccessibility = false

    nonisolated struct Hit: Sendable {
        let path: String
        let isDirectory: Bool
        let score: Double
        let modified: Date?
        /// For a file found by what it says: the line it says it on.
        var line: String? = nil
    }

    enum State: Equatable {
        case needsAccess
        case building(Int)
        case ready(Int)
        case off

        /// How many files are indexed; nil when there is no index to search.
        var count: Int? {
            switch self {
            case .building(let count), .ready(let count): count
            case .needsAccess, .off: nil
            }
        }
    }

    private(set) var state = State.off

    /// The text in the files: being read, or how many files' text is indexed.
    enum Contents: Equatable {
        case none
        case building(done: Int, of: Int)
        case ready(Int)
    }

    private(set) var contents = Contents.none

    /// The mapped index and what changed since it was built: shared by
    /// searches, the FSEvents queue and the main thread.
    private nonisolated let index = Mutex(Index())

    private nonisolated struct Index: Sendable {
        var map: Mapped?
        var contents: ContentIndex.Mapped?
        var added: [String: Bool] = [:]
        var removed: Set<String> = []
    }

    /// The index file, mapped, with where its parts start.
    private nonisolated struct Mapped: Sendable {
        let data: Data
        let count: Int
        let namesStart: Int
        let foldedStart: Int
        let foldedLength: Int
        let builtAt: Date
    }

    @ObservationIgnored private var stream: FSEventStreamRef?
    /// The scopes watched folder by folder (see `watching`), each with a watch on its own top level and what was
    /// there when last looked.
    @ObservationIgnored private var tops: [(source: DispatchSourceFileSystemObject, scope: String, entries: Set<String>)] = []
    /// Scopes and ignored folders to watch in place of the settings' (the bench's watch check).
    @ObservationIgnored private var watchOverride: (scopes: [String], ignored: [String])?
    /// Paths the stream has delivered, for the bench's watch check.
    nonisolated let heardCount = Mutex(0)
    /// FSEvents delivers on a queue.
    @ObservationIgnored private let events = DispatchQueue(label: "file index", qos: .utility)
    @ObservationIgnored private var building = false
    @ObservationIgnored private var running = false
    @ObservationIgnored private var accessTimer: Timer?
    @ObservationIgnored private var lastSignature: String?

    private nonisolated static let file = Store.url("files.idx")
    private nonisolated static let magic: UInt32 = 0x5350_4649  // SPFI
    private nonisolated static let version: UInt32 = 2
    private nonisolated static let entrySize = 24

    // MARK: Lifecycle

    func start() {
        running = true
        guard Permissions.hasFullDiskAccess else {
            state = .needsAccess
            // Granted in System Settings: noticed within a few seconds.
            accessTimer = .onMain(every: 3) { [weak self] in
                guard let self, Permissions.hasFullDiskAccess else { return }
                self.accessTimer?.invalidate()
                self.accessTimer = nil
                self.start()
            }
            return
        }
        Task {
            let mapped = await Self.open()
            let text = await Self.openContents()
            // Stopped meanwhile: an index that is off holds nothing.
            guard running else { return }
            index.withLock {
                $0.map = mapped
                $0.contents = text
            }
            state = mapped.map { .ready($0.count) } ?? .building(0)
            contents = text.map { .ready($0.docs) } ?? .none
            watch()
            if text == nil || mapped.map({ -$0.builtAt.timeIntervalSinceNow > 12 * 3600 }) ?? true { rebuild() }
        }
    }

    func stop() {
        running = false
        accessTimer?.invalidate()
        accessTimer = nil
        unwatch()
        index.withLock { $0 = Index() }
        state = .off
        contents = .none
    }

    func refresh() {
        // Scopes or ignored folders may have changed.
        let signature = (Pref.filesScopes.value + ["|"] + Pref.filesIgnored.value).joined(separator: "\u{1}")
        if signature != lastSignature, lastSignature != nil, running {
            // Watched where the index now looks, not where it did.
            if stream != nil {
                unwatch()
                watch()
            }
            rebuild()
        }
        lastSignature = signature
    }

    // MARK: Building

    private nonisolated static var scopes: [String] { Pref.filesScopes.value.map(\.expandingTilde) }

    /// Rebuilds the whole index in the background, at the lowest priority:
    /// macOS slows its disk reads so nothing you are doing waits on it. The
    /// names first, searchable as soon as they are done; then the text in
    /// the files they found.
    func rebuild() {
        guard !building, running, Permissions.hasFullDiskAccess else { return }
        building = true
        let (scopes, ignored) = (Self.scopes, Pref.filesIgnored.value)
        Task {
            let (total, candidates) = await Self.build(scopes: scopes, ignored: ignored) { found in
                Task { @MainActor in
                    if case .building = self.state { self.state = .building(found) }
                }
            }
            let mapped = await Self.open()
            // Stopped while building: the build is kept on disk, not mapped.
            guard running else { building = false; return }
            index.withLock { $0 = Index(map: mapped, contents: $0.contents) }
            state = .ready(total >= 0 ? mapped?.count ?? 0 : 0)

            // A walk that could not be written found nothing to read.
            guard total >= 0 else { building = false; return }
            if case .ready = contents {} else { contents = .building(done: 0, of: candidates.count) }
            await ContentIndex.buildApart(candidates) { done in
                if case .building = self.contents { self.contents = .building(done: done, of: candidates.count) }
            }
            let text = await Self.openContents()
            building = false
            guard running else { return }
            index.withLock { $0.contents = text }
            contents = text.map { .ready($0.docs) } ?? .none
        }
    }

    /// Builds on a thread of its own at background priority: a walk of the
    /// disk takes minutes and would hold a thread of the shared pool.
    @concurrent private nonisolated static func build(scopes: [String], ignored: [String], to file: URL = FileIndex.file,
                                                      progress: @escaping @Sendable (Int) -> Void) async -> (Int, [ContentIndex.Candidate]) {
        await onThread("file index build") { walk(scopes: scopes, ignored: ignored, to: file, progress: progress) }
    }

    /// Work that takes minutes, on a thread of its own at background priority.
    @concurrent private nonisolated static func onThread<T: Sendable>(_ name: String, _ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in
            let thread = Thread { done.resume(returning: work()) }
            thread.qualityOfService = .background
            thread.name = name
            thread.start()
        }
    }

    @concurrent private nonisolated static func openContents() async -> ContentIndex.Mapped? { ContentIndex.open() }

    /// The folders not to go into, as names ("node_modules") or full paths
    /// ("~/Library").
    private nonisolated struct Ignore {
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

    private nonisolated static let packageExtensions: Set<String> = [
        "app", "bundle", "framework", "photoslibrary", "xcodeproj", "xcworkspace", "playground", "pkg", "rtfd", "key",
        "pages", "numbers", "logicx", "band", "fcpbundle", "musiclibrary", "tvlibrary", "imovielibrary", "xcarchive",
        "plugin", "kext", "appex", "lproj", "nib", "xcassets", "scriptd", "workflow", "sparsebundle", "photolibrary",
    ]

    /// Walks the scopes and writes the index. Returns the number of entries,
    /// and the files whose text is worth indexing.
    private nonisolated static func walk(scopes: [String], ignored: [String], to file: URL,
                                         progress: (Int) -> Void) -> (Int, [ContentIndex.Candidate]) {
        let ignore = Ignore(ignored)
        var candidates: [ContentIndex.Candidate] = []
        let temp = file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".building")
        FileManager.default.createFile(atPath: temp.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: temp) else { return (-1, []) }
        // Plain byte arrays: they grow far faster than Data, byte by byte.
        // Entries go to the file as they come. The names and their folded
        // forms come after all the entries, so they go to files of their own
        // as they come and are appended at the end: a million names never
        // sit in memory at once.
        var entries: [UInt8] = []
        entries.reserveCapacity(1 << 20)
        guard let names = Spill(temp.appendingPathExtension("names")), let folded = Spill(temp.appendingPathExtension("folded"))
        else { return (-1, []) }
        var count: UInt32 = 0
        out.write(Data(count: 32))

        /// One entry as it is laid out in the file: 24 bytes.
        struct Record {
            var parent: UInt32, nameOffset: UInt32, nameLength: UInt16, flags: UInt16, foldedOffset: UInt32
            var foldedLength: UInt16, unused: UInt16 = 0, modified: UInt32
        }

        /// Writes bytes as they are, without a copy: the names run to tens of
        /// megabytes.
        func write(_ bytes: [UInt8]) {
            bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                out.write(Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none))
            }
        }

        precondition(MemoryLayout<Record>.size == entrySize && MemoryLayout<Record>.offset(of: \Record.modified) == 20)

        func add(parent: UInt32, name: UnsafePointer<CChar>, length: Int, isDirectory: Bool, isPackage: Bool, modified: Int) {
            let nameOffset = UInt32(names.count)
            let bytes = UnsafeBufferPointer(start: UnsafeRawPointer(name).assumingMemoryBound(to: UInt8.self), count: length)
            names.buffer.append(contentsOf: bytes)
            names.buffer.append(0)
            let foldedOffset = UInt32(folded.count)
            if bytes.allSatisfy({ $0 < 128 }) {
                for byte in bytes { folded.buffer.append(byte >= 65 && byte <= 90 ? byte + 32 : byte) }
            } else {
                folded.buffer.append(contentsOf: String(decoding: bytes, as: UTF8.self).folded.utf8)
            }
            let foldedCount = folded.count - Int(foldedOffset)
            folded.buffer.append(0)
            names.flushIfFull()
            folded.flushIfFull()
            let record = Record(
                parent: parent, nameOffset: nameOffset, nameLength: UInt16(min(length, 65535)),
                flags: UInt16((isDirectory ? 1 : 0) | (isPackage ? 2 : 0)), foldedOffset: foldedOffset,
                foldedLength: UInt16(min(foldedCount, 65535)), modified: UInt32(max(0, modified / 60)))
            withUnsafeBytes(of: record) { entries.append(contentsOf: $0) }
            count += 1
            if entries.count >= 1 << 20 {
                write(entries)
                entries.removeAll(keepingCapacity: true)
            }
            if count % 20000 == 0 { progress(Int(count)) }
        }

        for scope in scopes {
            guard FileManager.default.fileExists(atPath: scope) else { continue }
            let root = count
            scope.withCString { add(parent: .max, name: $0, length: strlen($0), isDirectory: true, isPackage: false, modified: 0) }
            var parents: [UInt32] = [root]
            // Inside a folder of generated files from this level down: their
            // text is not indexed.
            var generatedLevel: Int?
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
                    if let generated = generatedLevel, level <= generated { generatedLevel = nil }
                    if isDirectory, generatedLevel == nil, ContentIndex.generatedFolders.contains(nameString) { generatedLevel = level }
                    if isDirectory {
                        let path = String(cString: node.pointee.fts_path)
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
                    if !isDirectory, info == FTS_F, generatedLevel == nil, candidates.count < 1_000_000,
                       let size = node.pointee.fts_statp.map({ Int($0.pointee.st_size) }),
                       let isDocument = ContentIndex.kind(name: String(cString: name), size: size) {
                        candidates.append(ContentIndex.Candidate(path: String(cString: node.pointee.fts_path), size: size,
                                                                 modified: modified, isDocument: isDocument))
                    }
                    while parents.count > level { parents.removeLast() }
                    let parent = parents[level - 1]
                    let index = count
                    add(parent: parent, name: name, length: length, isDirectory: isDirectory && !isPackage, isPackage: isPackage,
                        modified: modified)
                    if isDirectory, !isPackage { parents.append(index) }
                }
            }
        }
        write(entries)
        let namesLength = names.count, foldedLength = folded.count
        names.append(to: out)
        folded.append(to: out)
        var header = Data()
        func put<T>(_ value: T) { withUnsafeBytes(of: value) { header.append(contentsOf: $0) } }
        put(magic)
        put(version)
        put(count)
        put(UInt32(namesLength))
        put(UInt32(foldedLength))
        put(UInt32(0))
        put(Date().timeIntervalSinceReferenceDate)
        try? out.seek(toOffset: 0)
        out.write(header)
        try? out.close()
        _ = try? FileManager.default.replaceItemAt(file, withItemAt: temp)
        if !FileManager.default.fileExists(atPath: file.path) { try? FileManager.default.moveItem(at: temp, to: file) }
        return (Int(count), candidates)
    }

    /// Bytes on their way to a file of their own, a megabyte at a time, to be
    /// appended to another file at the end.
    nonisolated final class Spill {
        private let url: URL
        private let handle: FileHandle
        private var written = 0
        var buffer: [UInt8] = []

        init?(_ url: URL) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil),
                  let handle = try? FileHandle(forUpdating: url) else { return nil }
            self.url = url
            self.handle = handle
            buffer.reserveCapacity(1 << 20)
        }

        deinit {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
        }

        var count: Int { written + buffer.count }

        func flushIfFull() {
            guard buffer.count >= 1 << 20 else { return }
            flush()
        }

        private func flush() {
            buffer.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                handle.write(Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: raw.count, deallocator: .none))
            }
            written += buffer.count
            buffer.removeAll(keepingCapacity: true)
        }

        /// Everything so far, mapped.
        func mapped() -> Data? {
            flush()
            return try? Data(contentsOf: url, options: .alwaysMapped)
        }

        /// Everything, onto the end of `out`.
        func append(to out: FileHandle) {
            flush()
            try? handle.seek(toOffset: 0)
            while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty { out.write(chunk) }
        }
    }

    /// Maps the index file, if there is a good one.
    @concurrent private nonisolated static func open(_ file: URL = FileIndex.file) async -> Mapped? {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped), data.count >= 32 else { return nil }
        let header = data.withUnsafeBytes { raw -> (UInt32, UInt32, UInt32, UInt32, UInt32, Double) in
            (raw.load(fromByteOffset: 0, as: UInt32.self), raw.load(fromByteOffset: 4, as: UInt32.self),
             raw.load(fromByteOffset: 8, as: UInt32.self), raw.load(fromByteOffset: 12, as: UInt32.self),
             raw.load(fromByteOffset: 16, as: UInt32.self), raw.load(fromByteOffset: 24, as: Double.self))
        }
        guard header.0 == magic, header.1 == version else { return nil }
        let count = Int(header.2)
        let namesStart = 32 + count * entrySize
        guard data.count >= namesStart + Int(header.3) + Int(header.4) else { return nil }
        return Mapped(data: data, count: count, namesStart: namesStart, foldedStart: namesStart + Int(header.3),
                      foldedLength: Int(header.4), builtAt: Date(timeIntervalSinceReferenceDate: header.5))
    }

    /// For `--bench`: builds an index of `scopes` into `file`, and of their
    /// text into `text`, if given. Returns the number of entries, and of
    /// files whose text was indexed.
    nonisolated static func buildForBench(scopes: [String], to file: URL, text: URL? = nil) -> (Int, Int) {
        let (count, candidates) = walk(scopes: scopes, ignored: Pref.filesIgnored.value, to: file) { _ in }
        guard let text else { return (count, 0) }
        return (count, ContentIndex.build(candidates, to: text) { _ in })
    }

    /// For `--bench`: the index as it is on disk, without watching or
    /// rebuilding it.
    func openForBench(_ file: URL = FileIndex.file, text: URL = ContentIndex.file) async {
        let mapped = await Self.open(file)
        let contents = ContentIndex.open(text)
        index.withLock {
            $0.map = mapped
            $0.contents = contents
        }
        if let mapped { state = .ready(mapped.count) }
        if let contents { self.contents = .ready(contents.docs) }
    }

    // MARK: Watching

    /// Watches a folder's changes as it watches the scopes, for the bench's watch check.
    func watchForBench(scopes: [String], ignored: [String]) {
        watchOverride = (scopes, ignored)
        unwatch()
        watch()
    }

    private func watch() {
        guard stream == nil else { return }
        let (scopes, ignoredList) = watchOverride ?? (Self.scopes, Pref.filesIgnored.value)
        let (paths, split) = Self.watching(scopes: scopes, ignored: ignoredList)
        guard !paths.isEmpty else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            let index = Unmanaged<FileIndex>.fromOpaque(info!).takeUnretainedValue()
            guard let list = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] else { return }
            index.heard(list, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                                             | kFSEventStreamCreateFlagIgnoreSelf)
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                               1.5, flags) else { return }
        // Ignored folders deeper down (given as paths) aren't sent either: fseventsd drops them before this app wakes.
        let ignored = Ignore(ignoredList).paths.filter { path in paths.contains { path.hasPrefix($0 + "/") } }
        if !ignored.isEmpty { FSEventStreamSetExclusionPaths(stream, Array(ignored.sorted().prefix(8)) as CFArray) }
        FSEventStreamSetDispatchQueue(stream, events)
        FSEventStreamStart(stream)
        self.stream = stream
        for scope in split { watchTop(of: scope) }
    }

    private func unwatch() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        for top in tops { top.source.cancel() }
        tops = []
    }

    /// What the stream watches. A scope holding folders the index never does (a home folder: ~/Library and its
    /// dot folders, which never stop changing) is watched folder by folder, only the folders the index holds, so
    /// what goes on in the rest never wakes this app; the scope's own top level is watched apart, which costs
    /// nothing until something there is added, removed or renamed. Any other scope is watched whole.
    nonisolated static func watching(scopes: [String], ignored: [String]) -> (paths: [String], split: [String]) {
        let ignore = Ignore(ignored)
        var paths: [String] = [], split: [String] = []
        for scope in scopes {
            let children = (try? FileManager.default.contentsOfDirectory(atPath: scope)) ?? []
            let left = children.filter { name in
                name.hasPrefix(".") || ignore.names.contains(name) || ignore.paths.contains(scope + "/" + name)
            }
            guard left.contains(where: { name in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: scope + "/" + name, isDirectory: &isDirectory) && isDirectory.boolValue
            }) else {
                paths.append(scope)
                continue
            }
            split.append(scope)
            paths += folders(in: scope, ignore: ignore)
        }
        return (paths, split)
    }

    /// The folders at the top of a scope the index looks inside: not hidden, not ignored, not packages.
    private nonisolated static func folders(in scope: String, ignore: Ignore) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: scope)) ?? []).sorted().compactMap { name in
            guard !name.hasPrefix("."), !ignore.skips(name: name, path: scope + "/" + name),
                  !packageExtensions.contains((name as NSString).pathExtension.lowercased()) else { return nil }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: scope + "/" + name, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return scope + "/" + name
        }
    }

    /// Hears a scope's own top level: a file put there or taken away goes into the index as the stream's would,
    /// and a folder added, removed or renamed there starts the stream again on the new list.
    private func watchTop(of scope: String) {
        let fd = Darwin.open(scope, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: events)
        let entries = Set((try? FileManager.default.contentsOfDirectory(atPath: scope)) ?? [])
        source.setEventHandler { @Sendable [weak self] in
            Task { @MainActor in self?.topChanged(scope) }
        }
        source.setCancelHandler { @Sendable in Darwin.close(fd) }
        source.resume()
        tops.append((source, scope, entries))
    }

    private func topChanged(_ scope: String) {
        guard let i = tops.firstIndex(where: { $0.scope == scope }) else { return }
        let now = Set((try? FileManager.default.contentsOfDirectory(atPath: scope)) ?? [])
        let changed = now.symmetricDifference(tops[i].entries)
        tops[i].entries = now
        guard !changed.isEmpty else { return }
        let paths = changed.filter { !$0.hasPrefix(".") }.map { scope + "/" + $0 }
        events.async { @Sendable [self] in heard(paths, flags: paths.map { _ in 0 }) }
        // A folder came, or something went (it may have been a folder): watch the new list.
        let restart = changed.contains { name in
            guard !name.hasPrefix(".") else { return false }
            var isDirectory: ObjCBool = false
            return !now.contains(name) || (FileManager.default.fileExists(atPath: scope + "/" + name, isDirectory: &isDirectory) && isDirectory.boolValue)
        }
        if restart {
            unwatch()
            watch()
        }
    }

    /// On the FSEvents queue.
    private nonisolated func heard(_ paths: [String], flags: [FSEventStreamEventFlags]) {
        heardCount.withLock { $0 += paths.count }
        let ignore = Ignore(Pref.filesIgnored.value)
        var rescan = false
        let overflow = index.withLock { index in
        for (path, flag) in zip(paths, flags) {
            let components = path.split(separator: "/")
            // Inside something not indexed: hidden folders, ignored ones, packages.
            if components.dropLast().contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".noindex") || ignore.names.contains(String($0))
                || Self.packageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) { continue }
            if ignore.paths.contains(where: { path.hasPrefix($0 + "/") || path == $0 }) { continue }
            // Events came too fast to be told one by one: the folder is walked again, but only a folder the index
            // holds. (A build writing thousands of files into its own ignored folder rebuilt the whole index.)
            if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0 {
                let name = String(components.last ?? "")
                if name.hasPrefix(".") || name.hasSuffix(".noindex") || ignore.names.contains(name) { continue }
                rescan = true
                continue
            }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
                index.removed.remove(path)
                index.added[path] = isDirectory.boolValue
            } else {
                index.added[path] = nil
                index.removed.insert(path)
            }
        }
        return index.added.count + index.removed.count > 20000
        }
        if rescan || overflow { Task { @MainActor in self.rebuild() } }
    }

    // MARK: Searching

    /// The best matches by name. Several words narrow it down: the last is
    /// matched against the name, the others against the folders above it
    /// ("spotlight readme").
    /// - Parameter strong: only names that start with the text, or have a
    ///   word that does: for the launcher, where a loose match is noise.
    ///
    /// Every name holding the text is found in one fast pass, and given a
    /// score from what is cheap to know (how it matches, how long the name
    /// is, how deep and how recent it is). Only the best of those have their
    /// paths put together, in order, until no other can do better.
    /// Stops early, with nothing, when the task searching is cancelled.
    nonisolated func search(_ text: String, limit: Int = 50, strong: Bool = false) -> [Hit] {
        let words = text.trimmed.folded.split(separator: " ").map(String.init)
        guard let last = words.last, !last.isEmpty else { return [] }
        let context = words.dropLast()
        let (map, added, removed) = index.withLock { ($0.map, $0.added, $0.removed) }
        let data = map?.data
        let (count, namesStart, foldedStart, foldedLength) = (map?.count ?? 0, map?.namesStart ?? 0, map?.foldedStart ?? 0, map?.foldedLength ?? 0)
        let query = Array(last.utf8)
        // The index keeps times as minutes since 1970.
        let now = Date().timeIntervalSince1970 / 60
        // A few more than asked for, in case some have gone from the disk.
        let wanted = limit + 8

        /// What the path adds: folders a person keeps things in rank higher
        /// than libraries and generated code. Only ever takes away.
        func pathPenalty(_ path: String) -> Double {
            var penalty = 0.0
            if path.contains("/Library/") { penalty += 0.15 }
            for marker in ["/build/", "/vendor/", "/dist/", "/out/", "/cache/", "/tmp/"] where path.contains(marker) { penalty += 0.1 }
            return penalty
        }

        /// Kept: in the folders typed, and not gone since the index was built.
        func keeps(_ path: String) -> Bool {
            if !context.isEmpty {
                let folders = path.folded
                guard context.allSatisfy({ folders.contains($0) }) else { return false }
            }
            if !removed.isEmpty {
                var current = path
                while current.count > 1 {
                    if removed.contains(current) { return false }
                    current = (current as NSString).deletingLastPathComponent
                }
            }
            return true
        }

        func recency(_ minutes: Double) -> Double {
            guard minutes > 0 else { return 0 }
            return max(0, 0.12 * (1 - (now - minutes) / 1440 / 60))
        }

        var hits: [Hit] = []
        var seen: Set<String> = []

        if let data {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                let foldedBase = base.advanced(by: foldedStart).assumingMemoryBound(to: UInt8.self)

                // Every name holding the text, with a score from what is cheap.
                struct Candidate { let index: Int; let bound: Double }
                var candidates: [Candidate] = []
                var lastIndex = -1
                var rootParts: [Int: Int] = [:]
                var cancelled = false
                query.withUnsafeBufferPointer { q in
                    Self.occurrences(of: q, in: foldedBase, count: foldedLength) { position in
                        let index = Self.entry(containing: position, base: base, count: count)
                        guard index != lastIndex else { return true }
                        lastIndex = index
                        let entry = Self.read(index, base: base)
                        let start = position - Int(entry.foldedOffset)
                        let folded = UnsafeBufferPointer(start: foldedBase.advanced(by: Int(entry.foldedOffset)), count: Int(entry.foldedLength))
                        let match = Self.rank(folded, at: start, length: q.count)
                        if strong, match < 0.8 { return true }
                        // How deep it is: its folders, and those in its scope's own path.
                        var depth = 0
                        var current = index
                        while depth < 64 {
                            let parent = Self.read(current, base: base).parent
                            if parent == .max { break }
                            current = Int(parent)
                            depth += 1
                        }
                        if rootParts[current] == nil {
                            let root = Self.name(Self.read(current, base: base), base: base, namesStart: namesStart)
                            rootParts[current] = root.split(separator: "/").count
                        }
                        depth += rootParts[current] ?? 0
                        let bound = match - Double(Int(entry.nameLength) - q.count) * 0.004 - Double(depth) * 0.006
                            + recency(Double(entry.modified))
                        candidates.append(Candidate(index: index, bound: bound))
                        if candidates.count % 4096 == 0, Task.isCancelled { cancelled = true; return false }
                        return candidates.count < 200_000
                    }
                }
                guard !cancelled else { return }

                // Best first; a path is put together only while it could
                // still make the list.
                candidates.sort { $0.bound > $1.bound }
                var floor = -Double.infinity
                for candidate in candidates {
                    if hits.count >= wanted, candidate.bound <= floor { break }
                    let path = Self.path(candidate.index, base: base, namesStart: namesStart)
                    guard keeps(path) else { continue }
                    let entry = Self.read(candidate.index, base: base)
                    let score = candidate.bound - pathPenalty(path)
                    seen.insert(path)
                    hits.append(Hit(path: path, isDirectory: entry.flags & 1 != 0, score: score,
                                    modified: Date(timeIntervalSince1970: Double(entry.modified) * 60)))
                    if hits.count >= wanted {
                        hits.sort { $0.score > $1.score }
                        hits.removeLast(hits.count - wanted)
                        floor = hits[hits.count - 1].score
                    }
                }
            }
        }
        // What changed since the build.
        for (path, isDirectory) in added where !seen.contains(path) {
            let name = (path as NSString).lastPathComponent
            let folded = name.folded
            guard let range = folded.range(of: last) else { continue }
            let start = folded.distance(from: folded.startIndex, to: range.lowerBound)
            let match: Double = folded == last ? 1 : start == 0 ? 0.9 : 0.6
            guard !strong || match >= 0.8, keeps(path) else { continue }
            let score = match + 0.05 - Double(name.count - last.count) * 0.004 - Double(path.split(separator: "/").count) * 0.006
                + recency(now) - pathPenalty(path)
            hits.append(Hit(path: path, isDirectory: isDirectory, score: score, modified: Date()))
        }
        hits.sort { $0.score > $1.score }
        // Files that have gone without the index hearing are dropped.
        var result: [Hit] = []
        for hit in hits where result.count < limit {
            if FileManager.default.fileExists(atPath: hit.path) { result.append(hit) }
        }
        return result
    }

    /// The search, off the main thread.
    @concurrent nonisolated func find(_ text: String, limit: Int, strong: Bool = false) async -> [Hit] {
        search(text, limit: limit, strong: strong)
    }

    /// The files holding `text`, off the main thread: see `ContentIndex`.
    @concurrent nonisolated func findText(_ text: String, limit: Int) async -> [ContentIndex.Hit] {
        let (contents, added) = index.withLock { ($0.contents, $0.added) }
        // Changed since the text was indexed.
        let fresh = added.filter { !$0.value }.map(\.key).filter(ContentIndex.isPlainText(path:))
        return ContentIndex.search(text, in: contents, fresh: fresh, limit: limit) { Task.isCancelled }
    }

    /// How a name matches: all of it, its start, a word in it, or anywhere.
    private nonisolated static func rank(_ folded: UnsafeBufferPointer<UInt8>, at start: Int, length: Int) -> Double {
        if folded.count == length { return 1 }
        if start == 0 { return 0.9 }
        let before = folded[start - 1]
        let isBoundary = before == 32 || before == 45 || before == 95 || before == 46 || before == 40
        return isBoundary ? 0.8 : 0.6
    }

    /// Calls `found` with every place `needle` is in `haystack`, until it
    /// returns false. Sixteen bytes at a time: a byte that starts the text
    /// and the byte that would end it must both agree before anything is
    /// compared, which rules out nearly every place at once.
    nonisolated static func occurrences(of needle: UnsafeBufferPointer<UInt8>, in haystack: UnsafePointer<UInt8>, count: Int,
                            _ found: (Int) -> Bool) {
        let k = needle.count
        guard k > 0, count >= k, let q = needle.baseAddress else { return }
        let raw = UnsafeRawPointer(haystack)
        let first = SIMD16<UInt8>(repeating: q[0]), lastByte = SIMD16<UInt8>(repeating: q[k - 1])
        var i = 0
        while i + k - 1 + 16 <= count {
            let a = raw.loadUnaligned(fromByteOffset: i, as: SIMD16<UInt8>.self)
            let b = raw.loadUnaligned(fromByteOffset: i + k - 1, as: SIMD16<UInt8>.self)
            let both = (a .== first) .& (b .== lastByte)
            if any(both) {
                for lane in 0..<16 where both[lane] {
                    let at = i + lane
                    if k <= 2 || memcmp(haystack + at + 1, q + 1, k - 2) == 0 {
                        if !found(at) { return }
                    }
                }
            }
            i += 16
        }
        while i + k <= count {
            if haystack[i] == q[0], memcmp(haystack + i, q, k) == 0, !found(i) { return }
            i += 1
        }
    }

    private nonisolated struct Entry {
        let parent: UInt32, nameOffset: UInt32, nameLength: UInt16, flags: UInt16, foldedOffset: UInt32, foldedLength: UInt16
        let modified: UInt32
    }

    private nonisolated static func read(_ index: Int, base: UnsafeRawPointer) -> Entry {
        let p = base.advanced(by: 32 + index * entrySize)
        return Entry(parent: p.loadUnaligned(as: UInt32.self), nameOffset: p.loadUnaligned(fromByteOffset: 4, as: UInt32.self),
                     nameLength: p.loadUnaligned(fromByteOffset: 8, as: UInt16.self), flags: p.loadUnaligned(fromByteOffset: 10, as: UInt16.self),
                     foldedOffset: p.loadUnaligned(fromByteOffset: 12, as: UInt32.self),
                     foldedLength: p.loadUnaligned(fromByteOffset: 16, as: UInt16.self),
                     modified: p.loadUnaligned(fromByteOffset: 20, as: UInt32.self))
    }

    /// The entry whose folded name holds `position`: entries are in the
    /// order their names were written.
    private nonisolated static func entry(containing position: Int, base: UnsafeRawPointer, count: Int) -> Int {
        var low = 0, high = count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if Int(read(middle, base: base).foldedOffset) <= position { low = middle } else { high = middle - 1 }
        }
        return low
    }

    private nonisolated static func name(_ entry: Entry, base: UnsafeRawPointer, namesStart: Int) -> String {
        let pointer = base.advanced(by: namesStart + Int(entry.nameOffset)).assumingMemoryBound(to: UInt8.self)
        return String(decoding: UnsafeBufferPointer(start: pointer, count: Int(entry.nameLength)), as: UTF8.self)
    }

    private nonisolated static func path(_ index: Int, base: UnsafeRawPointer, namesStart: Int) -> String {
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
