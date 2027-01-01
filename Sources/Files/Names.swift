import CFiles
import Foundation

/// The names of every file, and what finding one needs to know about it.
///
/// Most of it is a file mapped into memory: its pages belong to the system's file cache, so a million files cost the
/// app nearly nothing. The entries of a folder lie side by side, sorted by name, so a path is found by a few binary
/// searches and a file's folders by following numbers. What changes is written to the mapping's private copy (a time, a
/// file that went) or added after it (a file that came), and `save` writes it all as a new file.
///
/// `FilesIndex` holds it: changed on one queue, under a lock that searches take too.
struct Names {
    /// A folder the index holds.
    struct Folder {
        /// Its own entry.
        var entry: UInt32
        /// Its entries in the saved part.
        var first: UInt32, count: UInt32
        /// How deep its files are, and what its path takes away from their rank (`Rank`).
        var look: UInt32
    }

    static let none = UInt32.max
    /// An entry's flags.
    static let folder: UInt8 = 1, package: UInt8 = 2, gone: UInt8 = 4, foreign: UInt8 = 8, opened: UInt8 = 16

    /// The saved part: a file mapped privately, and where its columns are.
    private var map: Map?
    // What was added since.
    private var starts: [UInt32] = [0]          // where each name starts in `text`, and where the next would
    private var parents: [UInt32] = []
    private var times: [UInt32] = []
    private var flags: [UInt8] = []
    private var text: [UInt8] = []              // names as they are found by: each ends with a zero
    private(set) var folders: [Folder] = []     // all of them, the saved ones too
    private var tops: [UInt32] = []             // the folders searched in
    private var added: [UInt32: [UInt32]] = [:] // a folder's entries since, by folder
    private var numbers: [UInt32: UInt32] = [:] // the folder an entry since is
    private var written: [UInt32: [UInt8]] = [:]// names not in ASCII, as they are written, of entries since
    private var lookup: [UInt64: UInt32] = [:]  // an entry since, by its folder and name
    private var collided = false                // two of them fell on one number: look through the folder instead
    private var lost = 0

    /// Which folders it is of: another index is needed for others.
    var signature: UInt64 = 0
    /// When the disk was last walked whole.
    var walked = Date.distantPast

    init() {}

    var saved: Int { map?.count ?? 0 }
    var total: Int { saved + parents.count }
    /// The files and folders in it now.
    var count: Int { total - lost }
    /// How much differs from the file it was opened from.
    var changes: Int { parents.count + lost }

    // MARK: Entries

    @inline(__always) func parent(_ i: UInt32) -> UInt32 { let n = saved; return Int(i) < n ? map!.parents[Int(i)] : parents[Int(i) - n] }
    @inline(__always) func flag(_ i: UInt32) -> UInt8 { let n = saved; return Int(i) < n ? map!.flags[Int(i)] : flags[Int(i) - n] }
    @inline(__always) func time(_ i: UInt32) -> UInt32 { let n = saved; return Int(i) < n ? map!.times[Int(i)] : times[Int(i) - n] }

    mutating func set(_ i: UInt32, time: UInt32) {
        let n = saved
        if Int(i) < n { if map!.times[Int(i)] != time { map!.times[Int(i)] = time } } else { times[Int(i) - n] = time }
    }

    private mutating func set(_ i: UInt32, flag: UInt8) {
        let n = saved
        if Int(i) < n { map!.flags[Int(i)] |= flag } else { flags[Int(i) - n] |= flag }
    }

    /// Notes that a file has been opened, for a search to look up when; not kept in the file.
    mutating func note(opened i: UInt32) { set(i, flag: Self.opened) }

    /// The entry at a path, if it is there.
    func entry(_ path: String) -> UInt32? {
        for top in roots() where path.hasPrefix(top.path + "/") {
            var folder = top.folder, parts = path.utf8.dropFirst(top.path.utf8.count).split(separator: 47)[...]
            while let part = parts.popFirst(), let entry = find(Array(part), in: folder) {
                if parts.isEmpty { return entry }
                guard let next = number(of: entry) else { break }
                folder = next
            }
        }
        return nil
    }

    /// The name as it is written on the disk.
    func name(_ i: UInt32) -> [UInt8] {
        let n = saved
        if Int(i) >= n {
            if let written = written[i] { return written }
            let j = Int(i) - n
            return Array(text[Int(starts[j])..<Int(starts[j + 1]) - 1])
        }
        let map = map!
        if map.flags[Int(i)] & Self.foreign != 0, let own = map.foreign(i) { return Array(own) }
        return Array(UnsafeBufferPointer(start: map.text + Int(map.starts[Int(i)]), count: Int(map.starts[Int(i) + 1] - map.starts[Int(i)]) - 1))
    }

    /// What stands after the last dot of a name, in small letters, in one number; 0 if there is nothing or more than eight.
    func ending(_ i: UInt32) -> UInt64 {
        let n = saved
        guard Int(i) < n else { return name(i).withUnsafeBufferPointer(Self.ending) }
        let map = map!
        if map.flags[Int(i)] & Self.foreign != 0, let own = map.foreign(i) { return Self.ending(own) }
        return Self.ending(UnsafeBufferPointer(start: map.text + Int(map.starts[Int(i)]), count: Int(map.starts[Int(i) + 1] - map.starts[Int(i)]) - 1))
    }
    static func ending(_ name: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var out: UInt64 = 0, n = name.count - 1, shift: UInt64 = 0
        while n > 0, shift <= 64 {
            let c = name[n]
            if c == 46 { return out }
            if shift == 64 { return 0 }
            out |= UInt64(c >= 65 && c <= 90 ? c + 32 : c) << shift; shift += 8; n -= 1
        }
        return 0
    }
    static func ending(_ text: String) -> UInt64 { text.utf8.count > 8 ? 0 : text.utf8.reduce(0) { $0 << 8 | UInt64($1) } }

    /// Compares an entry's written name with bytes, as the folder is sorted.
    private func compare(_ i: UInt32, _ name: UnsafeBufferPointer<UInt8>) -> Int32 {
        func order(_ own: UnsafeBufferPointer<UInt8>) -> Int32 {
            let shared = memcmp(own.baseAddress!, name.baseAddress!, min(own.count, name.count))
            return shared != 0 ? shared : Int32(own.count - name.count)
        }
        let n = saved
        if Int(i) >= n { return name.withMemoryRebound(to: UInt8.self) { _ in self.name(i).withUnsafeBufferPointer(order) } }
        let map = map!
        if map.flags[Int(i)] & Self.foreign != 0, let own = map.foreign(i) { return order(own) }
        return order(UnsafeBufferPointer(start: map.text + Int(map.starts[Int(i)]), count: Int(map.starts[Int(i) + 1] - map.starts[Int(i)]) - 1))
    }

    /// The entry of a name in a folder, if it is there now.
    func find(_ name: [UInt8], in folder: UInt32) -> UInt32? {
        name.withUnsafeBufferPointer { name in
            guard name.baseAddress != nil else { return nil }
            let f = folders[Int(folder)]
            var low = f.first, high = f.first + f.count
            while low < high {
                let middle = (low + high) / 2
                let order = compare(middle, name)
                if order == 0 {
                    if flag(middle) & Self.gone == 0 { return middle }
                    break
                }
                if order < 0 { low = middle + 1 } else { high = middle }
            }
            if let entry = lookup[Self.key(folder, name)], flag(entry) & Self.gone == 0, compare(entry, name) == 0 { return entry }
            return collided ? added[folder]?.first { flag($0) & Self.gone == 0 && compare($0, name) == 0 } : nil
        }
    }

    private static func key(_ folder: UInt32, _ name: UnsafeBufferPointer<UInt8>) -> UInt64 {
        name.reduce(0xcbf2_9ce4_8422_2325 ^ UInt64(folder) &* 0x9E37_79B9_7F4A_7C15) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }

    /// The folder an entry is; nil for a file.
    func number(of entry: UInt32) -> UInt32? {
        guard flag(entry) & Self.folder != 0 else { return nil }
        if Int(entry) >= saved { return numbers[entry] }
        // The saved folders are in the order of their entries.
        var low = 0, high = map!.folders
        while low < high {
            let middle = (low + high) / 2, own = folders[middle].entry
            if own == entry { return UInt32(middle) }
            if own < entry { low = middle + 1 } else { high = middle }
        }
        return nil
    }

    /// The folder's entries that are there now.
    func children(of folder: UInt32) -> [UInt32] {
        let f = folders[Int(folder)]
        return ((f.first..<f.first + f.count) + (added[folder] ?? [])).filter { flag($0) & Self.gone == 0 }
    }

    /// The folders searched in: entries with no parent, whose name is a path.
    func roots() -> [(entry: UInt32, folder: UInt32, path: String)] {
        tops.filter { flag(folders[Int($0)].entry) & Self.gone == 0 }
            .map { (folders[Int($0)].entry, $0, String(decoding: name(folders[Int($0)].entry), as: UTF8.self)) }
    }

    func path(_ entry: UInt32) -> String {
        var parts: [[UInt8]] = [], at = entry
        while true {
            parts.append(name(at))
            let up = parent(at)
            if up == Self.none { break }
            at = folders[Int(up)].entry
        }
        var bytes: [UInt8] = []
        for (n, part) in parts.reversed().enumerated() {
            if n > 0, bytes.last != 47 { bytes.append(47) }
            bytes += part
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Changing

    /// Adds an entry after the saved ones. A folder's number, if it is one, is made too.
    @discardableResult
    mutating func add(_ name: [UInt8], to parent: UInt32, flags own: UInt8, time: UInt32) -> UInt32 {
        let entry = UInt32(total)
        var own = own
        if name.allSatisfy({ $0 < 128 }) {
            text += name
        } else {
            own |= Self.foreign
            written[entry] = name
            text += Array(String(decoding: name, as: UTF8.self).folded.utf8)
        }
        text.append(0)
        starts.append(UInt32(text.count))
        // A search reads a little past the end.
        if text.capacity < text.count + Self.slack { text.reserveCapacity(text.count * 2 + Self.slack) }
        parents.append(parent)
        times.append(time)
        flags.append(own)
        if parent != Self.none {
            added[parent, default: []].append(entry)
            if let other = lookup.updateValue(entry, forKey: name.withUnsafeBufferPointer { Self.key(parent, $0) }), flag(other) & Self.gone == 0 { collided = true }
        }
        if own & Self.folder != 0 {
            numbers[entry] = UInt32(folders.count)
            if parent == Self.none { tops.append(UInt32(folders.count)) }
            let look = parent == Self.none ? Rank.look(root: String(decoding: name, as: UTF8.self)) : Rank.look(folders[Int(parent)].look, name)
            folders.append(Folder(entry: entry, first: 0, count: 0, look: look))
        }
        return entry
    }

    /// Takes away an entry and, for a folder, everything in it. Tells of each file gone.
    mutating func remove(_ entry: UInt32, _ tell: (UInt32) -> Void = { _ in }) {
        var left = [entry]
        while let next = left.popLast() {
            guard flag(next) & Self.gone == 0 else { continue }
            if let number = number(of: next) { left += children(of: number) } else { tell(next) }
            set(next, flag: Self.gone)
            lost += 1
        }
    }

    // MARK: The parts a search reads

    /// The columns of the saved entries, or of those since.
    struct Part {
        let base: UInt32
        let count: Int
        let starts: UnsafePointer<UInt32>, parents: UnsafePointer<UInt32>, times: UnsafePointer<UInt32>, flags: UnsafePointer<UInt8>
        let text: UnsafePointer<UInt8>
    }

    /// Calls with each part; `text` can be read a little past its end.
    func parts(_ use: (Part) -> Void) {
        if let map {
            use(Part(base: 0, count: map.count, starts: map.starts, parents: map.parents, times: map.times, flags: map.flags, text: map.text))
        }
        guard !parents.isEmpty else { return }
        let n = UInt32(saved)
        starts.withUnsafeBufferPointer { s in parents.withUnsafeBufferPointer { p in times.withUnsafeBufferPointer { t in
            flags.withUnsafeBufferPointer { f in text.withUnsafeBufferPointer { x in
                use(Part(base: n, count: p.count, starts: s.baseAddress!, parents: p.baseAddress!, times: t.baseAddress!, flags: f.baseAddress!,
                         text: x.baseAddress!))
            } }
        } } }
    }

    static let slack = 1024

    /// How long a name that isn't ASCII is as written.
    func writtenLength(_ entry: UInt32) -> Int {
        Int(entry) >= saved ? written[entry]?.count ?? 0 : map!.foreign(entry)?.count ?? 0
    }
}

// MARK: - The file

extension Names {
    /// A saved index, mapped so that writing to it changes only this process's copy.
    final class Map {
        private let base: UnsafeMutableRawPointer
        private let size: Int
        let count: Int, folders: Int, foreigners: Int
        let starts: UnsafePointer<UInt32>, parents: UnsafePointer<UInt32>
        let times: UnsafeMutablePointer<UInt32>, flags: UnsafeMutablePointer<UInt8>
        let table: UnsafePointer<Folder>
        let text: UnsafePointer<UInt8>
        private let foreignEntries: UnsafePointer<UInt32>, foreignStarts: UnsafePointer<UInt32>, foreignText: UnsafePointer<UInt8>
        let header: Header

        struct Header {
            var magic: UInt32 = Header.good, sum: UInt32 = 0    // the sum is of everything after the header
            var count: UInt32, folders: UInt32, foreigners: UInt32, foreignText: UInt32
            var text: UInt32, unused: UInt32 = 0
            var signature: UInt64
            var walked: Double
            var own: UInt64 = 0                                 // the sum of this header
        }

        /// Nil for a file that isn't one of these, is cut short, or has a byte wrong.
        init?(_ file: URL) {
            let fd = open(file.path, O_RDONLY)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var info = stat()
            let head = MemoryLayout<Header>.size
            guard fstat(fd, &info) == 0, info.st_size >= head else { return nil }
            size = Int(info.st_size)
            guard let mapped = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE, fd, 0), mapped != MAP_FAILED else { return nil }
            base = mapped
            header = mapped.load(as: Header.self)
            (count, folders, foreigners) = (Int(header.count), Int(header.folders), Int(header.foreigners))
            let layout = Layout(header)
            var checked = header
            checked.own = 0
            guard header.magic == Header.good, header.own == UInt64(withUnsafeBytes(of: checked) { files_sum(0, $0.baseAddress, $0.count) }),
                  size == layout.end, files_sum(0, mapped + head, size - head) == header.sum else {
                munmap(mapped, size)
                return nil
            }
            starts = UnsafePointer((mapped + layout.starts).assumingMemoryBound(to: UInt32.self))
            parents = UnsafePointer((mapped + layout.parents).assumingMemoryBound(to: UInt32.self))
            times = (mapped + layout.times).assumingMemoryBound(to: UInt32.self)
            flags = (mapped + layout.flags).assumingMemoryBound(to: UInt8.self)
            table = UnsafePointer((mapped + layout.table).assumingMemoryBound(to: Folder.self))
            foreignEntries = UnsafePointer((mapped + layout.foreignEntries).assumingMemoryBound(to: UInt32.self))
            foreignStarts = UnsafePointer((mapped + layout.foreignStarts).assumingMemoryBound(to: UInt32.self))
            foreignText = UnsafePointer((mapped + layout.foreignText).assumingMemoryBound(to: UInt8.self))
            text = UnsafePointer((mapped + layout.text).assumingMemoryBound(to: UInt8.self))
        }

        deinit { munmap(base, size) }

        func foreign(_ entry: UInt32) -> UnsafeBufferPointer<UInt8>? {
            var low = 0, high = foreigners
            while low < high {
                let middle = (low + high) / 2, own = foreignEntries[middle]
                if own == entry {
                    return UnsafeBufferPointer(start: foreignText + Int(foreignStarts[middle]), count: Int(foreignStarts[middle + 1] - foreignStarts[middle]))
                }
                if own < entry { low = middle + 1 } else { high = middle }
            }
            return nil
        }
    }

    /// Where each column starts in the file.
    struct Layout {
        let starts, parents, times, table, foreignEntries, foreignStarts, flags, foreignText, text, end: Int

        init(_ h: Map.Header) {
            var at = MemoryLayout<Map.Header>.size
            func take(_ bytes: Int) -> Int { defer { at += (bytes + 7) & ~7 }; return at }
            starts = take((Int(h.count) + 1) * 4)
            parents = take(Int(h.count) * 4)
            times = take(Int(h.count) * 4)
            table = take(Int(h.folders) * MemoryLayout<Folder>.stride)
            foreignEntries = take(Int(h.foreigners) * 4)
            foreignStarts = take((Int(h.foreigners) + 1) * 4)
            flags = take(Int(h.count))
            foreignText = take(Int(h.foreignText))
            text = take(Int(h.text) + Names.slack)
            end = at
        }
    }

    /// Opens a saved index; nil when there is none that is whole.
    init?(_ file: URL) {
        guard let map = Map(file) else { return nil }
        self.init()
        folders = Array(UnsafeBufferPointer(start: map.table, count: map.folders))
        (signature, walked) = (map.header.signature, Date(timeIntervalSinceReferenceDate: map.header.walked))
        self.map = map
        tops = folders.indices.filter { map.parents[Int(folders[$0].entry)] == Self.none }.map(UInt32.init)
    }

    /// Everything that is there now, folder by folder and sorted, to be written as a new file.
    func columns() -> Columns {
        var columns = Columns()
        columns.reserve(count)
        // Folders in the order they are met: a folder always after the one it is in.
        var renumbered = [UInt32](repeating: Self.none, count: folders.count)
        for (old, folder) in folders.enumerated() where parent(folder.entry) == Self.none && flag(folder.entry) & Self.gone == 0 {
            renumbered[old] = columns.root(name(folder.entry), look: folder.look)
        }
        var queue = renumbered.indices.filter { renumbered[$0] != Self.none }, at = 0
        while at < queue.count {
            let old = queue[at], new = renumbered[old]
            at += 1
            var entries = children(of: UInt32(old))
            // The saved ones are sorted already.
            if added[UInt32(old)] != nil { entries = entries.map { ($0, name($0)) }.sorted { $0.1.lexicographicallyPrecedes($1.1) }.map(\.0) }
            columns.open(new)
            for entry in entries {
                let number = number(of: entry)
                let made = columns.add(name(entry), to: new, flags: flag(entry), time: time(entry), look: number.map { folders[Int($0)].look })
                if let number, let made { renumbered[Int(number)] = made; queue.append(Int(number)) }
            }
        }
        return columns
    }

    /// Takes what couldn't be written, to be kept in memory.
    mutating func take(_ columns: Columns) {
        for i in 0..<columns.count { columns.entry(i) { add($0, to: $1, flags: $2 & ~Self.foreign, time: $3) } }
    }

    /// An index being put together in memory, column by column, folder after folder.
    struct Columns {
        private var starts: [UInt32] = [0], parents: [UInt32] = [], times: [UInt32] = [], flags: [UInt8] = [], text: [UInt8] = []
        private(set) var folders: [Folder] = []
        private var foreignEntries: [UInt32] = [], foreignStarts: [UInt32] = [0], foreignText: [UInt8] = []

        var count: Int { parents.count }

        mutating func reserve(_ entries: Int) {
            starts.reserveCapacity(entries + 1); parents.reserveCapacity(entries); times.reserveCapacity(entries); flags.reserveCapacity(entries)
        }

        /// Room for a big disk at once. Memory that isn't touched costs nothing; growing by copying takes twice as much.
        mutating func reserveLots() { reserve(1 << 21); text.reserveCapacity(1 << 26) }

        mutating func root(_ path: [UInt8], look: UInt32) -> UInt32 {
            put(path, to: Names.none, flags: Names.folder, time: 0)
            folders.append(Folder(entry: UInt32(count - 1), first: 0, count: 0, look: look))
            return UInt32(folders.count - 1)
        }

        /// What is added next is in this folder.
        mutating func open(_ folder: UInt32) { folders[Int(folder)].first = UInt32(count) }

        /// Adds an entry to the open folder, in the order of names. Answers a folder's number.
        @discardableResult
        mutating func add(_ name: [UInt8], to folder: UInt32, flags own: UInt8, time: UInt32, look: UInt32?) -> UInt32? {
            name.withUnsafeBufferPointer { add($0, to: folder, flags: own, time: time, look: look) }
        }

        @discardableResult
        mutating func add(_ name: UnsafeBufferPointer<UInt8>, to folder: UInt32, flags own: UInt8, time: UInt32, look: UInt32?) -> UInt32? {
            put(name, to: folder, flags: own, time: time)
            folders[Int(folder)].count += 1
            guard let look else { return nil }
            folders.append(Folder(entry: UInt32(count - 1), first: 0, count: 0, look: look))
            return UInt32(folders.count - 1)
        }

        func entry(_ i: Int, _ use: ([UInt8], UInt32, UInt8, UInt32) -> Void) {
            var name = text[Int(starts[i])..<Int(starts[i + 1]) - 1]
            if flags[i] & Names.foreign != 0, let own = foreignEntries.firstIndex(of: UInt32(i)) {
                name = foreignText[Int(foreignStarts[own])..<Int(foreignStarts[own + 1])]
            }
            use(Array(name), parents[i], flags[i], times[i])
        }

        func look(_ folder: UInt32) -> UInt32 { folders[Int(folder)].look }

        private mutating func put(_ name: some Collection<UInt8>, to folder: UInt32, flags own: UInt8, time: UInt32) {
            if name.allSatisfy({ $0 < 128 }) {
                text.append(contentsOf: name)
                flags.append(own & ~(Names.foreign | Names.opened))
            } else {
                foreignEntries.append(UInt32(count))
                foreignText.append(contentsOf: name)
                foreignStarts.append(UInt32(foreignText.count))
                text.append(contentsOf: String(decoding: name, as: UTF8.self).folded.utf8)
                flags.append(own & ~Names.opened | Names.foreign)
            }
            text.append(0)
            starts.append(UInt32(text.count))
            parents.append(folder)
            times.append(time)
        }

        func write(to file: URL, signature: UInt64, walked: Date) throws {
            // Folders are numbered as they are met and their entries as they are added, so both rise together.
            var header = Map.Header(count: UInt32(count), folders: UInt32(folders.count), foreigners: UInt32(foreignEntries.count),
                                    foreignText: UInt32(foreignText.count), text: UInt32(text.count), signature: signature,
                                    walked: walked.timeIntervalSinceReferenceDate)
            let layout = Layout(header)
            try Safely.write(file) { out in
                var at = MemoryLayout<Map.Header>.size
                try out.write(Data(count: at))
                func put(_ start: Int, _ bytes: UnsafeRawBufferPointer) throws {
                    try pad(to: start)
                    header.sum = files_sum(header.sum, bytes.baseAddress, bytes.count)
                    try out.write(bytes)
                    at += bytes.count
                }
                func pad(to start: Int) throws {
                    guard start > at else { return }
                    let zeros = [UInt8](repeating: 0, count: start - at)
                    zeros.withUnsafeBytes { header.sum = files_sum(header.sum, $0.baseAddress, $0.count) }
                    try zeros.withUnsafeBytes { try out.write($0) }
                    at = start
                }
                try starts.withUnsafeBytes { try put(layout.starts, $0) }
                try parents.withUnsafeBytes { try put(layout.parents, $0) }
                try times.withUnsafeBytes { try put(layout.times, $0) }
                try folders.withUnsafeBytes { try put(layout.table, $0) }
                try foreignEntries.withUnsafeBytes { try put(layout.foreignEntries, $0) }
                try foreignStarts.withUnsafeBytes { try put(layout.foreignStarts, $0) }
                try flags.withUnsafeBytes { try put(layout.flags, $0) }
                try foreignText.withUnsafeBytes { try put(layout.foreignText, $0) }
                try text.withUnsafeBytes { try put(layout.text, $0) }
                try pad(to: layout.end)
                header.own = 0
                header.own = UInt64(withUnsafeBytes(of: header) { files_sum(0, $0.baseAddress, $0.count) })
                try out.seek(0)
                try withUnsafeBytes(of: header) { try out.write($0) }
            }
        }
    }
}

extension Names.Map.Header { static let good: UInt32 = 0x5350_4E35 }  // SPN5
