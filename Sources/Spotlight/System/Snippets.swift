import AppKit
import AzaSystem
import Carbon.HIToolbox
import SwiftUI
import Synchronization

nonisolated struct Snippet: Codable, Identifiable, Sendable, Equatable {
    var id = UUID()
    var name = ""
    /// Typed anywhere it turns into the text; empty: only found in the launcher.
    var keyword = ""
    var text = ""

    /// The text as it goes in, and how far from its end the cursor belongs.
    func filled(clipboard: String?) -> (text: String, back: Int) {
        var out = text.replacingOccurrences(of: "{date}", with: Date.now.formatted(date: .long, time: .omitted))
            .replacingOccurrences(of: "{time}", with: Date.now.formatted(date: .omitted, time: .shortened))
            .replacingOccurrences(of: "{clipboard}", with: clipboard ?? "")
        guard let cursor = out.range(of: "{cursor}") else { return (out, 0) }
        let back = out.distance(from: cursor.upperBound, to: out.endIndex)
        out.removeSubrange(cursor)
        return (out, back)
    }
}

/// Short names that turn into text as they are typed, in any app. The last few letters typed are kept in memory for that
/// and nowhere else; macOS itself keeps passwords from ever getting here.
@Observable final class Snippets: Feature {
    static let shared = Snippets()
    let setting = Pref.snippets
    private(set) var all: [Snippet] = Store.load([Snippet].self, from: "snippets.json") ?? []

    @ObservationIgnored private var tap: EventTap?
    @ObservationIgnored private var clicks: Any?
    @ObservationIgnored private var front: NSObjectProtocol?
    /// What the input thread reads.
    private nonisolated struct Typed { var recent = "", keywords: [String] = [] }
    @ObservationIgnored private nonisolated let typed = Mutex(Typed())

    func start() {
        share()
        tap = EventTap([.keyDown], listenOnly: true, thread: "snippets") { [weak self] _, event in self?.heard(event); return event }
        clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.typed.withLock { $0.recent = "" } }
        front = NSWorkspace.shared.notificationCenter.observe(NSWorkspace.didActivateApplicationNotification) { [weak self] _ in self?.typed.withLock { $0.recent = "" } }
    }

    func stop() {
        tap = nil
        if let clicks { NSEvent.removeMonitor(clicks) }
        if let front { NSWorkspace.shared.notificationCenter.removeObserver(front) }
        (clicks, front) = (nil, nil)
        typed.withLock { $0 = Typed() }
    }

    func save(_ snippet: Snippet) {
        if let at = all.firstIndex(where: { $0.id == snippet.id }) { all[at] = snippet } else { all.append(snippet) }
        all.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        Store.save(all, to: "snippets.json"); share()
    }
    func remove(_ snippet: Snippet) { all.removeAll { $0.id == snippet.id }; Store.save(all, to: "snippets.json"); share() }

    // The longest first: of ";a" and ";addr" the second is meant once it is all there.
    private func share() { let words = all.map(\.keyword).filter { !$0.isEmpty }.sorted { $0.count > $1.count }; typed.withLock { $0.keywords = words } }

    private nonisolated func heard(_ event: CGEvent) {
        guard event.getIntegerValueField(.eventSourceUserData) != Typing.mark else { return }
        let key = Int(event.getIntegerValueField(.keyboardEventKeycode)), flags = event.flags
        var length = 0, units = [UniChar](repeating: 0, count: 8)
        event.keyboardGetUnicodeString(maxStringLength: 8, actualStringLength: &length, unicodeString: &units)
        let text = String(utf16CodeUnits: units, count: length)
        let found = typed.withLock { typed -> String? in
            guard !typed.keywords.isEmpty else { return nil }
            if key == kVK_Delete, flags.isDisjoint(with: [.maskCommand, .maskAlternate]) { _ = typed.recent.popLast(); return nil }
            // A shortcut, an arrow, a line's end: what comes next isn't written after what came before.
            guard flags.isDisjoint(with: [.maskCommand, .maskControl]), let first = text.unicodeScalars.first, first.value >= 32, !(0xF700...0xF8FF).contains(first.value) else {
                typed.recent = ""; return nil
            }
            typed.recent = String((typed.recent + text).suffix(64))
            guard let word = typed.keywords.first(where: { typed.recent.hasSuffix($0) }) else { return nil }
            // One that starts like a word is one only at the start of a word: "ty" isn't in "party".
            if word.first!.isLetter || word.first!.isNumber, let before = typed.recent.dropLast(word.count).last, before.isLetter || before.isNumber { return nil }
            typed.recent = ""
            return word
        }
        guard let found else { return }
        Task { @MainActor in Snippets.shared.expand(found) }
    }

    private func expand(_ keyword: String) {
        // In the launcher it is a search.
        guard !Launcher.shared.isVisible, let snippet = all.first(where: { $0.keyword == keyword }) else { return }
        Typing.press(kVK_Delete, times: keyword.count)
        put(snippet)
    }

    func put(_ snippet: Snippet) {
        let (text, back) = snippet.filled(clipboard: Paste.board.string(forType: .string))
        Typing.insert(text)
        guard back > 0 else { return }
        Task { try? await Task.sleep(for: .milliseconds(128)); Typing.press(kVK_LeftArrow, times: back) }
    }

    static let commands: [Command] = [
        Command(id: "snippets.open", title: "Snippets", group: "Launcher", symbol: "text.quote", keywords: ["text", "expand", "template", "abbreviation"], setting: Pref.snippets,
                needsAccessibility: false, run: { Launcher.shared.open(SnippetsScreen()) }),
        Command(id: "snippets.new", title: "New snippet", group: "Launcher", symbol: "text.badge.plus", keywords: ["add snippet", "create snippet"], setting: Pref.snippets,
                needsAccessibility: false, run: { Launcher.shared.open(SnippetScreen()) }),
    ]

    static func item(_ snippet: Snippet) -> Item {
        var item = Item(id: "snippet:" + snippet.id.uuidString, title: snippet.name, subtitle: snippet.keyword.isEmpty ? "Snippet" : snippet.keyword, icon: .tile("text.quote", .systemPink), actions: [
            LauncherAction("Paste", symbol: "doc.on.clipboard") {
                Launcher.shared.close()
                Task { try? await Task.sleep(for: .milliseconds(64)); shared.put(snippet) }
                return .stay
            },
            LauncherAction("Copy", symbol: "doc.on.doc", key: .command(kVK_Return)) { Paste.copy(snippet.filled(clipboard: Paste.board.string(forType: .string)).text); return .close },
            LauncherAction("Edit…", symbol: "pencil", key: .command(kVK_ANSI_E)) { .push(SnippetScreen(snippet)) },
            LauncherAction("New snippet…", symbol: "plus", key: .command(kVK_ANSI_N)) { .push(SnippetScreen()) },
            LauncherAction("Delete", symbol: "trash", key: .command(kVK_Delete), destructive: true) { shared.remove(snippet); return .refresh },
        ], learns: false, preview: .text(snippet.text))
        item.drag = .text(snippet.text)
        return item
    }
}

final class SnippetsScreen: Screen {
    let title = "Snippets"
    let symbol = "text.quote"
    let layout = ScreenLayout.split

    func results(for query: String, filter: String?) -> [ResultSection] {
        let typed = Fuzzy.Query(query), all = Snippets.shared.all
        let found = typed.isEmpty ? all : all.map { ($0, max(Fuzzy.score(typed, Fuzzy.Name($0.name)), Fuzzy.score(typed, Fuzzy.Name($0.keyword)), $0.text.localizedCaseInsensitiveContains(query) ? 0.5 : 0)) }
            .filter { $0.1 > 0.3 }.sorted { $0.1 > $1.1 }.map(\.0)
        let new = Item(id: "snippet:new", title: query.trimmed.isEmpty ? "New snippet…" : "New snippet “\(query.trimmed)”…", icon: .symbol("plus"),
                       actions: [LauncherAction("New snippet…", symbol: "plus") { .push(SnippetScreen(Snippet(name: query.trimmed))) }], learns: false)
        return [ResultSection(title: nil, items: found.map(Snippets.item) + [new])]
    }
}

/// One snippet: its name in the field, its short name and text under it. ⌘↩ keeps it.
@Observable final class SnippetScreen: Screen {
    let title = "Snippet"
    let placeholder = "Name"
    let symbol = "text.quote"
    let layout = ScreenLayout.editor
    let isInput = true
    let initialQuery: String
    var draft: Snippet

    init(_ snippet: Snippet = Snippet()) { draft = snippet; initialQuery = snippet.name }

    func results(for query: String, filter: String?) -> [ResultSection] { [] }

    /// What is wrong with it, or nothing and it is kept.
    func save(name: String) -> String? {
        draft.name = name.trimmed; draft.keyword = draft.keyword.trimmed
        if draft.text.isEmpty { return "It has no text yet" }
        if draft.name.isEmpty { draft.name = String(draft.text.split(separator: "\n").first?.prefix(32) ?? "Snippet") }
        if !draft.keyword.isEmpty, let other = Snippets.shared.all.first(where: { $0.keyword == draft.keyword && $0.id != draft.id }) { return "“\(draft.keyword)” is “\(other.name)” already" }
        Snippets.shared.save(draft)
        return nil
    }
}

struct SnippetEditor: View {
    var model: LauncherModel
    @Bindable var screen: SnippetScreen
    @State private var wrong: String?
    @FocusState private var focus: Field?
    private enum Field { case keyword, text }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Short name").type(.note).foregroundStyle(.primary.opacity(0.7))
                TextField("", text: $screen.draft.keyword, prompt: Text(";addr")).textFieldStyle(.plain).font(.system(size: 13, design: .monospaced)).focused($focus, equals: .keyword)  // aza: what is typed letter for letter
                    .padding(.horizontal, 8).frame(width: 160, height: 28).background(RoundedRectangle(cornerRadius: Corner.small, style: .continuous).fill(.primary.opacity(0.06)))
                Text("Typed anywhere, it becomes the text").type(.note).foregroundStyle(.primary.opacity(0.55))
            }
            TextEditor(text: $screen.draft.text).type(.body).scrollContentBackground(.hidden).focused($focus, equals: .text)
                .padding(8).background(RoundedRectangle(cornerRadius: Corner.medium, style: .continuous).fill(.primary.opacity(0.06)))
            HStack {
                Text(wrong ?? "{date}, {time} and {clipboard} are filled in; {cursor} is where the cursor ends up").type(.note).foregroundStyle(wrong == nil ? Color.primary.opacity(0.55) : .bad)
                Spacer()
                Button { save() } label: { Text("Save  ⌘↩").type(.note).padding(.horizontal, 10).frame(height: 26).background(Capsule().fill(.primary.opacity(0.12))).contentShape(Capsule()) }
                    .buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(16)
        .onAppear { if screen.draft.text.isEmpty == false { focus = .text } }
        .onChange(of: screen.draft) { wrong = nil }
    }

    private func save() {
        wrong = screen.save(name: model.query)
        if wrong == nil { model.pop() }
    }
}
