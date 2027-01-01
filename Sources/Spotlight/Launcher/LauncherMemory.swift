import Foundation
import Observation

/// What the launcher keeps about your choices: what you open and what you
/// typed to find it, aliases, favorites and hidden entries. Stays on the Mac,
/// in Spotlight's folder.
@Observable final class LauncherMemory {
    static let shared = LauncherMemory()
    static let file = "launcher.json"

    nonisolated struct Usage: Codable, Sendable {
        var count = 0
        var last = Date.distantPast
        /// What was typed when it was picked, by how often.
        var words: [String: Int] = [:]
    }

    nonisolated struct State: Codable, Sendable {
        var usage: [String: Usage] = [:]
        var aliases: [String: String] = [:]
        var favorites: [String] = []
        var hidden: [String] = []
    }

    private(set) var state: State
    @ObservationIgnored private var saving: Task<Void, Never>?

    private init() {
        state = Store.load(State.self, from: Self.file) ?? State()
    }

    func replace(with state: State) {
        self.state = state
        Store.save(state, to: Self.file)
    }

    /// Saved once things go quiet for a second.
    private func changed() {
        saving?.cancel()
        saving = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(1))) != nil, let self else { return }
            Store.save(self.state, to: Self.file)
        }
    }

    // MARK: Learning

    /// Remembers that `id` was opened after typing `query`. The query and
    /// its shorter beginnings all learn the choice, so "wha" teaches "w" and
    /// "wh" too.
    func used(_ id: String, query: String) {
        var usage = state.usage[id] ?? Usage()
        usage.count += 1
        usage.last = Date()
        let typed = query.trimmed.folded
        if !typed.isEmpty, typed.count <= 24 {
            for length in 1...typed.count {
                usage.words[String(typed.prefix(length)), default: 0] += 1
            }
        }
        state.usage[id] = usage
        // Keep it bounded: the least used, least recent go first.
        if state.usage.count > 2000 {
            let keep = state.usage.sorted { boost($0.value) > boost($1.value) }.prefix(1500)
            state.usage = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        changed()
    }

    /// How much an entry's history lifts it, for what was typed, trimmed and
    /// folded (0 to about 1).
    func boost(_ id: String, typed: String) -> Double {
        guard let usage = state.usage[id] else { return 0 }
        var value = boost(usage)
        if !typed.isEmpty, let times = usage.words[typed] {
            // Picked for exactly this search before: the strongest signal.
            value += min(1, 0.35 + 0.15 * Double(times))
        }
        return value
    }

    /// Frequency, faded by how long ago it was last used.
    private func boost(_ usage: Usage) -> Double {
        let days = max(0, -usage.last.timeIntervalSinceNow / 86400)
        let recency = pow(0.5, days / 14)
        return min(1, log2(1 + Double(usage.count)) / 6) * (0.4 + 0.6 * recency)
    }

    /// What was picked for exactly this search before, of one kind, without the kind.
    func picked(_ typed: String, kind: String) -> [String] { state.usage.compactMap { $0.value.words[typed] != nil && $0.key.hasPrefix(kind) ? String($0.key.dropFirst(kind.count)) : nil } }

    func hasLearned(_ id: String) -> Bool { state.usage[id] != nil }

    func forget(_ id: String) {
        state.usage[id] = nil
        changed()
    }

    func forgetAll() {
        state.usage = [:]
        changed()
    }

    /// The most used entries, most first.
    func mostUsed(_ limit: Int) -> [String] {
        state.usage.sorted { boost($0.value) > boost($1.value) }.prefix(limit).map(\.key)
    }

    // MARK: Aliases, favorites, hidden

    func alias(_ id: String) -> String? { state.aliases[id] }

    func setAlias(_ alias: String?, for id: String) {
        let value = alias?.trimmed
        state.aliases[id] = (value?.isEmpty ?? true) ? nil : value
        changed()
    }

    func isFavorite(_ id: String) -> Bool { state.favorites.contains(id) }

    func toggleFavorite(_ id: String) {
        if let index = state.favorites.firstIndex(of: id) {
            state.favorites.remove(at: index)
        } else {
            state.favorites.append(id)
        }
        changed()
    }

    func moveFavorite(_ id: String, by offset: Int) {
        guard let index = state.favorites.firstIndex(of: id) else { return }
        let target = min(max(index + offset, 0), state.favorites.count - 1)
        state.favorites.remove(at: index)
        state.favorites.insert(id, at: target)
        changed()
    }

    func isHidden(_ id: String) -> Bool { state.hidden.contains(id) }

    func setHidden(_ hidden: Bool, _ id: String) {
        state.hidden.removeAll { $0 == id }
        if hidden { state.hidden.append(id) }
        changed()
    }
}
