import CFiles
import CoreServices
import DiskArbitration
import Foundation
import Synchronization

/// A private index of files, by name and by the text in them.
///
/// The disk is walked once. From then on the system tells what changes (FSEvents). What it tells is a hint of where to
/// look, never what happened: each path is looked up again. A folder is watched before it is read, so nothing falls in
/// between. What changed while this wasn't running isn't asked of the system, whose history has holes: the saved index
/// is used at once, and checked against the disk in the background. Nothing runs while no file changes.
///
/// A Mac where software is built changes thousands of files a minute, all day. So folders of made things aren't looked
/// into (`Scope.isMade`), only what is told of is read, and a folder that keeps changing is looked at ever more seldom
/// (`Heat`), until the launcher opens and asks for it.
public final class FilesIndex: Sendable {
    public struct Hit: Sendable {
        public let path: String
        public let isDirectory: Bool
        /// How likely it is the one meant, beside the others: a logarithm. And how its name was found.
        public let score: Double, match: Match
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
    final class Shared: @unchecked Sendable {
        let lock = Mutex(())
        var names = Files.Names()
        var text = Files.Text()
        var habits = Habits()
        var offline: Set<UInt32> = []

        func change<T>(_ body: (inout Files.Names) -> T) -> T { lock.withLock { _ in body(&names) } }
        func read<T>(_ body: (Files.Names, Habits, Set<UInt32>) -> T) -> T { lock.withLock { _ in body(names, habits, offline) } }
        func readNow<T>(_ body: (Files.Names, Habits, Set<UInt32>) -> T) -> T? { lock.withLockIfAvailable { _ in body(names, habits, offline) } }
    }

    /// Only touched on `work`.
    private final class Watch: @unchecked Sendable {
        /// One for the folders there were at the start, and one for each that came since: a stream that is never
        /// replaced misses nothing.
        var streams: [FSEventStreamRef] = []
        var tops: [String: DispatchSourceFileSystemObject] = [:]
        var paths: Set<String> = []
        var disks: DASession?
        var running = false
        /// A save failed (the disk is full): tried again with the next changes.
        var unsaved = false
        var state = State()
        /// How many files' text is still to be read, and whether that goes on.
        var reading = 0, total = 0
        var segments = 0
        var heat: [String: Heat] = [:]
        /// Counts the batches of changes, and when the one put off longest is due.
        var turn = 0, due = Double.infinity
        /// Until when nothing is put off, for a search about to be typed.
        var hurry = 0.0
        /// The folders searched, as they are for the batch at hand.
        var roots: [(entry: UInt32, folder: UInt32, path: String)] = []
        /// Files touched since they were last asked when they were opened, and when that was; whether what was learned from it is out of date.
        var touched: [String] = [], isNew = true, learned = 0
    }

    /// How often a folder changes, and what changed in it that wasn't looked at yet. One under a path and "/" is for
    /// reading that folder whole.
    private struct Heat {
        /// The batch it was last looked at in, and when that was; how long it is left alone since, and until when.
        var turn = 0, last = -Double.infinity, wait = 0.0, next = 0.0
        /// How long looking took in this batch.
        var took = 0.0
        var waiting: [String: FSEventStreamEventFlags] = [:]
    }

    /// The longest a folder that keeps changing is left alone.
    private static let longest = 256.0
    /// Looking at a folder may take this part of the time at most.
    private static let share = 1.0 / 128
    private static var now: Double { Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9 }

    let shared = Shared()
    private let watch = Watch()
    private let work: DispatchQueue
    private let file: URL
    public let scope: Scope
    /// Told of a file whose text is new or has changed, and of each picture in a folder where something did.
    private let changed: @Sendable (String) -> Void
    /// Pictures: found by what is in them, though they hold no text.
    public static let pictures: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "avif", "tiff", "gif"]
    private let quality: QualityOfService
    /// Asked to stop: what is being read is left where it is, so quitting never waits for a whole disk.
    private let stopping = Atomic(false)
    private let latency: Double
    private let told: @Sendable (State) -> Void
    /// Folders that aren't on this Mac's disks: what is in them comes last.
    private let far: @Sendable () -> [String]
    private let reader: Files.Text.Reader
    private let folder: URL
    /// Events told of, and folders read, since the start: for tests.
    public let heard = Atomic(0), read = Atomic(0)

    /// - Parameters:
    ///   - latency: how long changes are gathered before this wakes. `refresh` asks for them at once.
    ///   - reader: the text of PDFs and documents, one for each path.
    public init(folder: URL, scope: Scope, quality: QualityOfService = .background, latency: Double = 2,
                reader: @escaping @Sendable ([String]) -> [String] = { $0.map { _ in "" } }, changed: @escaping @Sendable (String) -> Void = { _ in }, far: @escaping @Sendable () -> [String] = { [] }, tell: @escaping @Sendable (State) -> Void = { _ in }) {
        self.changed = changed; self.far = far
        file = folder.appendingPathComponent("names.idx")
        (self.scope, self.quality, self.latency, self.reader, told, self.folder) = (scope, quality, latency, reader, tell, folder)
        // Emptied after each piece of work: what a walk leaves would otherwise stay for as long as the queue does.
        work = DispatchQueue(label: "files", qos: quality == .background ? .utility : .userInitiated, autoreleaseFrequency: .workItem)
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
            stopping.store(false, ordering: .relaxed)
            guard !watch.running else { return }
            watch.running = true
            unlink(file.path + ".part")
            let habits = Habits(opens)
            shared.lock.withLock { _ in shared.habits = habits }
            // What was read stays read, also when the names have to be listed anew.
            if let text = Files.Text.open(folder, signature: scope.signature) { shared.lock.withLock { _ in shared.text = text } }
            if let names = Files.Names(file), names.signature == scope.signature {
                let count = names.count
                shared.change { $0 = names }
                learn()
                tell(Names.ready(count))
                if shared.text.count > 0 { tell(Text.ready(shared.text.count)) }
                listen()
                // Behind what the folders tell first: a search needn't wait for it.
                work.async { [self] in if watch.running { check(); settled() } }
            } else {
                listen()
                walk()
                settled()
            }
        }
    }

    /// Stops, with everything known on the disk. Waits for that, but not for ever: a folder on a server that doesn't
    /// answer must not keep the app from quitting. What isn't saved is found again at the next launch.
    public func stop() {
        stopping.store(true, ordering: .relaxed)
        let done = DispatchSemaphore(value: 0)
        work.async { [self] in
            defer { done.signal() }
            guard watch.running else { return }
            watch.running = false
            deafen()
            if shared.names.changes > 0 { save() }
            saveText()
            shared.lock.withLock { _ in shared.habits.save(opens); shared.habits = Habits() }
            shared.change { $0 = Files.Names() }
            shared.lock.withLock { _ in shared.text = Files.Text() }
            tell(Names.off)
            tell(Text.none)
        }
        _ = done.wait(timeout: .now() + 2)
    }

    /// Reads the whole disk again.
    public func rebuild() { work.async { [self] in if watch.running { walk() } } }

    /// Asks for changes still being gathered: when a search is about to be typed.
    public func refresh() {
        work.async { [self] in
            watch.hurry = Self.now + 2
            for stream in watch.streams { FSEventStreamFlushAsync(stream) }
            // What changed in busy folders too, but for those that take long to read.
            if watch.running { catchUp { !$0.hasSuffix("/") } }
        }
    }

    /// Waits for all that was asked for so far: for tests.
    public func settle() {
        // Not the waiting kind of flush: called on the way out, it must not wait for ever.
        work.sync { for stream in watch.streams { FSEventStreamFlushAsync(stream) } }
        usleep(1 << 14)
        work.sync { if watch.running { catchUp { _ in true } } }
    }

    /// Whether text is still being read, and how many files' text is known: for tests.
    public var isReading: Bool { work.sync { watch.reading > 0 || shared.text.isDue } }
    public var texts: Int { shared.lock.withLock { _ in shared.text.count } }

    public var count: Int { shared.read { names, _, _ in names.count } }

    /// Opens what is saved, to be searched and nothing else: for measuring on a copy.
    public func openSaved() -> Bool {
        guard let names = Files.Names(file) else { return false }
        shared.change { $0 = names }
        shared.lock.withLock { _ in shared.habits = Habits(opens) }
        learn()
        return true
    }

    // MARK: Searching

    public func search(_ typed: String, limit: Int = 50, strong: Bool = false, slips: Bool = false, cancelled: @Sendable () -> Bool = { false }) -> [Hit] {
        // A few more, in case some have gone since the system last told.
        Self.there(shared.read { find(typed, limit + 8, strong, slips, cancelled, $0, $1, $2) }, limit)
    }

    /// The same without waiting, for the key just pressed; nil where it could take longer than one may: while the index is
    /// being changed, and for a Mac with very many files. Only what is on this Mac's own disks, as a server may not answer.
    public func searchNow(_ typed: String, limit: Int = 50, slips: Bool = true) -> [Hit]? {
        let found = shared.readNow { names, habits, offline in
            names.total > 1 << 19 ? nil : find(typed, limit + 8, false, slips, { false }, names, habits, offline).filter { $0.score > Double(Rank.far) / 2 }
        }
        return found?.map { Self.there($0, limit) }
    }

    private func find(_ typed: String, _ limit: Int, _ strong: Bool, _ slips: Bool, _ cancelled: @Sendable () -> Bool, _ names: Files.Names, _ habits: Habits, _ offline: Set<UInt32>) -> [Hit] {
        names.search(typed, limit: limit, strong: strong, slips: slips, habits: habits, offline: offline, cancelled: cancelled).map { hit in
            Hit(path: names.path(hit.entry), isDirectory: names.flag(hit.entry) & Files.Names.folder != 0, score: Double(hit.score), match: hit.match,
                modified: Date(timeIntervalSince1970: Double(names.time(hit.entry)) * 60))
        }
    }

    private static func there(_ found: [Hit], _ limit: Int) -> [Hit] {
        var hits: [Hit] = [], info = stat()
        for hit in found where hits.count < limit && lstat(hit.path, &info) == 0 { hits.append(hit) }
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
        shared.read { names, _, _ in (0..<UInt32(names.total)).filter { names.flag($0) & Files.Names.gone == 0 }.map { names.path($0) } }
    }

    /// The files whose names end in one of these, for each lot of endings, with when they changed; not those in folders
    /// made by tools. Goes through all the names, but on a copy, so no search waits for it, and works a folder's path out once.
    public func files(ending lots: [Set<String>]) -> [[(path: String, modified: Date)]] {
        let roots = scope.folders.map { ($0 as NSString).expandingTildeInPath }, names = shared.read { names, _, _ in names }
        var wanted: [UInt64: Int] = [:], folders: [UInt32: String?] = [:], out = [[(path: String, modified: Date)]](repeating: [], count: lots.count)
        for (n, lot) in lots.enumerated() { for ending in lot { wanted[Files.Names.ending(ending)] = n } }
        wanted[0] = nil
        for n in 0..<UInt32(names.total) {
            guard names.flag(n) & (Files.Names.gone | Files.Names.folder) == 0, let lot = wanted[names.ending(n)] else { continue }
            let parent = names.parent(n)
            guard parent != Files.Names.none else { continue }
            if folders[parent] == nil {
                let path = names.path(names.folders[Int(parent)].entry), root = roots.first { path == $0 || path.hasPrefix($0 + "/") }?.utf8.count ?? 0
                folders[parent] = .some(path.utf8.dropFirst(root).split(separator: 47).contains { TextKinds.made.contains(String(decoding: $0, as: UTF8.self)) } ? nil : path)
            }
            guard let folder = folders[parent]! else { continue }
            out[lot].append((folder + "/" + String(decoding: names.name(n), as: UTF8.self), Date(timeIntervalSince1970: Double(names.time(n)) * 60)))
        }
        return out
    }

    // MARK: Reading the disk (on `work`)

    private func walk() {
        tell(Names.building(0))
        let seen = Mutex<[Walk.File]>([]), touched = Mutex<[String]>([]), roots = scope.folders, since = shared.habits.since
        // With nothing to search meanwhile, someone may be waiting for it.
        let columns = onThread(shared.names.count == 0 ? .userInitiated : nil) { [self] in
            Walk.all(scope, threads: 4, progress: { count in self.work.async { if case .building = self.watch.state.names { self.tell(Names.building(count)) } } },
                     cancelled: { self.stopping.load(ordering: .relaxed) }, touched: { all in touched.withLock { $0 += all } }, since: since,
                     see: { file in if Files.Text.wants(file, below: roots) { seen.withLock { $0.append(file) } } })
        }
        guard !stopping.load(ordering: .relaxed) else { return }
        do {
            try columns.write(to: file, signature: scope.signature, walked: Date())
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
        watch.touched += touched.withLock { $0 }
        learn()
        tell(Names.ready(shared.names.count))
    }

    /// Reads every folder again and puts right what differs.
    private func check() { onThread { [self] in visitRoots(all: true) } }

    /// Reading the whole disk takes a thread of its own, at a quality of its own.
    private func onThread<T>(_ quality: QualityOfService? = nil, _ body: @escaping () -> T) -> T {
        nonisolated(unsafe) var result: T?
        nonisolated(unsafe) let body = body
        let done = DispatchSemaphore(value: 0)
        let thread = Thread { autoreleasepool { result = body() }; done.signal() }
        thread.qualityOfService = quality ?? self.quality
        thread.start()
        done.wait()
        defer { result = nil }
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
        while let (folder, path, deep) = stack.popLast(), !stopping.load(ordering: .relaxed) {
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
            let since = shared.habits.since
            for entry in listing.entries where entry.flags & Files.Names.folder == 0 && entry.touched >= since { watch.touched.append(path + "/" + String(decoding: entry.name, as: UTF8.self)) }
            for entry in listing.entries where entry.flags == 0 && entry.size > 0 {
                touch(Walk.File(path: path + "/" + String(decoding: entry.name, as: UTF8.self), size: Int(entry.size), modified: Int(entry.seconds), stamp: entry.stamp))
            }
            stack += under
        }
    }

    private func touch(_ file: Walk.File) {
        guard TextKinds.kind(name: (file.path as NSString).lastPathComponent, size: max(1, file.size)) != nil || Self.pictures.contains((file.path as NSString).pathExtension.lowercased()) else { return }
        let root = scope.folders.first { file.path.hasPrefix($0 + "/") }?.utf8.count ?? 0
        if Self.pictures.contains((file.path as NSString).pathExtension.lowercased()) { if !Files.Text.isMade(file.path, below: root) { changed(file.path) }; return }
        if shared.lock.withLock({ _ in shared.text.touch(file, below: root) }) { changed(file.path) }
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
        let has = { (any: Int) in flags & FSEventStreamEventFlags(any) != 0 }
        let swapped = has(kFSEventStreamEventFlagRootChanged)
        if swapped { visitRoots() }
        if swapped { watch.roots = shared.names.roots() }
        guard let root = watch.roots.filter({ path == $0.path || path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) else {
            // Something above all of it.
            if has(kFSEventStreamEventFlagMustScanSubDirs) { for root in watch.roots { whenCool(root.path + "/", root.path, flags) { reread(root.folder, root.path, deep: true) } } }
            return
        }
        let whole = swapped || has(kFSEventStreamEventFlagMustScanSubDirs) || has(kFSEventStreamEventFlagItemRenamed) || has(kFSEventStreamEventFlagItemCloned)
            || has(kFSEventStreamEventFlagMount) || has(kFSEventStreamEventFlagUnmount)
        let parts = path.dropFirst(root.path.count).utf8.split(separator: 47).map(Array.init)
        guard let last = parts.last else { return whenCool(root.path + (whole ? "/" : ""), path, flags) { reread(root.folder, root.path, deep: whole) } }
        // What says that a folder is one of made things came, or went: that is about the folder.
        if parts.count > 1, Scope.marks.contains(String(decoding: last, as: UTF8.self)) { return apply((path as NSString).deletingLastPathComponent, FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)) }
        var folder = root.folder, above = root.path
        for part in parts.dropLast() {
            guard let entry = shared.names.find(part, in: folder) else {
                // A folder not heard of yet: all of it comes with it, if it isn't one left out.
                let name = String(decoding: part, as: UTF8.self)
                guard scope.kind(name, in: above) != .left else { return }
                return whenCool(above, above + "/" + name, FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated)) { update(part, in: folder, above, whole: true) }
            }
            // In a package.
            guard let next = shared.names.number(of: entry) else { return }
            (folder, above) = (next, above + "/" + String(decoding: part, as: UTF8.self))
        }
        let known = shared.names.find(last, in: folder)
        if known == nil, has(kFSEventStreamEventFlagItemIsDir), scope.kind(String(decoding: last, as: UTF8.self), in: above) == .left { return }
        // A folder told of because something in it changed: only its time is new, and it isn't what keeps changing.
        let structure = kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemCloned
        if let known, shared.names.number(of: known) != nil {
            if whole { return whenCool(path + "/", path, flags) { update(last, in: folder, above, whole: true) } }
            if !has(structure) { return update(last, in: folder, above, whole: false) }
        }
        whenCool(above, path, flags) { update(last, in: folder, above, whole: whole) }
    }

    /// Looks now, or later if this folder keeps changing: each time it has changed again the wait doubles.
    private func whenCool(_ key: String, _ path: String, _ flags: FSEventStreamEventFlags, _ look: () -> Void) {
        let now = Self.now
        var heat = watch.heat[key] ?? Heat()
        if heat.turn != watch.turn {
            guard now >= heat.next || now < watch.hurry && !key.hasSuffix("/") else {
                // Where it is kept, not in a copy: a build leaves thousands waiting.
                watch.heat[key]!.waiting[path, default: 0] |= flags
                return
            }
            (heat.turn, heat.took) = (watch.turn, 0)
        }
        look()
        heat.took += Self.now - now
        watch.heat[key] = heat
    }

    /// After a batch: how long each folder looked at is left alone, and when to look at what waits.
    private func cool() {
        let now = Self.now
        var first = Double.infinity
        for (key, var heat) in watch.heat {
            if heat.turn == watch.turn {
                let again = now - heat.last < 2 * max(heat.wait, latency)
                heat.wait = again ? min(Self.longest, max(latency, heat.wait * 2)) : 0
                heat.next = now + max(heat.wait, heat.took / Self.share)
                (heat.last, heat.turn) = (now, 0)
                watch.heat[key] = heat
            } else if heat.waiting.isEmpty, now - heat.last > 2 * max(heat.wait, latency), now >= heat.next {
                watch.heat[key] = nil
            }
            if !heat.waiting.isEmpty { first = min(first, heat.next) }
        }
        guard first < watch.due else { return }
        watch.due = first
        work.asyncAfter(deadline: .now() + max(0, first - now)) { [self] in
            // Another came since that was due sooner, and did this.
            guard watch.running, watch.due == first else { return }
            catchUp { _ in false }
        }
    }

    /// Looks at what was put off and is due, or is wanted now.
    private func catchUp(_ wanted: (String) -> Bool) {
        let now = Self.now
        var all: [(String, FSEventStreamEventFlags)] = []
        for (key, heat) in watch.heat where !heat.waiting.isEmpty && (now >= heat.next || wanted(key)) {
            all += heat.waiting.map { ($0.key, $0.value) }
            watch.heat[key]!.waiting = [:]
            watch.heat[key]!.next = 0
        }
        watch.due = .infinity
        if !all.isEmpty { batch(all) } else { cool() }
    }

    private func batch(_ all: [(String, FSEventStreamEventFlags)]) {
        watch.turn += 1
        watch.roots = shared.names.roots()
        for (path, flags) in all { apply(path, flags) }
        cool()
        settled()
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
        if flags == 0 { touch(Walk.File(path: above + "/" + String(decoding: real, as: UTF8.self), size: Int(found.size), modified: Int(found.modified), stamp: Walk.stamp(found))) }
        if flags & Files.Names.folder == 0, shared.lock.withLock({ _ in shared.habits.opened(path, files_opened(path)) }) { watch.isNew = true }
        // One that was there is read whole only if another may have taken its place.
        if known == nil || whole, let number = shared.names.number(of: entry) { reread(number, above + "/" + String(decoding: real, as: UTF8.self), deep: true) }
    }

    /// Saves when enough differs from the file that starting again would take a while.
    private func settled() {
        if watch.unsaved || shared.names.changes > max(1 << 12, shared.names.saved / 16) { save() }
        ask()
        if watch.isNew || shared.names.folders.count > watch.learned + watch.learned / 16 { learn() }
        tell(Names.ready(shared.names.count))
        if watch.reading == 0, shared.text.isDue {
            watch.reading = shared.text.fresh.count
            watch.total = watch.reading
            work.async { [self] in readSome() }
        } else if watch.reading == 0 {
            tell(Text.ready(shared.text.count))
        }
    }

    private var opens: URL { folder.appendingPathComponent("opened.json") }

    /// Asks of each file touched since the last time when it was opened.
    private func ask() {
        let all = watch.touched, from = Int64(Date().timeIntervalSince1970)
        guard !all.isEmpty else { return }
        watch.touched = []
        let found = Mutex<[(String, Int64)]>([]), stretch = 1 << 9
        DispatchQueue.concurrentPerform(iterations: (all.count + stretch - 1) / stretch) { n in
            guard !stopping.load(ordering: .relaxed) else { return }
            let some = all[n * stretch..<min(all.count, (n + 1) * stretch)].compactMap { path -> (String, Int64)? in let at = files_opened(path); return at > 0 ? (path, at) : nil }
            if !some.isEmpty { found.withLock { $0 += some } }
        }
        guard !stopping.load(ordering: .relaxed) else { return }
        shared.lock.withLock { _ in
            for (path, at) in found.withLock({ $0 }) where shared.habits.opened(path, at) { watch.isNew = true }
            // A minute over, for what was touched while it was asked.
            shared.habits.asked(until: from - 64)
            shared.habits.save(opens)
        }
    }

    /// Works out anew what the files opened say of the others.
    private func learn() {
        let away = far()
        shared.lock.withLock { _ in shared.habits.learn(&shared.names, far: away) }
        (watch.isNew, watch.learned) = (false, shared.names.folders.count)
    }

    /// Reads some of the files whose text isn't in a segment yet, then lets changes through before the next.
    private func readSome() {
        guard watch.running, !stopping.load(ordering: .relaxed) else { return }
        let due = shared.text.isDue ? Array(shared.text.due.prefix(1 << 13)) : []
        guard !due.isEmpty else {
            watch.reading = 0
            tell(Text.ready(shared.text.count))
            if shared.text.changed { saveText() }
            // Reading much leaves much behind: back to the system.
            if watch.total > 1 << 10 { malloc_zone_pressure_relief(nil, 0) }
            watch.total = 0
            return
        }
        watch.reading = shared.text.fresh.count
        watch.total = max(watch.total, watch.reading)
        // Said for a real backlog, not for a few files changed.
        if watch.total > 1 << 10 { tell(Text.reading(done: watch.total - watch.reading, of: watch.total)) }
        do {
            let made = try onThread { [self] in Result { try Segment.build(due, reader: reader, next: name, cancelled: { self.stopping.load(ordering: .relaxed) }) } }.get()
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

    private func saveText() {
        var text = shared.text
        guard (try? text.save(folder, signature: scope.signature)) != nil else { return }
        shared.lock.withLock { _ in shared.text = text }
    }

    private func save() {
        do {
            let columns = shared.names.columns()
            try columns.write(to: file, signature: scope.signature, walked: shared.names.walked)
            guard let fresh = Files.Names(file) else { throw CocoaError(.fileReadCorruptFile) }
            let offline = Set(shared.names.roots().filter { shared.offline.contains($0.entry) }.map(\.path))
            shared.change { $0 = fresh }
            learn()
            let away = Set(shared.names.roots().filter { offline.contains($0.path) }.map(\.entry))
            shared.lock.withLock { _ in shared.offline = away }
            watch.unsaved = false
        } catch {
            // The old file is still there: checked against the disk next time.
            watch.unsaved = true
        }
    }

    // MARK: Disks

    /// Looks which folders are there. One on a disk that isn't here keeps its files, which aren't shown; back again it
    /// is read, since it may have been changed elsewhere. `all`: reads those that never went too.
    private func visitRoots(all: Bool = false) {
        let known = shared.names.roots()
        for root in known {
            let here = access(root.path, F_OK) == 0, away = shared.offline.contains(root.entry)
            shared.lock.withLock { _ in if here { shared.offline.remove(root.entry) } else { shared.offline.insert(root.entry) } }
            if here, away || all { reread(root.folder, root.path, deep: true) }
        }
        for folder in scope.folders where !known.contains(where: { $0.path == folder }) && access(folder, F_OK) == 0 {
            let entry = shared.change { $0.add(Array(folder.utf8), to: Files.Names.none, flags: Files.Names.folder, time: 0) }
            reread(shared.names.number(of: entry)!, folder, deep: true)
        }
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

    /// Watches what isn't watched yet.
    private func listen() {
        let (paths, tops) = watched()
        // A folder that went is watched anew when it is back.
        watch.paths.formIntersection(paths)
        let new = paths.filter { !watch.paths.contains($0) }
        watch.paths.formUnion(new)
        if !new.isEmpty {
            var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
            let heard: FSEventStreamCallback = { _, info, count, paths, flags, _ in
                let index = Unmanaged<FilesIndex>.fromOpaque(info!).takeUnretainedValue()
                index.changed(UnsafeBufferPointer(start: paths.assumingMemoryBound(to: UnsafePointer<CChar>.self), count: count),
                              UnsafeBufferPointer(start: flags, count: count))
            }
            let flags = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
            if let stream = FSEventStreamCreate(nil, heard, &context, new as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, FSEventStreamCreateFlags(flags)) {
                let ignored = scope.ignoredPaths.filter { path in new.contains { path.hasPrefix($0 + "/") } }
                if !ignored.isEmpty { FSEventStreamSetExclusionPaths(stream, Array(ignored.sorted().prefix(8)) as CFArray) }
                FSEventStreamSetDispatchQueue(stream, work)
                FSEventStreamStart(stream)
                watch.streams.append(stream)
            }
        }
        for top in tops where watch.tops[top] == nil {
            let fd = open(top, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete, .revoke], queue: work)
            source.setEventHandler { [weak self] in self?.topChanged(top) }
            source.setCancelHandler { close(fd) }
            source.resume()
            watch.tops[top] = source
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
        for stream in watch.streams { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        watch.streams = []
        watch.heat = [:]
        watch.due = .infinity
        watch.paths = []
        watch.tops.values.forEach { $0.cancel() }
        watch.tops = [:]
        if let session = watch.disks { DASessionSetDispatchQueue(session, nil) }
        watch.disks = nil
    }

    private func changed(_ paths: UnsafeBufferPointer<UnsafePointer<CChar>>, _ flags: UnsafeBufferPointer<FSEventStreamEventFlags>) {
        guard watch.running else { return }
        heard.add(paths.count, ordering: .relaxed)
        // Each path once, with all that happened to it: what counts is what is there now.
        var order: [String] = [], all: [String: FSEventStreamEventFlags] = [:]
        // Most of what a build changes is in a few folders that aren't looked into: known by how the path starts, the
        // last one met first. Found anew for each batch, as such a folder may have gone. Its own events come through.
        var shut: [[CChar]] = []
        let roots = shared.names.roots()
        for i in paths.indices {
            if let n = shut.firstIndex(where: { strncmp(paths[i], $0, $0.count) == 0 }) {
                if n > 0 { shut.swapAt(0, n) }
                continue
            }
            var path = String(cString: paths[i])
            while path.utf8.count > 1, path.utf8.last == 47 { path.removeLast() }
            if all.updateValue((all[path] ?? 0) | flags[i], forKey: path) == nil {
                order.append(path)
                if shut.count < 64, let folder = shutFolder(above: path, roots) {
                    shut.insert((folder + "/").utf8.map { CChar(bitPattern: $0) }, at: 0)
                    all[path] = nil
                    order.removeLast()
                }
            }
        }
        if !order.isEmpty { batch(order.map { ($0, all[$0]!) }) }
    }

    /// The folder this is in that isn't looked into, if there is one.
    private func shutFolder(above path: String, _ roots: [(entry: UInt32, folder: UInt32, path: String)]) -> String? {
        guard let root = roots.filter({ path.hasPrefix($0.path + "/") }).max(by: { $0.path.count < $1.path.count }) else { return nil }
        var folder = root.folder, above = root.path
        for part in path.dropFirst(root.path.count).utf8.split(separator: 47).dropLast() {
            let name = String(decoding: part, as: UTF8.self)
            guard let entry = shared.names.find(Array(part), in: folder) else { return scope.kind(name, in: above) == .left ? above + "/" + name : nil }
            above += "/" + name
            guard let next = shared.names.number(of: entry) else { return above }
            folder = next
        }
        return nil
    }

    private func topChanged(_ top: String) {
        guard watch.running else { return }
        guard access(top, F_OK) == 0, let root = shared.names.roots().first(where: { $0.path == top }) else { return disksChanged() }
        listen()
        reread(root.folder, top, deep: false)
        settled()
    }

    private func disksChanged() {
        guard watch.running else { return }
        // A folder that isn't there isn't heard from: watched again from the start when it is.
        for top in watch.tops.keys where access(top, F_OK) != 0 { watch.tops.removeValue(forKey: top)?.cancel() }
        watch.paths = watch.paths.filter { access($0, F_OK) == 0 }
        listen()
        visitRoots()
        settled()
    }
}
