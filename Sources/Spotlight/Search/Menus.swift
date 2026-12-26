import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Every menu command of the app in front, found by typing and pressed as if by hand. They are read as the launcher opens,
/// off the main thread, so they are there before the first word is.
@Observable final class Menus {
    static let shared = Menus()

    nonisolated struct Entry: Sendable {
        let title: String
        /// The menus it is in: File, Export.
        let path: [String]
        let shortcut: String
        let element: AXUIElement
        let name: Fuzzy.Name, whole: Fuzzy.Name
        /// What its title, and the way to it, mean.
        let means: [Meaning.Vector]
    }

    /// What people say, and what menus call it.
    private nonisolated struct Said: Sendable { let phrases: [Meaning.Vector], names: [String] }
    private nonisolated static let said: [Said] = {
        guard let url = Bundle.main.url(forResource: "menu-said", withExtension: "txt"), let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").filter { !$0.hasPrefix("#") }.compactMap { line in
            let halves = line.components(separatedBy: ": ")
            return halves.count == 2 ? Said(phrases: halves[0].components(separatedBy: ", ").compactMap { Meaning.shared.vector($0) }, names: halves[1].components(separatedBy: ", ")) : nil
        }
    }()

    struct App { let pid: pid_t, name: String, path: String }

    private(set) var app: App?
    private(set) var entries: [Entry] = []
    @ObservationIgnored private var known: [pid_t: [Entry]] = [:]
    @ObservationIgnored private var reading: Task<Void, Never>?

    /// The app in front as the launcher opens. What it had last time is there at once; what it has now, a moment later.
    func opening() {
        reading?.cancel()
        guard Pref.menus.value, Permissions.shared.accessibility, let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { (app, entries) = (nil, []); return }
        let pid = front.processIdentifier
        app = App(pid: pid, name: front.localizedName ?? "App", path: front.bundleURL?.path ?? "")
        entries = known[pid] ?? []
        reading = Task {
            let found = await Self.read(pid)
            guard !Task.isCancelled, app?.pid == pid else { return }
            known = known.filter { NSRunningApplication(processIdentifier: $0.key) != nil }
            known[pid] = found
            entries = found
        }
    }

    /// For a check: a running app's, by its identifier.
    func look(at id: String) async -> Int {
        guard let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return 0 }
        app = App(pid: running.processIdentifier, name: running.localizedName ?? id, path: running.bundleURL?.path ?? "")
        entries = await Self.read(running.processIdentifier)
        return entries.count
    }

    private nonisolated static let wanted: [String] = [kAXTitleAttribute, kAXEnabledAttribute, kAXChildrenAttribute, kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute,
                                             kAXMenuItemCmdVirtualKeyAttribute]

    /// All of an element's attributes in one question: a menu bar is some four hundred elements, and each question is a trip to the app.
    private nonisolated static func ask(_ element: AXUIElement) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, wanted as CFArray, AXCopyMultipleAttributeOptions(), &values) == .success else { return nil }
        return values as? [AnyObject]
    }

    @concurrent private nonisolated static func read(_ pid: pid_t) async -> [Entry] {
        guard let bar = AXUIElement.application(pid).element(kAXMenuBarAttribute) else { return [] }
        var found: [Entry] = []
        // A menu made as it is opened may go on for ever: enough is enough.
        let deadline = ContinuousClock.now + .seconds(1)
        func look(_ element: AXUIElement, _ path: [String], _ depth: Int) {
            guard depth < 6, found.count < 4096, !Task.isCancelled, ContinuousClock.now < deadline, let values = ask(element), values.count == 6 else { return }
            let title = (values[0] as? String ?? "").trimmed, children = values[2] as? [AXUIElement] ?? []
            if children.isEmpty {
                guard !title.isEmpty, path.count > 0, values[1] as? Bool ?? true else { return }
                let keys = shortcut(values[3] as? String, values[4] as? Int, values[5] as? Int)
                found.append(Entry(title: title, path: path, shortcut: keys, element: element, name: Fuzzy.Name(title), whole: Fuzzy.Name((path + [title]).joined(separator: " ")),
                                   means: [title, (path + [title]).joined(separator: " ")].compactMap { Meaning.shared.vector($0) }))
                return
            }
            // A menu between an item and its entries has no name of its own.
            for child in children { look(child, title.isEmpty ? path : path + [title], depth + 1) }
        }
        // The first is the Apple menu, the same everywhere.
        for menu in (bar.value(kAXChildrenAttribute) as [AXUIElement]? ?? []).dropFirst() { look(menu, [], 0) }
        return found
    }

    private nonisolated static func shortcut(_ letter: String?, _ flags: Int?, _ key: Int?) -> String {
        guard let letter = letter?.nonEmpty.flatMap({ $0.first?.isWhitespace == true || $0.unicodeScalars.first!.value < 32 ? nil : $0 }) ?? key.flatMap({ names[$0] }) else { return "" }
        let flags = flags ?? 0
        // As Carbon counts them: 8 is "no command key".
        return (flags & 4 != 0 ? "⌃" : "") + (flags & 2 != 0 ? "⌥" : "") + (flags & 1 != 0 ? "⇧" : "") + (flags & 8 == 0 ? "⌘" : "") + letter
    }
    private nonisolated static let names: [Int: String] = [kVK_Return: "↩", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                                                           kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Tab: "⇥", kVK_Space: "Space", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_Home: "↖", kVK_End: "↘"]

    // MARK: Finding

    /// The commands that match, best first: by name, then by meaning, so "make text bigger" finds Zoom In.
    func find(_ text: String, limit: Int) -> [Item] {
        let query = Fuzzy.Query(text)
        guard !query.isEmpty, let app else { return [] }
        let words = text.folded.split(separator: " ").map { Fuzzy.Query(String($0)) }
        var scored: [(Entry, Double)] = []
        for entry in entries {
            var score = max(Fuzzy.score(query, entry.name), Fuzzy.score(query, entry.whole) * 0.95)
            // "export pdf": every word somewhere on the way to it.
            if score < 0.7, words.count > 1 {
                let each = words.map { max(Fuzzy.score($0, entry.name), Fuzzy.score($0, entry.whole) * 0.9) }
                if let least = each.min(), least >= 0.5 { score = max(score, each.reduce(0, +) / Double(each.count) * 0.95) }
            }
            if score >= 0.55 { scored.append((entry, score)) }
        }
        if scored.count < limit, text.count > 3, let meant = Meaning.shared.vector(text) {
            // What he says and what the menu calls it.
            let line = Self.said.map { ($0, $0.phrases.map { Meaning.near(meant, $0) }.max() ?? 0) }.max { $0.1 < $1.1 }
            let names = line.flatMap { $0.1 > 0.6 ? $0.0.names.map { Fuzzy.Query($0) } : nil } ?? []
            let there = Set(scored.map { $0.0.whole.text })
            var near: [(Entry, Double)] = []
            for entry in entries where !there.contains(entry.whole.text) {
                var score = entry.means.map { Meaning.near(meant, $0) }.max() ?? 0
                for name in names { let s = Fuzzy.score(name, entry.name); if s > 0.6 { score = max(score, 0.7 * s) } }
                if score > 0.33 { near.append((entry, score)) }
            }
            // Only what is about as near as the nearest.
            let best = near.map(\.1).max() ?? 0
            scored += near.filter { $0.1 > best * 0.625 }.map { ($0.0, 0.5 * $0.1) }
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(limit).map { Self.item($0.0, app) }
    }

    func all() -> [ResultSection] {
        guard let app else { return [] }
        var sections: [ResultSection] = []
        for entry in entries {
            let title = entry.path[0]
            if sections.last?.title != title { sections.append(ResultSection(title: title, items: [])) }
            sections[sections.count - 1].items.append(Self.item(entry, app))
        }
        return sections
    }

    private static func item(_ entry: Entry, _ app: App) -> Item {
        Item(id: "menu:" + entry.whole.text, title: entry.title, subtitle: entry.path.joined(separator: " ▸ "), icon: .file(app.path), accessory: entry.shortcut, actions: [
            LauncherAction("Choose", symbol: "filemenu.and.selection") {
                let element = entry.element
                Launcher.shared.close()
                Task.detached {
                    // The app has the keyboard back first: a command acts on what is focused.
                    try? await Task.sleep(for: .milliseconds(32))
                    element.perform(kAXPressAction)
                }
                return .stay
            },
        ], learns: false)
    }
}

/// The menu commands of the app in front, all of them or those that match.
final class MenuScreen: Screen {
    let title = "Menu commands"
    let symbol = "filemenu.and.selection"
    var placeholder: String { Menus.shared.app.map { "\($0.name) menus" } ?? title }

    func results(for query: String, filter: String?) -> [ResultSection] {
        if query.trimmed.isEmpty {
            let all = Menus.shared.all()
            return all.isEmpty ? [ResultSection(title: nil, items: [Items.note("The app in front has no menus to read", symbol: symbol)])] : all
        }
        return [ResultSection(title: nil, items: Menus.shared.find(query.trimmed, limit: 64))]
    }
}
