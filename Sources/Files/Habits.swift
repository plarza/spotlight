import CFiles
import Foundation

/// What its owner opens: when each file was last opened, as macOS notes it beside the file whichever app it was opened
/// from, and what that says of the others: of its kind, and of the same project.
struct Habits {
    /// Kept from one launch to the next, in minutes since 1970.
    private struct Kept: Codable { var opened: [String: UInt32] = [:]; var since: Int64 = 0 }
    private var kept = Kept()
    /// What was touched before this has been asked already.
    var since: Int64 { kept.since }
    private(set) var changed = false
    var all: [String: UInt32] { kept.opened }

    // Worked out from those, for the names as they are now.
    /// What speaks for each folder's files, by its number.
    private(set) var folders: [Float] = []
    /// What speaks for a kind of file, by its ending; for one never opened; for a folder; and the most there is.
    private(set) var kinds: [UInt64: Float] = [:], other: Float = 0, folder: Float = 0, most: Float = 0
    /// When the files opened were, by their entry.
    private(set) var entries: [UInt32: UInt32] = [:]

    init() {}
    init(_ file: URL) { if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Kept.self, from: data) { self.kept = kept } }

    mutating func save(_ file: URL) {
        guard changed else { return }
        // The last few thousand say it all.
        if kept.opened.count > 1 << 13 { kept.opened = Dictionary(uniqueKeysWithValues: kept.opened.sorted { $0.value > $1.value }.prefix(1 << 12).map { ($0.key, $0.value) }) }
        guard let data = try? JSONEncoder().encode(kept), (try? Safely.write(file) { try $0.write(data) }) != nil else { return }
        changed = false
    }

    /// Everything touched before `time` has been asked.
    mutating func asked(until time: Int64) { if time > kept.since { kept.since = time; changed = true } }

    /// True if it says something new.
    mutating func opened(_ path: String, _ seconds: Int64) -> Bool {
        let minute = UInt32(clamping: seconds / 60)
        guard seconds > 0, kept.opened[path] ?? 0 < minute else { return false }
        kept.opened[path] = minute; changed = true
        return true
    }

    /// Works out what the files opened say of all. A few milliseconds for a hundred thousand names.
    mutating func learn(_ names: inout Names, far: [String]) {
        let count = names.folders.count
        // A project: the second folder down from the one searched, and all below it; what lies above that is on its own.
        var project = [UInt32](0..<UInt32(count)), level = [UInt8](repeating: 0, count: count), isFar = [Bool](repeating: false, count: count)
        let away = Set(far.compactMap { names.entry($0.hasSuffix("/") ? String($0.dropLast()) : $0) })
        for n in 0..<count {
            let entry = names.folders[n].entry, up = names.parent(entry)
            isFar[n] = away.contains(entry) || up != Names.none && isFar[Int(up)]
            guard up != Names.none else { continue }
            level[n] = min(3, level[Int(up)] + 1)
            if level[n] > 2 { project[n] = project[Int(up)] }
        }
        var size = [Float](repeating: 0, count: count), had = size, there: [UInt64: Float] = [:], used: [UInt64: Float] = [:]
        for n in 0..<UInt32(names.total) where names.flag(n) & Names.gone == 0 {
            let parent = names.parent(n)
            guard parent != Names.none, !isFar[Int(parent)] else { continue }
            size[Int(project[Int(parent)])] += 1
            if names.flag(n) & Names.folder == 0 { there[names.ending(n), default: 0] += 1 }
        }
        entries = [:]
        for (path, minute) in kept.opened {
            guard let entry = names.entry(path), names.parent(entry) != Names.none else { continue }
            entries[entry] = minute
            names.note(opened: entry)
            used[names.ending(entry), default: 0] += 1
            had[Int(project[Int(names.parent(entry))])] += 1
        }
        folders = (0..<count).map { n in
            let own = Int(project[n])
            return Rank.place(names.folders[n].look) + logf(1 + had[own]) * Rank.habit + logf(max(1, size[own])) * Rank.crowd + (isFar[n] ? Rank.far : 0)
        }
        func weight(_ used: Float, _ there: Float) -> Float { logf((used + 0.25) / (there + 32)) * Rank.kind }
        kinds = there.reduce(into: [:]) { $0[$1.key] = weight(used[$1.key] ?? 0, $1.value) }
        other = weight(0, 0)
        // Nobody notes when a folder is opened: as good as a kind of file that often is.
        folder = other + 2 * Rank.kind
        most = max(folder, kinds.values.max() ?? other)
    }
}
