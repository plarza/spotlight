import CFiles
import Foundation
import Synchronization

/// What is left out, and what is looked into.
public struct Scope: Sendable, Equatable {
    /// Folders to look in, as full paths.
    public var folders: [String]
    /// Folders not to look into, by name ("node_modules") or as full paths.
    public var ignoredNames: Set<String>, ignoredPaths: Set<String>

    public init(folders: [String], ignored: [String]) {
        // Where they really are: that is how the system tells of changes.
        self.folders = folders.map { Self.real(($0 as NSString).expandingTildeInPath) }
        ignoredNames = Set(ignored.filter { !$0.contains("/") })
        ignoredPaths = Set(ignored.filter { $0.contains("/") }.map { Self.real(($0 as NSString).expandingTildeInPath) })
    }

    static func real(_ path: String) -> String {
        guard let found = realpath(path, nil) else { return path }
        defer { free(found) }
        return String(cString: found)
    }

    /// Folders shown as one thing: listed, not looked into.
    static let packages: Set<String> = [
        "app", "bundle", "framework", "photoslibrary", "xcodeproj", "xcworkspace", "playground", "pkg", "rtfd", "key",
        "pages", "numbers", "logicx", "band", "fcpbundle", "musiclibrary", "tvlibrary", "imovielibrary", "xcarchive",
        "plugin", "kext", "appex", "lproj", "nib", "xcassets", "scriptd", "workflow", "sparsebundle", "photolibrary",
    ]

    enum Kind { case left, folder, package }

    /// What becomes of a folder called this, in this one.
    func kind(_ name: String, in parent: String) -> Kind {
        // Hidden ones, those called ".noindex" (the Mac's way of asking), and those left out.
        if name.hasPrefix(".") || name.hasSuffix(".noindex") || ignoredNames.contains(name) { return .left }
        if !ignoredPaths.isEmpty, ignoredPaths.contains(parent + "/" + name) { return .left }
        if name.contains("."), Self.packages.contains((name as NSString).pathExtension.lowercased()) { return .package }
        return .folder
    }

    // MARK: Folders of made things

    /// Always made by tools, never written by hand.
    private static let made: Set<String> = ["node_modules", "DerivedData", "CoreSimulator", "__pycache__", "Caches"]
    /// In a folder of made things and nowhere else: what says so (cachedir.tag), and what Xcode leaves.
    static let marks = ["CACHEDIR.TAG", "ModuleCache.noindex"]
    private static let more = ["CMakeCache.txt", ".ninja_log", "XCBuildData", "Intermediates.noindex", "Build/Intermediates.noindex"]

    /// Whether tools made what is in this folder. It is shown and not looked into, as a package is: builds change
    /// thousands of files a minute in there, and nobody looks for one of them. "build" and the like may also be a
    /// folder of one's own scripts, so by name alone it isn't enough: git must leave it out, or its contents tell.
    func isMade(_ name: String, in parent: String) -> Bool {
        if Self.made.contains(name) { return true }
        // Nix's packages: a million and more files nobody wrote.
        if name == "store", parent.hasSuffix("/nix") { return true }
        let path = parent + "/" + name
        if Self.marks.contains(where: { access(path + "/" + $0, F_OK) == 0 }) { return true }
        guard ["build", "target", "out", "dist", "coverage"].contains(name.lowercased()) || ["build-", "build_", "build.", "cmake-build", "target-"].contains(where: name.lowercased().hasPrefix) else { return false }
        return Self.more.contains { access(path + "/" + $0, F_OK) == 0 } || isLeftOut(name, in: parent)
    }

    /// Whether git leaves the folder out, by the .gitignore files from here up to the top of the repository.
    private func isLeftOut(_ name: String, in parent: String) -> Bool {
        var folder = parent, below = name
        while folder.count > 1 {
            if let text = try? String(contentsOfFile: folder + "/.gitignore", encoding: .utf8) {
                for line in text.split(whereSeparator: \.isNewline) {
                    var pattern = line.trimmingCharacters(in: .whitespaces)
                    guard !pattern.isEmpty, !pattern.hasPrefix("#"), !pattern.hasPrefix("!") else { continue }
                    let isAnchored = pattern.dropLast().contains("/")
                    pattern = pattern.trimmingCharacters(in: ["/"])
                    if pattern.hasPrefix("**/") { pattern.removeFirst(3) }
                    if fnmatch(pattern, isAnchored ? below : name, 0) == 0 { return true }
                }
            }
            if access(folder + "/.git", F_OK) == 0 { return false }
            below = (folder as NSString).lastPathComponent + "/" + below
            folder = (folder as NSString).deletingLastPathComponent
        }
        return false
    }

    /// Tells one scope from another in a saved index.
    var signature: UInt64 {
        let text = (folders + ["|"] + ignoredNames.sorted() + ["|"] + ignoredPaths.sorted()).joined(separator: "\u{1}")
        return Array(text.utf8).withUnsafeBytes { UInt64(files_sum(0, $0.baseAddress, $0.count)) << 32 | UInt64($0.count) }
    }
}

/// One folder's entries, read from the disk and sorted by name.
struct Listing {
    struct Entry { let name: [UInt8]; let flags: UInt8; let time: UInt32; let seconds: Int64; let size: Int64; let stamp: UInt32; let touched: Int64 }
    var entries: [Entry] = []

    init() {}

    /// Nil when the folder can't be read: gone, or not allowed.
    init?(_ path: String, _ scope: Scope, _ buffer: UnsafeMutableRawBufferPointer) {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let most = buffer.count / 64
        withUnsafeTemporaryAllocation(of: files_entry.self, capacity: most) { found in
            while true {
                let count = files_list(fd, buffer.baseAddress, buffer.count, found.baseAddress, Int32(most))
                guard count > 0 else { return }
                for entry in found[..<Int(count)] {
                    let name = UnsafeBufferPointer(start: UnsafeRawPointer(entry.name!).assumingMemoryBound(to: UInt8.self), count: Int(entry.length))
                    guard let own = Self.flags(name, entry.type, path, scope) else { continue }
                    entries.append(Entry(name: Array(name), flags: own, time: UInt32(clamping: max(0, entry.modified / 60)), seconds: entry.modified, size: entry.size, stamp: Walk.stamp(entry), touched: entry.touched))
                }
            }
        }
        entries.sort { a, b in
            let shared = memcmp(a.name, b.name, min(a.name.count, b.name.count))
            return shared != 0 ? shared < 0 : a.name.count < b.name.count
        }
    }

    /// An entry's flags; nil when it is left out.
    static func flags(_ name: UnsafeBufferPointer<UInt8>, _ type: UInt8, _ parent: String, _ scope: Scope) -> UInt8? {
        guard type == 2 else { return 0 }
        let name = String(decoding: name, as: UTF8.self)
        switch scope.kind(name, in: parent) {
        case .left: return nil
        case .folder: return scope.isMade(name, in: parent) ? Names.package : Names.folder
        case .package: return Names.package
        }
    }
}

/// Everything in the folders searched, read by several threads at once. Folders are taken as they are found; each
/// one's entries go in side by side.
enum Walk {
    /// A file and what is known of it, for what reads the files too.
    struct File: Sendable { let path: String; let size: Int; let modified: Int; let stamp: UInt32 }

    /// Tells one state of a file from another: its size and the time it was changed, to the nanosecond.
    static func stamp(_ entry: files_entry) -> UInt32 {
        withUnsafeBytes(of: (entry.modified, entry.nanoseconds, entry.size)) { files_sum(0, $0.baseAddress, $0.count) }
    }

    /// `see` is told of every file, by any of the threads.
    static func all(_ scope: Scope, threads: Int, progress: @escaping @Sendable (Int) -> Void,
                    cancelled: @escaping @Sendable () -> Bool, touched: @escaping @Sendable ([String]) -> Void = { _ in }, since: Int64 = 0,
                    see: @escaping @Sendable (File) -> Void) -> Names.Columns {
        struct State { var columns = Names.Columns(); var queue: [(UInt32, String)] = []; var busy = 0; var told = 0 }
        let state = Mutex(State()), more = Condition()
        state.withLock { state in
            state.columns.reserveLots()
            for folder in scope.folders where access(folder, F_OK) == 0 {
                let number = state.columns.root(Array(folder.utf8), look: Rank.look(root: folder))
                state.queue.append((number, folder))
            }
        }
        let quality = Thread.current.qualityOfService
        let group = DispatchGroup()
        for _ in 0..<threads {
            group.enter()
            let thread = Thread {
                let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 17, alignment: 8)
                defer { buffer.deallocate(); group.leave() }
                while true {
                    let seen = more.count
                    let (next, done) = state.withLock { state -> ((UInt32, String)?, Bool) in
                        if cancelled() { state.queue = [] }
                        guard let next = state.queue.popLast() else { return (nil, state.busy == 0) }
                        state.busy += 1
                        return (next, false)
                    }
                    guard let (number, path) = next else {
                        if done { more.wake(); return }
                        more.wait(after: seen)
                        continue
                    }
                    let listing = Listing(path, scope, buffer)?.entries ?? []
                    for entry in listing where entry.flags & (Names.folder | Names.package) == 0 && entry.size > 0 {
                        see(File(path: path + "/" + String(decoding: entry.name, as: UTF8.self), size: Int(entry.size), modified: Int(entry.seconds), stamp: entry.stamp))
                    }
                    let new = listing.filter { $0.flags & Names.folder == 0 && $0.touched >= since }.map { path + "/" + String(decoding: $0.name, as: UTF8.self) }
                    if !new.isEmpty { touched(new) }
                    let count = state.withLock { state -> Int? in
                        state.columns.open(number)
                        let look = state.columns.look(number)
                        for entry in listing {
                            let own = entry.flags & Names.folder != 0 ? Rank.look(look, entry.name) : nil
                            if let made = state.columns.add(entry.name, to: number, flags: entry.flags, time: entry.time, look: own) {
                                state.queue.append((made, path + "/" + String(decoding: entry.name, as: UTF8.self)))
                            }
                        }
                        state.busy -= 1
                        guard state.columns.count - state.told >= 1 << 14 else { return nil }
                        state.told = state.columns.count
                        return state.told
                    }
                    more.wake()
                    if let count { progress(count) }
                }
            }
            thread.qualityOfService = quality
            thread.stackSize = 1 << 20
            thread.start()
        }
        group.wait()
        return state.withLock { $0.columns }
    }
}

/// Threads waiting for work, told when there may be some.
private final class Condition: @unchecked Sendable {
    private let condition = NSCondition()
    private var turns = 0
    var count: Int { condition.withLock { turns } }
    func wake() { condition.withLock { turns += 1; condition.broadcast() } }
    func wait(after seen: Int) { condition.withLock { while turns == seen { condition.wait() } } }
}
