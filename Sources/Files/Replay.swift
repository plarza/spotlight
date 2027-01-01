import Foundation

extension FilesIndex {
    /// One search for a file that was opened, and where it came; 0: not among the first 64.
    public struct Replayed: Sendable { public let path: String, typed: String, place: Int, weight: Double, hasSlip: Bool, ms: Double }

    /// Each file its owner opened, searched for as it might have been just before, with what was known then: by its first word and
    /// its rarest, a few letters of them or all, two words, its name with its folder's in either order, and with two letters
    /// swapped. `again`: as if it had been opened a day earlier too. This is what `Rank`'s numbers are judged by.
    public func replay(again: Bool = false) -> [Replayed] {
        shared.read { names, habits, offline in
            func words(_ name: String) -> [String] {
                var out: [String] = [], word = "", before: Character?
                for c in name {
                    if let b = before, !word.isEmpty, !c.isLetter && !c.isNumber || b.isNumber != c.isNumber || b.isLowercase && c.isUppercase { out.append(word.folded); word = "" }
                    if c.isLetter || c.isNumber { word.append(c) }
                    before = c
                }
                return out + (word.isEmpty ? [] : [word.folded])
            }
            func stem(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
            var often: [String: Int] = [:]
            for n in 0..<UInt32(names.total) where names.flag(n) & Files.Names.gone == 0 { for word in Set(words((String(decoding: names.name(n), as: UTF8.self) as NSString).deletingPathExtension)) { often[word, default: 0] += 1 } }
            let all = habits.all.filter { names.entry($0.key) != nil }.sorted { $0.value < $1.value }
            // "Screenshot 1" and "Screenshot 2" are one case: what differs is no word.
            func family(_ path: String) -> String { String(stem(path).lowercased().map { $0.isLetter ? $0 : "#" }) }
            let families = Dictionary(grouping: all, by: { family($0.key) }).mapValues(\.count)
            var out: [Replayed] = []
            for (path, minute) in all where path.firstRange(of: /[0-9a-f]{8}-[0-9a-f]{4}-/) == nil {
                let name = stem(path), own = words(name).filter { $0.count > 1 }, said = own.filter { !($0.first!.isNumber) }
                var typed: [String] = []
                if let first = said.first, let rare = said.min(by: { (often[$0] ?? 0, -$0.count) < (often[$1] ?? 0, -$1.count) }) {
                    for word in [first, rare] { for length in [3, 4, 6] { typed.append(String(word.prefix(length))) } }
                    if own.count > 1 { typed.append(first + " " + own[1].prefix(3)); if first != rare { typed.append(own[0] + " " + rare) } }
                    if let folder = words(((path as NSString).deletingLastPathComponent as NSString).lastPathComponent).first(where: { $0.count > 2 }) { typed += [folder + " " + rare.prefix(4), rare + " " + folder] }
                    typed.append(name.count < 32 ? name.folded : own.prefix(3).joined(separator: " "))
                    if rare.count > 5 { var slip = Array(rare); slip.swapAt(2, 3); typed.append(String(slip)) }
                } else if !own.isEmpty { typed.append(name.folded) }
                var had: Set<String> = [], known = Habits(), copy = names
                typed = typed.filter { $0.count > 2 && had.insert($0).inserted }
                for (other, at) in all where at + 60 < minute { _ = known.opened(other, Int64(at) * 60) }
                if again { _ = known.opened(path, Int64(minute) * 60 - 86400) }
                known.learn(&copy, far: [])
                for text in typed {
                    let from = DispatchTime.now().uptimeNanoseconds
                    let found = copy.search(text, limit: 64, strong: false, slips: true, habits: known, offline: offline, now: Date(timeIntervalSince1970: Double(minute) * 60)) { false }
                    let ms = Double(DispatchTime.now().uptimeNanoseconds - from) / 1e6
                    let low = path.folded
                    out.append(Replayed(path: path, typed: text, place: (found.firstIndex { copy.path($0.entry) == path } ?? -1) + 1, weight: 1 / Double(typed.count) / Double(families[family(path)]!),
                                        hasSlip: !text.split(separator: " ").allSatisfy { low.contains($0) }, ms: ms))
                }
            }
            return out
        }
    }
}
