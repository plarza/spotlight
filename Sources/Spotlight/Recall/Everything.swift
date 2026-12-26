import AppKit
import AzaSystem
import Carbon.HIToolbox

/// One search through everything there is: documents, clips, Rewind and what was dictated. By what it's about and by the very
/// words, on one scale, so a code is found as surely as an idea.
enum Everything {
    /// `near`: how alike in meaning, 0 to 1. Unrelated things lie under 0.4 (`Tests/recall.tsv`).
    private struct Match { let source: Recall.Source, key: String; var part = "", near: Double? = nil, exact = 0.0, date: Date? = nil, make: () -> Item? }
    static let sure = 0.42

    /// `sure`: only what is certainly meant, for a list with other things in it.
    static func find(_ query: String, in wanted: Set<Recall.Source> = Set(Recall.Source.allCases), limit: Int = 48, sure: Bool = false, but known: Set<String> = []) async -> [Item] {
        let words = Self.words(query)
        guard !words.isEmpty else { return [] }
        let wanted = wanted.filter { source in switch source { case .file, .picture: Pref.files.value; case .code: Pref.files.value && !sure; case .clip, .shot: Pref.clipboard.value; case .rewind: Pref.rewind.value; case .said: Pref.dictation.value } }
        let hasFiles = !wanted.isDisjoint(with: [.file, .code, .picture]) && FileIndex.shared.isSearchable
        async let nearby = Pref.recall.value ? Recall.shared.find(query, in: Set(wanted)) : []
        async let lines = hasFiles ? FileIndex.shared.findText(query, limit: 16) : []
        async let names = hasFiles ? FileIndex.shared.find(query, limit: 8, strong: true) : []
        async let copied = wanted.contains(.clip) ? ClipboardHistory.shared.search(query) : []
        async let seen = wanted.contains(.rewind) ? Rewind.shared.said(query, limit: 24) : []
        var found: [String: Match] = [:]
        func id(_ source: Recall.Source, _ key: String) -> String { "\(source.rawValue):" + key }
        for one in await nearby { found[id(one.source, one.key)] = Match(source: one.source, key: one.key, part: one.part, near: one.near) { nil } }

        let clips = Dictionary(ClipboardHistory.shared.all.map { ($0.id.uuidString, $0) }) { a, _ in a }, said = Dictionary(Transcripts.shared.all.map { ($0.id.uuidString, $0) }) { a, _ in a }
        func add(_ source: Recall.Source, _ key: String, _ text: String, _ make: (() -> Item?)? = nil, date: Date? = nil) {
            var one = found[id(source, key)] ?? Match(source: source, key: key) { nil }
            if one.part.isEmpty { one.part = text }
            one.exact = max(one.exact, Self.exact(words, query, text)); one.date = one.date ?? date
            if let make { one.make = make }
            found[id(source, key)] = one
        }
        // Found by name it is the same thing as found by meaning.
        func kind(_ path: String) -> Recall.Source { FileIndex.source(path) ?? .file }
        for hit in await names where !hit.path.hasSuffix(".app") && wanted.contains(kind(hit.path)) { add(kind(hit.path), hit.path, (hit.path as NSString).lastPathComponent, date: hit.modified) }
        for line in await lines where wanted.contains(kind(line.path)) { add(kind(line.path), line.path, line.line, { Items.line(line, typed: query) }, date: line.modified) }
        for clip in await copied.prefix(32) { add(clip.kind == .image ? .shot : .clip, clip.id.uuidString, String((clip.text ?? clip.recognized ?? clip.title).prefix(4096)), date: clip.date) }
        if wanted.contains(.said) { for one in Transcripts.shared.all where one.text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil { add(.said, one.id.uuidString, one.text, date: one.date) } }
        var visits: [String: Visit] = [:]
        for visit in await seen { visits["\(visit.id)"] = visit; add(.rewind, "\(visit.id)", visit.title + " " + query, date: visit.end) }
        let unknown = found.values.filter { $0.source == .rewind && visits[$0.key] == nil }.compactMap { Int64($0.key) }
        for visit in await Rewind.shared.visits(unknown) { visits["\(visit.id)"] = visit }
        guard !Task.isCancelled else { return [] }

        // Words that stand in what was found by meaning count as well.
        var ranked = found.values.map { one -> (Double, Match) in
            var one = one
            let title = switch one.source { case .file, .code, .picture: (one.key as NSString).lastPathComponent; case .rewind: visits[one.key]?.title ?? ""; default: "" }
            one.exact = max(one.exact, Self.exact(words, query, title + " " + one.part))
            one.date = one.date ?? visits[one.key]?.end ?? clips[one.key]?.date ?? said[one.key]?.date
            let age = one.date.map { max(0, -$0.timeIntervalSinceNow) / 86400 } ?? 365
            return ((one.near ?? 0.3) + 0.16 * one.exact + 0.03 * exp(-age / 32), one)
        }
        if sure { ranked = ranked.filter { ($0.1.near ?? 0) >= Self.sure || $0.1.exact >= 1 && words.count > 1 } }
        ranked.sort { $0.0 > $1.0 }
        // A page visited ten times is one page.
        var pages: Set<String> = [], out: [Item] = []
        for (_, one) in ranked where out.count < limit {
            var item: Item?
            switch one.source {
            case .file, .code, .picture:
                guard !known.contains(one.key), one.make() != nil || FileManager.default.fileExists(atPath: one.key) else { continue }
                item = one.make() ?? Items.file(one.key, modified: one.date)
                if !one.part.isEmpty, item?.rich == nil, one.near != nil, one.source != .picture { item?.rich = FoundRow(path: one.key, line: one.part.split(whereSeparator: \.isNewline).joined(separator: " "), typed: query) }
                if one.near != nil, one.source != .picture { item?.preview = .text(one.part + (one.part.count >= 400 ? "…" : "")); item?.subtitle = [(one.key as NSString).deletingLastPathComponent.abbreviatingTilde, one.date.map { Items.when($0) }].compactMap(\.self).joined(separator: " · ") }
            case .clip, .shot: item = clips[one.key].map(Items.clip)
            case .said: item = said[one.key].map(TranscriptsScreen.item)
            case .rewind:
                guard let visit = visits[one.key], pages.insert(visit.app + visit.title).inserted else { continue }
                item = RewindScreen.item(visit, query)
            }
            if let item { out.append(item) }
        }
        return out
    }

    private static let small: Set<String> = ["the", "and", "for", "was", "were", "are", "did", "does", "how", "what", "when", "where", "who", "why", "that", "this", "with", "from", "have", "has", "had", "much", "many", "you", "about", "is", "in", "on", "at", "to", "of", "my", "me", "it", "do", "be", "an", "or", "so", "by", "as", "if", "we", "us", "he", "she", "a", "i"]
    static func words(_ query: String) -> [String] {
        let all = query.folded.split { !$0.isLetter && !$0.isNumber }.map(String.init), some = all.filter { !small.contains($0) }
        return some.isEmpty ? all : some
    }
    /// How much of what was typed stands there, the long words counting for more; all of it together, a little over 1.
    private static func exact(_ words: [String], _ query: String, _ text: String) -> Double {
        let text = text.folded
        let there = words.reduce(0.0) { $0 + (text.range(of: $1).map { at in at.lowerBound == text.startIndex || !text[text.index(before: at.lowerBound)].isLetter } == true ? Double($1.count) : 0) }
        return there / max(1, words.reduce(0.0) { $0 + Double($1.count) }) + (words.count > 1 && text.contains(query.folded) ? 0.5 : 0)
    }
}

/// Everything in one list, with what was found beside it.
final class EverythingScreen: Screen {
    let title = "Search everything", placeholder = "Describe what you’re looking for", symbol = "sparkle.magnifyingglass", layout = ScreenLayout.split
    let filters = ["All", "Documents", "Images", "Code", "Clipboard", "Rewind", "Dictation"]
    let initialQuery: String
    private static let sources: [String: Set<Recall.Source>] = ["Documents": [.file], "Images": [.picture, .shot], "Code": [.code], "Clipboard": [.clip, .shot], "Rewind": [.rewind], "Dictation": [.said]]
    private var found: (query: String, filter: String?, items: [Item])?
    private var shown: [ResultSection] = []

    init(query: String = "") { initialQuery = query; Task { _ = await Embedder.shared.load(); await Embedder.shared.rest() } }

    func results(for query: String, filter: String?) -> [ResultSection] {
        let typed = query.trimmed, model = Embedder.model, state = SpeechModels.shared[model]
        var notes: [Item] = []
        if Pref.recall.value, state != .there { notes.append(Items.meaningModel()) }
        let top = notes.isEmpty ? [] : [ResultSection(title: nil, items: notes)]
        guard !typed.isEmpty else { return top + [ResultSection(title: nil, items: [Items.note("Try “the lemon recipe”", symbol: symbol)])] }
        guard let found, found.query == typed, found.filter == filter else { return shown.isEmpty ? [Items.searching] : shown }
        shown = top + [ResultSection(title: top.isEmpty ? nil : "Results", items: found.items.isEmpty ? [Items.note("No results", symbol: symbol)] : found.items)]
        return shown
    }

    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
        let typed = query.trimmed
        guard !typed.isEmpty else { return nil }
        let items = await Everything.find(typed, in: filter.flatMap { Self.sources[$0] } ?? Set(Recall.Source.allCases))
        guard !Task.isCancelled else { return nil }
        found = (typed, filter, items)
        return results(for: query, filter: filter)
    }
}

extension Items {
    /// The model that reads meaning, to download.
    static func meaningModel() -> Item {
        let model = Embedder.model, store = SpeechModels.shared
        var action = LauncherAction("Download", symbol: "arrow.down.circle") { store.fetch(model); return .refresh }, note = "\(model.name) · \((model.size + Embedder.sight.size).formatted(.byteCount(style: .file)))"
        switch store[model] {
        case .coming(let part): action = LauncherAction("Cancel download", symbol: "xmark") { store.cancel(model); return .refresh }; note = "Downloading · " + part.formatted(.percent.precision(.fractionLength(0)))
        case .checking: note = "Checking…"
        case .failed(let why): note = why
        default: break
        }
        return Item(id: "recall:model", title: "Download the model that searches by meaning", subtitle: note, icon: .tile("sparkle.magnifyingglass", .systemPurple), actions: [action], learns: false, preview: .text("Without it, only the exact words are found."))
    }
}
