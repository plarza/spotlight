import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What the launcher shows and what the keys do.
final class LauncherModel: ObservableObject {
    @Published private(set) var query = ""
    @Published private(set) var sections: [ResultSection] = []
    @Published var selection = 0
    @Published private(set) var stack: [Screen] = []
    /// Recording a shortcut for an entry.
    @Published var isRecordingShortcut = false
    /// The chip chosen under the search field, if the screen has chips.
    @Published var filter: String?
    /// The root search with nothing typed shows only the bar, as macOS's Spotlight
    /// does; ↓ opens favorites and suggestions under it.
    @Published var expanded = false

    var onClose: () -> Void = {}
    /// ⋯ and ⌘K: the launcher shows the selection's actions as a menu.
    var onShowActions: () -> Void = {}
    var onResize: () -> Void = {}
    /// The search field's text changes from code.
    var onQueryChange: ((String) -> Void)?

    private(set) var items: [Item] = []
    private var generation = 0
    /// Queries typed per screen, to put back when going back.
    private var savedQueries: [String] = []

    var screen: Screen? { stack.last }
    var layout: ScreenLayout { screen?.layout ?? .list }
    var selected: Item? { items.indices.contains(selection) ? items[selection] : nil }

    // MARK: Screens

    func reset(to screens: [Screen]) {
        stack.forEach { $0.dismissed() }
        stack = screens
        savedQueries = []
        filter = nil
        expanded = false
        setQuery(screens.last?.initialQuery ?? "", search: false)
    }

    func push(_ screen: Screen) {
        savedQueries.append(query)
        stack.append(screen)
        filter = nil
        setQuery(screen.initialQuery)
        onResize()
    }

    func pop() {
        guard stack.count > 1 else { return onClose() }
        stack.removeLast().dismissed()
        filter = nil
        setQuery(savedQueries.popLast() ?? "")
        onResize()
    }

    func closed() {
        isRecordingShortcut = false
        // The next opening starts fresh at the root search.
        stack.forEach { $0.dismissed() }
        stack = [RootScreen.shared]
        savedQueries = []
        filter = nil
        expanded = false
        query = ""
        onQueryChange?("")
        items = []
        sections = []
    }

    // MARK: Searching

    func setQuery(_ text: String, search: Bool = true) {
        query = text
        onQueryChange?(text)
        if search { self.search() }
    }

    /// Typed into the search field.
    func typed(_ text: String) {
        guard text != query else { return }
        query = text
        if text.isEmpty { expanded = false }
        search()
    }

    func search() {
        guard let screen else { return }
        generation += 1
        let current = generation
        let previous = selected?.id
        let results = screen.results(for: query, filter: filter) { [weak self] later in
            DispatchQueue.main.async {
                guard let self, self.generation == current else { return }
                self.show(later, keeping: self.selected?.id, resetSelection: false)
            }
        }
        show(results, keeping: previous, resetSelection: true)
    }

    private func show(_ results: [ResultSection], keeping id: String?, resetSelection: Bool) {
        let filtered = results.filter { !$0.items.isEmpty }
        sections = filtered
        items = filtered.flatMap(\.items)
        if !resetSelection, let id, let index = items.firstIndex(where: { $0.id == id }) {
            selection = index
        } else if resetSelection {
            selection = 0
        } else {
            selection = min(selection, max(0, items.count - 1))
        }
        onResize()
    }

    // MARK: Size

    /// Clear room around the glass for its shadow.
    static let margin: CGFloat = 30
    static let fieldHeight: CGFloat = 54
    static let rowHeight: CGFloat = 48
    static let answerHeight: CGFloat = 68
    static let headerHeight: CGFloat = 26
    static let chipsHeight: CGFloat = 42
    static let maxContent: CGFloat = 460

    /// The window: tall enough for the panel at its largest.
    static var windowHeight: CGFloat { 2 * margin + fieldHeight + 1 + chipsHeight + maxContent }

    /// Only the bar: the root search with nothing typed and not opened up.
    var isIdle: Bool { stack.count == 1 && screen === RootScreen.shared && query.isEmpty && !expanded }

    var showsResults: Bool {
        guard !isIdle else { return false }
        return !items.isEmpty || layout != .list
    }

    /// The height of what is listed under the field.
    var contentHeight: CGFloat {
        switch layout {
        case .list:
            var content: CGFloat = 12
            for section in sections {
                if section.title != nil { content += Self.headerHeight }
                for item in section.items { content += item.answer != nil ? Self.answerHeight : Self.rowHeight }
            }
            return min(content, Self.maxContent)
        case .grid(let columns) where columns <= 8:
            // App icons with names: as many rows as there are, up to the most.
            let rows = sections.reduce(0) { $0 + ($1.items.count + columns - 1) / columns }
            return min(CGFloat(rows) * 100 + CGFloat(sections.count) * 12 + 16, Self.maxContent)
        case .split, .document, .grid:
            return Self.maxContent
        }
    }

    /// The name of the top result, shown faintly after what was typed, as
    /// macOS's Spotlight does: what ↩ will open.
    var completion: String? {
        guard stack.count == 1, !query.isEmpty, selection == 0, let first = items.first, first.answer == nil, first.learns,
              !first.title.isEmpty, first.title.lowercased() != query.lowercased() else { return nil }
        return first.title
    }

    // MARK: Acting

    func run(_ action: LauncherAction, on item: Item?) {
        MusicGuard.shared.userActed()
        if let item, item.learns, stack.count == 1 {
            LauncherMemory.shared.used(item.id, query: query)
        }
        handle(action.perform())
    }

    func handle(_ outcome: Outcome) {
        switch outcome {
        case .close: onClose()
        case .stay: break
        case .refresh: search()
        case .push(let screen): push(screen)
        case .query(let text): setQuery(text)
        }
    }

    func activate(_ index: Int) {
        guard items.indices.contains(index) else { return }
        selection = index
        if let action = items[index].primary { run(action, on: items[index]) }
    }

    // MARK: Keys

    /// Handles a key pressed in the launcher. Returns false to let it reach
    /// the search field.
    func handle(_ event: NSEvent) -> Bool {
        let key = Int(event.keyCode)
        let flags = event.modifierFlags.intersection(Shortcut.modifierMask)
        let pressed = Shortcut(key: event.keyCode, flags)
        let control = flags == .control

        if isRecordingShortcut { return false }


        // ⌘K: every action for the selection.
        if pressed == Shortcut(key: UInt16(kVK_ANSI_K), [.command]) {
            showActions()
            return true
        }
        // ↩ runs the main action; other actions have keys of their own.
        if let item = selected {
            if key == kVK_Return, flags.isEmpty {
                if let action = item.primary { run(action, on: item) }
                return true
            }
            if !flags.isEmpty || key == kVK_Tab, let action = item.actions.first(where: { $0.key == pressed }) {
                run(action, on: item)
                return true
            }
        }
        switch key {
        case kVK_Escape:
            if pressed == Shortcut(key: UInt16(kVK_Escape), [.command]) { reset(to: [RootScreen.shared]); search(); onResize(); return true }
            if !query.isEmpty, !(screen?.isInput ?? false) { setQuery("") } else if stack.count > 1 { pop() } else { onClose() }
            return true
        case kVK_Return:
            return true
        case kVK_DownArrow:
            if isIdle {
                expanded = true
                onResize()
                return true
            }
            move(layout.isGrid ? columns : 1)
            return true
        case kVK_UpArrow:
            move(layout.isGrid ? -columns : -1)
            return true
        case kVK_LeftArrow where layout.isGrid && flags.isEmpty, kVK_ANSI_B where control && layout.isGrid:
            move(-1)
            return true
        case kVK_RightArrow where layout.isGrid && flags.isEmpty, kVK_ANSI_F where control && layout.isGrid:
            move(1)
            return true
        case kVK_ANSI_N where control:
            move(layout.isGrid ? columns : 1)
            return true
        case kVK_ANSI_P where control:
            move(layout.isGrid ? -columns : -1)
            return true
        case kVK_PageDown:
            move(8)
            return true
        case kVK_PageUp:
            move(-8)
            return true
        case kVK_Delete where query.isEmpty && stack.count > 1 && flags.isEmpty:
            pop()
            return true
        case kVK_ANSI_Comma where flags == .command:
            push(SettingsScreen())
            return true
        case kVK_ANSI_W where flags == .command:
            onClose()
            return true
        default:
            break
        }
        // ⇥ and ⇧⇥ move between the chips under the field.
        if key == kVK_Tab, let filters = screen?.filters, !filters.isEmpty, flags.subtracting(.shift).isEmpty {
            let index = filters.firstIndex(of: filter ?? filters[0]) ?? 0
            let next = (index + (flags.contains(.shift) ? filters.count - 1 : 1)) % filters.count
            choose(filter: filters[next])
            return true
        }
        // ⌘1 … ⌘9: favorites, from the root.
        if flags == .command, let digit = Self.digits.firstIndex(of: key), stack.count == 1 {
            let favorites = sections.first { $0.title == "Favorites" }?.items ?? []
            if favorites.indices.contains(digit), let action = favorites[digit].primary { run(action, on: favorites[digit]) }
            return true
        }
        return false
    }

    /// A chip under the field was chosen.
    func choose(filter chosen: String) {
        filter = chosen == screen?.filters.first ? nil : chosen
        search()
    }

    /// The ⋯ button and ⌘K: the selection's actions, as a menu.
    func showActions() {
        guard let selected, selected.actions.count > 1 else { return }
        onShowActions()
    }

    static let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    var columns: Int {
        if case .grid(let columns) = layout { return columns }
        return 1
    }

    private func move(_ step: Int) {
        guard !items.isEmpty else { return }
        selection = min(max(selection + step, 0), items.count - 1)
    }

}

extension ScreenLayout {
    var isGrid: Bool { if case .grid = self { return true } else { return false } }
}

/// The search field, an AppKit text field: it takes the keyboard the moment
/// the panel opens, and its text is the model's query.
final class SearchFieldController: NSObject, NSTextFieldDelegate {
    let field = LauncherTextField()
    private weak var model: LauncherModel?

    init(model: LauncherModel) {
        self.model = model
        super.init()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 22, weight: .regular)
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self
        model.onQueryChange = { [weak self] text in
            guard let self, self.field.stringValue != text else { return }
            self.field.stringValue = text
            self.field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        model?.typed(field.stringValue)
    }

    func focus(in window: NSWindow) {
        window.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    /// How wide typed text is in the field, to place the completion after it.
    func textWidth(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: field.font ?? NSFont.systemFont(ofSize: 22)]).width
    }

    func setPlaceholder(_ text: String) {
        field.placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 22, weight: .regular),
        ])
    }
}

final class LauncherTextField: NSTextField {
    override var acceptsFirstResponder: Bool { true }
}

struct SearchField: NSViewRepresentable {
    let controller: SearchFieldController
    let placeholder: String

    func makeNSView(context: Context) -> LauncherTextField { controller.field }

    func updateNSView(_ view: LauncherTextField, context: Context) {
        controller.setPlaceholder(placeholder)
    }
}
