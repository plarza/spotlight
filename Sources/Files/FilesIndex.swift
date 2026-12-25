import CFiles
import CoreServices
import DiskArbitration
import Foundation
import Synchronization

/// A private index of files, by name and by the text in them.
///
/// The disk is walked once. From then on the system tells what changed (FSEvents), also what changed while this
/// wasn't running: the index remembers up to which event it is right, so after a crash or a restart it is told the
/// rest. Whenever the system can't tell (its history was cut, events were dropped, a disk came back) the folders
/// concerned are read again. Nothing runs while no file changes: there are no timers.
public final class FilesIndex: Sendable {
    public struct Hit: Sendable {
        public let path: String
        public let isDirectory: Bool
        public let score: Double
        public let modified: Date
    }

    /// A file found by what it says, with the line it says it on.
    public struct Line: Sendable {
        public let path: String, line: String
        public let modified: Date
    }

    public enum Names: Sendable, Equatable { case off, building(Int), ready(Int) }
    public enum Text: Sendable, Equatable { case none, reading(done: Int, of: Int), ready(Int) }
    /// How far it has got: the names, and the text in the files.
    public struct State: Sendable, Equatable { public var names = Names.off, text = Text.none }

    /// Changed on `work` alone, and there under the lock. So `work` may read without it, and all else reads with it.
    private final class Shared: @unchecked Sendable {
        let lock = Mutex(())
        var names = Files.Names()
        var text = Files.Text()
        var offline: Set<UInt32> = []

        func change<T>(_ body: (inout Files.Names) -> T) -> T { lock.withLock { _ in body(&names) } }
        func read<T>(_ body: (Files.Names, Set<UInt32>) -> T) -> T { lock.withLock { _ in body(names, offline) } }
    }

    /// Only touched on `work`.
    private final class Watch: @unchecked Sendable {
        var stream: FSEventStreamRef?
        var tops: [DispatchSourceFileSystemObject] = []
        var paths: [String] = []
        var disks: DASession?
        var event: UInt64 = 0
        var running = false
        /// A save failed (the disk is full): tried again with the next changes.
        var unsaved = false
        var state = State()
        /// How many files' text is still to be read, and whether that goes on.
        var reading = 0, total = 0
        var segments = 0
        /// The last event all of whose files are in a segment.
        var settled: UInt64 = 0
    }

    private let shared = Shared(), watch = Watch()
    private let work: DispatchQueue
    private let file: URL
    public let scope: Scope
    private let quality: QualityOfService
    private let latency: Double
    private let told: @Sendable (State) -> Void
    private let reader: Files.Text.Reader
    private let folder: URL
    /// Events told of, and folders read, since the start: for tests.
    public let heard = Atomic(0), read = Atomic(0)

    /// - Parameters:
    ///   - latency: how long changes are gathered before this wakes. `refresh` asks for them at once.
    ///   - reader: the text of PDFs and documents, one for each path.
    public init(folder: URL, scope: Scope, quality: QualityOfService = .background, latency: Double = 8,
                reader: @escaping @Sendable ([String]) -> [String] = { $0.map { _ in "" } }, tell: @escaping @Sendable (State) -> Void = { _ in }) {
        file = folder.appendingPathComponent("names.idx")
        (self.scope, self.quality, self.latency, self.reader, told, self.folder) = (scope, quality, latency, reader, tell, folder)
        work = DispatchQueue(label: "files", qos: quality == .background ? .utility : .userInitiated)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func tell(_ names: Names) {
        guard watch.state.names != names else { return }
        watch.state.names = names
        told(watch.state)
    }

    private func tell(_ text: Text) {
        guard watch.state.text != text else { return }
        watch.state.text = text
        told(watch.state)
    }

    // MARK: Life

    public func start() {
        work.async { [self] in
            guard !watch.running else { return }
            watch.running = true
            unlink(file.path + ".part")
            if let names = Files.Names(file), names.signature == signature {
                watch.event = names.event
                let count = names.count
                shared.change { $0 = names }
                tell(Names.ready(count))
                if let (text, event) = Files.Text.open(folder, signature: signature) {
                    shared.lock.withLock { _ in shared.text = text }
                    // Right up to an older event: what came between is told of again.
                    watch.event = min(watch.event, event)
                    tell(Text.ready(text.count))
                } else {
                    // The names are right; the text is read anew.
                    for root in shared.names.roots() { reread(root.folder, root.path, deep: true) }
                }
                // Disks that may have been elsewhere, or aren't here.
                for root in shared.names.roots() { visit(root.entry, root.folder, root.path, new: false) }
            } else {
                walk()
            }
            listen()
            settled()
        }
    }

    /// Stops, with everything known on the disk.
    public func stop() {
        settle()
        work.sync { [self] in
            guard watch.running else { return }
            watch.running = false
            deafen()
            if shared.names.changes > 0 { save() } else { mark() }
            saveText()
            shared.change { $0 = Files.Names() }
            shared.lock.withLock { _ in shared.text = Files.Text() }
            tell(Names.off)
            tell(Text.none)
        }
    }

    /// Reads the whole disk again.
    public func rebuild() { work.async { [self] in if watch.running { walk() } } }

    /// Asks for changes still being gathered: when a search is about to be typed.
    public func refresh() {
        work.async { [self] in if let stream = watch.stream { FSEventStreamFlushAsync(stream) } }
    }

    /// Waits for all that was asked for so far: for tests.
    public func settle() {
        let stream = work.sync { watch.stream }
        if let stream { FSEventStreamFlushSync(stream) }
        work.sync {}
    }

    /// Whether text is still being read, and how many files' text is known: for tests.
    public var isReading: Bool { work.sync { watch.reading > 0 || shared.text.isDue } }
    public var texts: Int { shared.lock.withLock { _ in shared.text.count } }

    public var count: Int { shared.read { names, _ in names.count } }

    /// The scope, and the history of events of the disk the index is on: another history can't be gone on from.
    private var signature: UInt64 {
        var info = stat()
        guard stat(file.deletingLastPathComponent().path, &info) == 0, let id = FSEventsCopyUUIDForDevice(info.st_dev) else { return scope.signature }
        let bytes = CFUUIDGetUUIDBytes(id)
        return scope.signature ^ withUnsafeBytes(of: bytes) { $0.loadUnaligned(as: UInt64.self) ^ $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self) }
    }

    // MARK: Searching

    public func search(_ typed: String, limit: Int = 50, strong: Bool = false, cancelled: @Sendable () -> Bool = { false }) -> [Hit] {
        // A few more, in case some have gone since the system last told.
        let found = shared.read { names, offline in
            names.search(typed, limit: limit + 8, strong: strong, offline: offline, cancelled: cancelled).map { hit in
                Hit(path: names.path(hit.entry), isDirectory: names.flag(hit.entry) & Files.Names.folder != 0, score: hit.score,
                    modified: Date(timeIntervalSince1970: Double(names.time(hit.entry)) * 60))
            }
        }
        var hits: [Hit] = []
        for hit in found where hits.count < limit && !cancelled() {
            var info = stat()
            if lstat(hit.path, &info) == 0 { hits.append(hit) }
        }
        return hits
    }

    /// The files that say this, newest first.
    public func lines(_ typed: String, limit: Int = 40, cancelled: @Sendable () -> Bool = { false }) -> [Line] {
        let query = Files.Text.folded(typed)
        guard query.count >= 3 else { return [] }
        let (candidates, offline) = shared.lock.withLock { _ in
            (shared.text.candidates(query), shared.names.roots().filter { shared.offline.contains($0.entry) }.map(\.path))
        }
        return Files.Text.read(candidates, for: query, limit: limit, offline: offline, cancelled: cancelled)
            .map { Line(path: $0.path, line: $0.line, modified: Date(timeIntervalSince1970: Double($0.modified))) }
    }

    /// Every path in it: for tests, which compare it with the disk.
    public func paths() -> [String] {
        shared.read { names, _ in (0..<UInt32(names.total)).filter { names.flag($0) & Files.Names.gone == 0 }.map { names.path($0) } }
    }

    // MARK: Reading the disk (on `work`)

    private func walk() {
        tell(Names.building(0))
        // What changes while it is read is told of after this event.
        let event = FSEventsGetCurrentEventId()
        let seen = Mutex<[Walk.File]>([]), roots = scope.folders
        let columns = onThread { [self] in
            Walk.all(scope, threads: 4, progress: { count in self.work.async { if case .building = self.watch.state.names { self.tell(Names.building(count)) } } },
                     see: { file in if Files.Text.wants(file, below: roots) { seen.withLock { $0.append(file) } } })
        }
        watch.event = event
        do {
            try columns.write(to: file, event: event, signature: signature, walked: Date())
            guard let names = Files.Names(file) else { throw CocoaError(.fileReadCorruptFile) }
            shared.change { $0 = names }
            watch.unsaved = false
        } catch {
            // No room to write it: kept in memory, and written when there is.
            var names = Files.Names()
            names.take(columns)
            shared.change { $0 = names }
            watch.unsaved = true
        }
        let files = seen.withLock { $0 }
        shared.lock.withLock { _ in shared.offline = []; shared.text.reconcile(files) }
        tell(Names.ready(shared.names.count))
    }

    /// Reading the whole disk takes a thread of its own, at a quality of its own.
    private func onThread<T>(_ body: @escaping () -> T) -> T {
        nonisolated(unsafe) var result: T?
        nonisolated(unsafe) let body = body
        let done = DispatchSemaphore(value: 0)
        let thread = Thread { result = body(); done.signal() }
        thread.qualityOfService = quality
        thread.start()
        done.wait()
        return result!
    }

    private let buffer = Buffer()
    private final class Buffer: @unchecked Sendable {
        let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 17, alignment: 8)
        deinit { bytes.deallocate() }
    }

    /// Makes a folder's entries what the disk has now; `deep`: and all below it. A folder that is new is always read
    /// whole.
    private func reread(_ folder: UInt32, _ path: String, deep: Bool) {
        var stack = [(folder, path, deep)]
        while let (folder, path, deep) = stack.popLast() {
            read.add(1, ordering: .relaxed)
            // Can't be read (no permission, or gone meanwhile, which is told of): as if empty only if it isn't there.
            guard let listing = Listing(path, scope, buffer.bytes) ?? (access(path, F_OK) == 0 ? nil : Listing()) else { continue }
            let (under, gone) = shared.change { names -> ([(UInt32, String, Bool)], [UInt32]) in
                var under: [(UInt32, String, Bool)] = [], had = Set(names.children(of: folder))
                for entry in listing.entries {
                    if let known = names.find(entry.name, in: folder) {
                        let kind = Files.Names.folder | Files.Names.package
                        if names.flag(known) & kind == entry.flags & kind {
                            had.remove(known)
                            names.set(known, time: entry.time)
                            if deep, let number = names.number(of: known) { under.append((number, path + "/" + String(decoding: entry.name, as: UTF8.self), true)) }
                            continue
                        }
                    }
                    let made = names.add(entry.name, to: folder, flags: entry.flags, time: entry.time)
                    if let number = names.number(of: made) { under.append((number, path + "/" + String(decoding: entry.name, as: UTF8.self), true)) }
                }
                var gone: [UInt32] = []
                for entry in had { names.remove(entry) { gone.append($0) } }
                return (under, gone)
            }
            forget(gone)
            for entry in listing.entries where entry.flags == 0 && entry.size > 0 {
                touch(Walk.File(path: path + "/" + String(decoding: entry.name, as: UTF8.self), size: Int(entry.size), modified: Int(entry.seconds)))
            }
            stack += under
        }
    }

    private func touch(_ file: Walk.File) {
        guard TextKinds.kind(name: (file.path as NSString).lastPathComponent, size: max(1, file.size)) != nil else { return }
        let root = scope.folders.first { file.path.hasPrefix($0 + "/") }?.utf8.count ?? 0
        shared.lock.withLock { _ in shared.text.touch(file, below: root) }
    }

    private func forget(_ entries: [UInt32]) {
        for entry in entries { let path = shared.names.path(entry); shared.lock.withLock { _ in shared.text.remove(path) } }
    }

    private func drop(_ entry: UInt32) {
        var gone: [UInt32] = []
        shared.change { $0.remove(entry) { gone.append($0) } }
        forget(gone)
    }

    // MARK: Changes

    private func apply(_ path: String, _ flags: FSEventStreamEventFlags) {
        let has = { (flag: Int) in flags & FSEventStreamEventFlags(flag) != 0 }
        if has(kFSEventStreamEventFlagHistoryDone) { return }
        if has(kFSEventStreamEventFlagEventIdsWrapped) { return walk() }
        if has(kFSEventStreamEventFlagRootChanged) { return visitRoots() }
        guard let root = shared.names.roots().filter({ path == $0.path || path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) else {
            // Something above all of it.
            if has(kFSEventStreamEventFlagMustScanSubDirs) { for root in shared.names.roots() { reread(root.folder, root.path, deep: true) } }
            return
        }
        let whole = has(kFSEventStreamEventFlagMustScanSubDirs) || has(kFSEventStreamEventFlagItemRenamed) || has(kFSEventStreamEventFlagItemCloned)
            || has(kFSEventStreamEventFlagMount) || has(kFSEventStreamEventFlagUnmount)
        let parts = path.dropFirst(root.path.count).utf8.split(separator: 47).map(Array.init)
        guard let last = parts.last else { return reread(root.folder, root.path, deep: whole) }
        var folder = root.folder, above = root.path
        for part in parts.dropLast() {
            guard let entry = shared.names.find(part, in: folder) else {
                // A folder not heard of yet: all of it comes with it, if it isn't one left out.
                return update(part, in: folder, above, whole: true)
            }
            // In a package.
            guard let next = shared.names.number(of: entry) else { return }
            (folder, above) = (next, above + "/" + String(decoding: part, as: UTF8.self))
        }
        update(last, in: folder, above, whole: whole)
    }

    /// Makes one entry what the disk has now.
    private func update(_ name: [UInt8], in folder: UInt32, _ above: String, whole: Bool) {
        let path = above + "/" + String(decoding: name, as: UTF8.self)
        var found = files_entry(), written = [CChar](repeating: 0, count: 1024)
        let there = files_look(path, &found, &written) == 0
        // As the disk writes it: the case may have changed, and "é" is written in two ways.
        let real = there ? written[..<Int(found.length)].map { UInt8(bitPattern: $0) } : name
        if real != name || !there, let old = shared.names.find(name, in: folder) { drop(old) }
        guard there else { return }
        let flags = real.withUnsafeBufferPointer { Listing.flags($0, found.type, above, scope) }
        var known = shared.names.find(real, in: folder)
        guard let flags else {
            if let known { drop(known) }
            return
        }
        let kind = Files.Names.folder | Files.Names.package, time = UInt32(clamping: max(0, found.modified / 60))
        if let old = known, shared.names.flag(old) & kind != flags & kind { drop(old); known = nil }
        let entry = shared.change { names -> UInt32 in
            if let known { names.set(known, time: time); return known }
            return names.add(real, to: folder, flags: flags, time: time)
        }
        if flags == 0 { touch(Walk.File(path: above + "/" + String(decoding: real, as: UTF8.self), size: Int(found.size), modified: Int(found.modified))) }
        if known == nil || whole, let number = shared.names.number(of: entry) { reread(number, above + "/" + String(decoding: real, as: UTF8.self), deep: true) }
    }

    /// Saves when enough differs from the file that starting again would take a while.
    private func settled() {
        if watch.unsaved || shared.names.changes > max(1 << 12, shared.names.saved / 16) { save() }
        tell(Names.ready(shared.names.count))
        if watch.reading == 0, shared.text.isDue {
            watch.reading = shared.text.fresh.count
            watch.total = watch.reading
            work.async { [self] in readSome() }
        } else if watch.reading == 0 {
            tell(Text.ready(shared.text.count))
        }
    }

    /// Reads some of the files whose text isn't in a segment yet, then lets changes through before the next.
    private func readSome() {
        guard watch.running else { return }
        let due = shared.text.isDue ? Array(shared.text.due.prefix(1 << 13)) : []
        guard !due.isEmpty else {
            watch.reading = 0
            tell(Text.ready(shared.text.count))
            if shared.text.changed { saveText() }
            return
        }
        watch.reading = shared.text.fresh.count
        watch.total = max(watch.total, watch.reading)
        // Said for a real backlog, not for a few files changed.
        if watch.total > 1 << 10 { tell(Text.reading(done: watch.total - watch.reading, of: watch.total)) }
        do {
            let made = try onThread { [self] in Result { try Segment.build(due, reader: reader, next: name, progress: { _ in }) } }.get()
            shared.lock.withLock { _ in shared.text.put(made, for: due) }
            while let old = shared.text.mergeable {
                let new = try Segment.merge(old, to: name())
                shared.lock.withLock { _ in shared.text.replace(old, with: new) }
            }
        } catch {
            // The disk is full: tried again with the next changes. Until then a search reads the newest of them itself.
            watch.reading = 0
            return
        }
        work.async { [self] in readSome() }
    }

    private func name() -> URL {
        while true {
            watch.segments += 1
            let file = folder.appendingPathComponent("text-\(watch.segments).idx")
            if access(file.path, F_OK) != 0 { return file }
        }
    }

    /// Files not yet in a segment are told of again next time: the event written is from before them.
    private func saveText() {
        var text = shared.text
        guard (try? text.save(folder, event: text.fresh.isEmpty ? watch.event : watch.settled, signature: signature)) != nil else { return }
        if text.fresh.isEmpty { watch.settled = watch.event }
        shared.lock.withLock { _ in shared.text = text }
    }

    private func save() {
        do {
            let columns = shared.names.columns()
            try columns.write(to: file, event: watch.event, signature: signature, walked: shared.names.walked)
            guard let fresh = Files.Names(file) else { throw CocoaError(.fileReadCorruptFile) }
            let offline = Set(shared.names.roots().filter { shared.offline.contains($0.entry) }.map(\.path))
            shared.change { $0 = fresh }
            let away = Set(shared.names.roots().filter { offline.contains($0.path) }.map(\.entry))
            shared.lock.withLock { _ in shared.offline = away }
            watch.unsaved = false
        } catch {
            // The old file is still there, right up to its own event.
            watch.unsaved = true
        }
    }

    /// Only the event has changed: a few bytes.
    private func mark() { Files.Names.mark(file, event: watch.event) }

    // MARK: Disks

    private func visitRoots() {
        let known = shared.names.roots()
        for root in known { visit(root.entry, root.folder, root.path, new: true) }
        for folder in scope.folders where !known.contains(where: { $0.path == folder }) && access(folder, F_OK) == 0 {
            let entry = shared.change { $0.add(Array(folder.utf8), to: Files.Names.none, flags: Files.Names.folder, time: 0) }
            reread(shared.names.number(of: entry)!, folder, deep: true)
        }
    }

    /// A folder searched in may be on a disk that isn't here: its files are kept, and not shown. When it is back it is
    /// read again, since it may have been changed elsewhere.
    private func visit(_ entry: UInt32, _ folder: UInt32, _ path: String, new: Bool) {
        let here = access(path, F_OK) == 0, was = !shared.offline.contains(entry)
        if !here { shared.lock.withLock { _ in _ = shared.offline.insert(entry) }; return }
        shared.lock.withLock { _ in _ = shared.offline.remove(entry) }
        var own = stat(), index = stat()
        stat(path, &own); stat(file.deletingLastPathComponent().path, &index)
        if !was || (!new && own.st_dev != index.st_dev) { reread(folder, path, deep: true) }
    }

    // MARK: Listening

    /// What to watch. In a home folder most of what changes is in ~/Library and the dot folders, which aren't looked
    /// into: there the folders that are get watched one by one, and the top itself apart.
    func watched() -> (paths: [String], tops: [String]) {
        var paths: [String] = [], tops: [String] = []
        for folder in scope.folders {
            guard let listing = try? FileManager.default.contentsOfDirectory(atPath: folder) else { paths.append(folder); continue }
            var within: [String] = [], left = false
            for name in listing.sorted() {
                var info = stat()
                guard lstat(folder + "/" + name, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { continue }
                switch scope.kind(name, in: folder) {
                case .folder: within.append(folder + "/" + name)
                case .left: left = true
                case .package: break
                }
            }
            if left { paths += within; tops.append(folder) } else { paths.append(folder) }
        }
        return (paths, tops)
    }

    private func listen() {
        let (paths, tops) = watched()
        watch.paths = paths
        if !paths.isEmpty {
            var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
            let heard: FSEventStreamCallback = { _, info, count, paths, flags, ids in
                let index = Unmanaged<FilesIndex>.fromOpaque(info!).takeUnretainedValue()
                index.changed(UnsafeBufferPointer(start: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), count: count),
                           UnsafeBufferPointer(start: flags, count: count), UnsafeBufferPointer(start: ids, count: count))
            }
            let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFullHistory
            if let stream = FSEventStreamCreate(nil, heard, &context, paths as CFArray, watch.event, latency, FSEventStreamCreateFlags(flags)) {
                let ignored = scope.ignoredPaths.filter { path in paths.contains { path.hasPrefix($0 + "/") } }
                if !ignored.isEmpty { FSEventStreamSetExclusionPaths(stream, Array(ignored.sorted().prefix(8)) as CFArray) }
                FSEventStreamSetDispatchQueue(stream, work)
                FSEventStreamStart(stream)
                watch.stream = stream
            }
        }
        for top in tops {
            let fd = open(top, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: work)
            source.setEventHandler { [weak self] in self?.topChanged(top) }
            source.setCancelHandler { close(fd) }
            source.resume()
            watch.tops.append(source)
        }
        if watch.disks == nil, let session = DASessionCreate(nil) {
            let changed: DADiskDescriptionChangedCallback = { _, _, info in
                Unmanaged<FilesIndex>.fromOpaque(info!).takeUnretainedValue().disksChanged()
            }
            DARegisterDiskDescriptionChangedCallback(session, nil, [kDADiskDescriptionVolumePathKey] as CFArray, changed, Unmanaged.passUnretained(self).toOpaque())
            DASessionSetDispatchQueue(session, work)
            watch.disks = session
        }
    }

    private func deafen() {
        if let stream = watch.stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        watch.stream = nil
        watch.tops.forEach { $0.cancel() }
        watch.tops = []
        if !watch.running, let session = watch.disks { DASessionSetDispatchQueue(session, nil); watch.disks = nil }
    }

    /// Goes on from the last event with what is to be watched now: nothing between is missed.
    private func listenAgain() { deafen(); listen() }

    private func changed(_ paths: UnsafeBufferPointer<UnsafePointer<CChar>>, _ flags: UnsafeBufferPointer<FSEventStreamEventFlags>, _ ids: UnsafeBufferPointer<FSEventStreamEventId>) {
        guard watch.running else { return }
        heard.add(paths.count, ordering: .relaxed)
        // Each path once, with all that happened to it: what counts is what is there now.
        var order: [String] = [], all: [String: FSEventStreamEventFlags] = [:]
        for i in paths.indices {
            var path = String(cString: paths[i])
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            if all.updateValue((all[path] ?? 0) | flags[i], forKey: path) == nil { order.append(path) }
        }
        for path in order { apply(path, all[path]!) }
        if let last = ids.filter({ $0 != 0 && $0 != UInt64.max }).max() { watch.event = max(watch.event, last) }
        settled()
    }

    private func topChanged(_ top: String) {
        guard watch.running, let root = shared.names.roots().first(where: { $0.path == top }) else { return }
        guard access(top, F_OK) == 0 else { return visitRoots() }
        reread(root.folder, top, deep: false)
        if watched().paths != watch.paths { listenAgain() }
        settled()
    }

    private func disksChanged() {
        guard watch.running else { return }
        let before = shared.offline
        visitRoots()
        if shared.offline != before || watched().paths != watch.paths { listenAgain() }
        settled()
    }
}
