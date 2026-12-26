import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What the launcher shows and what the keys do.
@Observable final class LauncherModel {
    /// A screen on the stack, with what was typed, chosen and scrolled to on
    /// it: going back to it puts all of that back.
    struct Level {
        let screen: Screen
        /// Tells the views a screen from the one before it, even the same
        /// screen opened again.
        let id: Int
        var query = ""
        var filter: String?
        var selectedID: String?
        var selection = 0
        var scroll: CGFloat = 0
    }

    private(set) var query = ""
    private(set) var sections: [ResultSection] = []
    private(set) var selection = 0
    private(set) var levels: [Level] = []
    /// Recording a shortcut for an entry.
    var isRecordingShortcut = false
    /// The chip chosen under the search field, if the screen has chips.
    private(set) var filter: String?
    /// The root search with nothing typed shows only the bar, as macOS's Spotlight
    /// does; ↓ opens favorites and suggestions under it.
    private(set) var expanded = false
    /// A screen has opened and its first results are a moment away.
    private(set) var isWaiting = false

    @ObservationIgnored var onClose: () -> Void = {}
    /// ⋯ and ⌘K: the launcher shows the selection's actions as a menu.
    @ObservationIgnored var onShowActions: () -> Void = {}
    @ObservationIgnored var onResize: () -> Void = {}
    /// The search field's text changes from code.
    @ObservationIgnored var onQueryChange: ((String) -> Void)?

    private(set) var items: [Item] = []
    /// The height of what is listed under the field, worked out once per
    /// set of results.
    private(set) var contentHeight: CGFloat = 0
    /// Where every entry is in the list or grid, worked out with the results: what the pointer is on and where the highlight
    /// goes both come from this, so they can't disagree.
    private(set) var plan = Plan()
    /// The wheel or trackpad scrolled last, not a key: what comes under the pointer is chosen.
    @ObservationIgnored var wheeled = false
    /// How far the list is scrolled, as the list reports it. Not observed:
    /// it changes every frame of a scroll and nothing redraws for it.
    @ObservationIgnored var scrollOffset: CGFloat = 0
    /// The selection last moved because the pointer moved onto a row; the
    /// list scrolls to keep the selection in view only for the keyboard.
    @ObservationIgnored private(set) var selectionFromPointer = false
    /// Where the pointer was when it last chose a row. A row moving under a
    /// pointer that stays put (the list scrolling, a screen opening) does
    /// not choose it.
    @ObservationIgnored private var pointer: NSPoint?
    /// Counts searches: a result for an older one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var nextLevel = 0
    /// Return was pressed before the first row was certain: it runs once it is.
    @ObservationIgnored private var entered = false
    /// What the last search found at once, not shown yet.
    @ObservationIgnored private var held: (results: [ResultSection], select: Selection)?
    /// The selection was moved by hand since the text last changed.
    @ObservationIgnored private var moved = false
    /// The first row is the one the text leads to; nothing still on its way comes before it.
    @ObservationIgnored private var isSettled = true
    /// The level the results on screen belong to.
    @ObservationIgnored private var shownLevel: Int?
    /// The search's fuller results, on their way.
    @ObservationIgnored private(set) var pending: Task<Void, Never>?

    var stack: [Screen] { levels.map(\.screen) }
    var screen: Screen? { levels.last?.screen }
    var level: Level? { levels.last }
    var layout: ScreenLayout { screen?.layout ?? .list }
    var selected: Item? { items.indices.contains(selection) ? items[selection] : nil }

    // MARK: Screens

    private func makeLevel(_ screen: Screen) -> Level {
        nextLevel += 1
        return Level(screen: screen, id: nextLevel, query: screen.initialQuery, selectedID: screen.initialSelection)
    }

    func reset(to screens: [Screen]) {
        levels.forEach { $0.screen.dismissed() }
        levels = screens.map(makeLevel)
        filter = screens.last?.initialFilter
        expanded = false
        scrollOffset = 0
        setQuery(screens.last?.initialQuery ?? "", search: false)
    }

    func push(_ screen: Screen) {
        saveLevel()
        levels.append(makeLevel(screen))
        filter = screen.initialFilter
        scrollOffset = 0
        setQuery(screen.initialQuery, search: false)
        search(select: screen.initialSelection.map { .id($0, fallback: 0) } ?? .first)
    }

    func pop() {
        guard levels.count > 1 else { return onClose() }
        levels.removeLast().screen.dismissed()
        restoreLevel()
    }

    /// Back to the root search, as it was when first opened.
    func popToRoot() {
        guard levels.count > 1 else { return }
        levels.dropFirst().forEach { $0.screen.dismissed() }
        levels.removeLast(levels.count - 1)
        restoreLevel()
    }

    /// What the screen on top had, kept for coming back to it.
    private func saveLevel() {
        guard !levels.isEmpty else { return }
        levels[levels.count - 1].query = query
        levels[levels.count - 1].filter = filter
        levels[levels.count - 1].selectedID = selected?.id
        levels[levels.count - 1].selection = selection
        levels[levels.count - 1].scroll = scrollOffset
    }

    private func restoreLevel() {
        guard let level else { return onClose() }
        filter = level.filter
        scrollOffset = level.scroll
        setQuery(level.query, search: false)
        search(select: .id(level.selectedID, fallback: level.selection))
    }

    /// Opened on screen: the pointer where it is now is not a choice.
    func opened() {
        pointer = NSEvent.mouseLocation
        selectionFromPointer = false
    }

    func closed() {
        pending?.cancel()
        pending = nil
        held = nil
        entered = false
        generation += 1
        isRecordingShortcut = false
        // The next opening starts fresh at the root search.
        levels.forEach { $0.screen.dismissed() }
        levels = [makeLevel(RootScreen.shared)]
        filter = nil
        expanded = false
        scrollOffset = 0
        query = ""
        onQueryChange?("")
        items = []
        sections = []
        contentHeight = 0
    }

    // MARK: Searching

    /// Which row is selected once new results are in.
    enum Selection {
        /// The first row: what was typed changed.
        case first
        /// The same entry as before if it is still there (something changed
        /// and the list was searched again), else the row at `fallback`.
        case id(String?, fallback: Int)
    }

    func setQuery(_ text: String, search: Bool = true) {
        query = text
        onQueryChange?(text)
        if search { self.search(select: .first) }
    }

    /// Typed into the search field.
    func typed(_ text: String) {
        guard text != query else { return }
        query = text
        if text.isEmpty { expanded = false }
        scrollOffset = 0
        entered = false
        search(select: .first)
    }

    /// Searches again for what is typed, keeping the selection: something
    /// the results depend on changed.
    func search() {
        // Text whose results aren't in yet has no row of its own to keep: what is selected belongs to the text before it.
        search(select: isSettled || moved ? .id(selected?.id, fallback: selection) : .first)
    }

    /// Shows the screen's results, with its fuller ones if they are there within a frame, so a key draws once and not
    /// twice; else what there is, and the rest when it comes. Whatever the results were made from is observed: a clip
    /// copied, apps installed, rates arriving, the index growing search again.
    func search(select: Selection) {
        guard let screen else { return }
        pending?.cancel()
        generation += 1
        var isTyped = false
        if case .first = select { (moved, isTyped, isSettled) = (false, true, false) }
        let (current, query, filter) = (generation, query, filter)
        let results = withObservationTracking {
            screen.results(for: query, filter: filter)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.search()
            }
        }
        // A search that takes a moment says so only if it does: a note that flashes by is worse than what was there.
        let isNote = results.count == 1 && results[0].items.first?.id == Items.searching.items[0].id
        held = (results, select)
        if screen.isSettled(for: query, results) { isSettled = true }
        if levels.last?.id != shownLevel {
            // Another screen's results don't belong here; the panel keeps its size for those to come.
            if isNote { (items, sections, plan, isWaiting) = ([], [], Plan(), true) } else { showHeld() }
        }
        if held != nil {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(isNote ? 256 : 64))
                guard let self, self.generation == current else { return }
                self.showHeld()
            }
        }
        let found: ([ResultSection]) -> Void = { [weak self] later in
            guard let self, self.generation == current else { return }
            // Until it is moved by hand the first row is the one chosen: an answer that came a moment later, too.
            let first: Selection = self.moved ? .id(self.selected?.id, fallback: self.selection) : .first
            let select = self.held?.select ?? (isTyped ? first : .id(self.selected?.id, fallback: self.selection))
            self.held = nil
            self.isSettled = true
            self.show(later, select: select)
        }
        pending = Task { [weak self] in
            let later = await screen.later(for: query, filter: filter, partly: found)
            guard let self, self.generation == current else { return }
            self.pending = nil
            self.isSettled = true
            if let later { found(later) } else { self.showHeld() }
            self.enter()
        }
    }

    /// Shows what a search found at once, if that is still held back for the rest: before a key acts on it, too.
    func showHeld() {
        guard let held else { return }
        self.held = nil
        show(held.results, select: held.select)
    }

    private func show(_ results: [ResultSection], select: Selection) {
        let filtered = results.filter { !$0.items.isEmpty }
        let flat = filtered.flatMap(\.items)
        var index = 0
        if case .id(let id, let fallback) = select {
            index = id.flatMap { id in flat.firstIndex { $0.id == id } } ?? min(fallback, max(0, flat.count - 1))
        }
        items = flat
        contentHeight = Self.height(of: filtered, layout: layout)
        sections = filtered
        plan = Plan(filtered, layout)
        isWaiting = false
        shownLevel = levels.last?.id
        if selection != index {
            selectionFromPointer = false
            selection = index
        }
        warm()
        onResize()
        enter()
    }

    /// Runs what Return was pressed for, once the first row is certain.
    private func enter() {
        guard entered, isSettled, held == nil else { return }
        entered = false
        if let item = selected, let action = item.primary { run(action, on: item) }
    }

    /// Pictures next to the selection, for when it gets there.
    private func warm() {
        let near = [selection, selection + 1, selection - 1, selection + 2].filter(items.indices.contains)
        let urls = near.compactMap { n -> URL? in
            switch items[n].preview {
            case .image(let url), .file(let url): layout == .split ? url : nil
            default: nil
            }
        }
        if !urls.isEmpty { Pictures.warm(urls) }
    }

    // MARK: Size

    /// Clear room around the glass for its shadow.
    static let margin: CGFloat = 30
    static let fieldHeight: CGFloat = 54
    nonisolated static let rowHeight: CGFloat = 48
    static let headerHeight: CGFloat = 30
    static let chipsHeight: CGFloat = 42
    static let maxContent: CGFloat = 460

    /// The window: tall enough for the panel at its largest.
    static var windowHeight: CGFloat { 2 * margin + fieldHeight + 1 + chipsHeight + maxContent }

    /// Only the bar: the root search with nothing typed and not opened up.
    var isIdle: Bool { levels.count == 1 && screen === RootScreen.shared && query.isEmpty && !expanded }

    var showsResults: Bool {
        guard !isIdle else { return false }
        return !items.isEmpty || layout != .list || isWaiting
    }

    /// The height of what is listed under the field.
    private static func height(of sections: [ResultSection], layout: ScreenLayout) -> CGFloat {
        switch layout {
        case .list:
            var content: CGFloat = 12
            for section in sections {
                if section.title != nil { content += headerHeight }
                for item in section.items { content += item.height }
                if content >= maxContent { break }
            }
            return min(content, maxContent)
        case .grid(let columns) where columns <= 8:
            // App icons with names: as many rows as there are, up to the most.
            let rows = sections.reduce(0) { $0 + ($1.items.count + columns - 1) / columns }
            return min(CGFloat(rows) * 100 + CGFloat(sections.count) * 12 + 16, maxContent)
        case .split, .document, .grid, .editor:
            return maxContent
        // It has no chips over it: their room is its own.
        case .sidebar:
            return maxContent + chipsHeight
        }
    }

    /// The name of the top result, shown faintly after what was typed, as
    /// macOS's Spotlight does: what ↩ will open.
    var completion: String? {
        guard levels.count == 1, !query.isEmpty, selection == 0, let first = items.first, first.rich == nil, first.learns,
              !first.title.isEmpty, first.title.lowercased() != query.lowercased() else { return nil }
        return first.title
    }

    // MARK: Acting

    func run(_ action: LauncherAction, on item: Item?) {
        MusicGuard.shared.userActed()
        if let item, item.learns, levels.count == 1 {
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
        showHeld()
        guard items.indices.contains(index) else { return }
        selection = index
        if let action = items[index].primary { run(action, on: items[index]) }
    }

    /// Asks the list where the pointer is; set by the one on screen.
    @ObservationIgnored var locate: () -> Void = {}
    @ObservationIgnored private var pointed: Int?

    /// Selects an entry, and brings it into view.
    func go(to index: Int) {
        guard items.indices.contains(index), index != selection else { return }
        selectionFromPointer = false; moved = true
        selection = index
    }

    /// The entry pressed on, selected if it wasn't; nil beside the list.
    func pressed() -> Item? {
        pointed = nil; wheeled = true
        locate()
        return pointed.flatMap { items.indices.contains($0) ? items[$0] : nil }
    }

    /// The pointer is at a point of what is seen of the list: the entry there is selected, as in macOS's own lists.
    /// `scrolled`: it stayed put and the list moved under it.
    func hover(at point: CGPoint, scrolled: Bool = false) {
        let location = NSEvent.mouseLocation
        guard scrolled || location != pointer else { return }
        pointer = location
        // Results held back for a moment come first: shown later, they'd take the highlight back to the first row.
        showHeld()
        guard let index = plan.entry(at: CGPoint(x: point.x, y: point.y + scrollOffset)), items.indices.contains(index), !isRecordingShortcut else { return }
        pointed = index
        guard selection != index else { return }
        selectionFromPointer = true
        moved = true
        selection = index
    }

    // MARK: Keys

    /// Handles a key pressed in the launcher. Returns false to let it reach
    /// the search field.
    func handle(_ event: NSEvent) -> Bool {
        wheeled = false
        let key = Int(event.keyCode)
        let flags = event.modifierFlags.intersection(Shortcut.modifierMask)
        let pressed = Shortcut(key: event.keyCode, flags)
        let control = flags == .control

        if isRecordingShortcut { return false }
        // What was typed decides what Return does, never what was found first: it waits for the first row to be certain.
        if key == kVK_Return, flags.isEmpty, !moved, !isSettled, pending != nil { entered = true; return true }
        showHeld()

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
            if pressed == Shortcut(key: UInt16(kVK_Escape), [.command]) { popToRoot(); return true }
            if !query.isEmpty, !(screen?.isInput ?? false) { setQuery("") } else if levels.count > 1 { pop() } else { onClose() }
            return true
        case kVK_Return:
            return true
        // ⌘↑ ⌘↓, Home and End: the first and last rows.
        case kVK_UpArrow where flags == .command, kVK_Home:
            move(-items.count)
            return true
        case kVK_DownArrow where flags == .command, kVK_End:
            move(items.count)
            return true
        case kVK_DownArrow:
            if isIdle {
                expanded = true
                search(select: .first)
                return true
            }
            step(layout.isGrid ? columns : 1, isHeld: event.isARepeat)
            return true
        case kVK_UpArrow:
            step(layout.isGrid ? -columns : -1, isHeld: event.isARepeat)
            return true
        case kVK_LeftArrow where layout.isGrid && flags.isEmpty, kVK_ANSI_B where control && layout.isGrid:
            move(-1)
            return true
        case kVK_RightArrow where layout.isGrid && flags.isEmpty, kVK_ANSI_F where control && layout.isGrid:
            move(1)
            return true
        case kVK_ANSI_N where control:
            step(layout.isGrid ? columns : 1, isHeld: event.isARepeat)
            return true
        case kVK_ANSI_P where control:
            step(layout.isGrid ? -columns : -1, isHeld: event.isARepeat)
            return true
        case kVK_PageDown:
            move(8)
            return true
        case kVK_PageUp:
            move(-8)
            return true
        case kVK_Delete where query.isEmpty && levels.count > 1 && flags.isEmpty:
            pop()
            return true
        case kVK_ANSI_Comma where flags == .command:
            if !(screen is SettingsScreen) { push(SettingsScreen()) }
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
        // ⌘1 … ⌘9: the first nine of a sidebar; favorites, from the root.
        if flags == .command, layout == .sidebar, let digit = Self.digits.firstIndex(of: key), let filters = screen?.filters, filters.indices.contains(digit) {
            choose(filter: filters[digit])
            return true
        }
        if flags == .command, let digit = Self.digits.firstIndex(of: key), levels.count == 1 {
            let favorites = sections.first { $0.title == "Favourites" }?.items ?? []
            if favorites.indices.contains(digit), let action = favorites[digit].primary { run(action, on: favorites[digit]) }
            return true
        }
        return false
    }

    /// A chip under the field was chosen.
    func choose(filter chosen: String) {
        // Beside a sidebar a search goes through all of it: choosing from it ends the search.
        if layout == .sidebar, !query.isEmpty { setQuery("", search: false) }
        filter = chosen == screen?.filters.first ? nil : chosen
        scrollOffset = 0
        search(select: .first)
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

    /// Up from the first row is the last, and down from the last the first; a key held down stops at the end.
    private func step(_ step: Int, isHeld: Bool) {
        let to = selection + step
        guard !isHeld, !items.isEmpty, !items.indices.contains(to) else { return move(step) }
        // In a grid the same column; a last row that is short ends where it ends.
        let columns = abs(step), last = (items.count - 1) / columns * columns
        let isLastRow = selection >= last
        if step > 0, !isLastRow { return move(step) }
        move((step > 0 ? selection % columns : min(last + selection % columns, items.count - 1)) - selection)
    }

    private func move(_ step: Int) {
        guard !items.isEmpty else { return }
        selectionFromPointer = false
        moved = true
        selection = min(max(selection + step, 0), items.count - 1)
        warm()
    }

}

/// Where each entry is, from the top left of what scrolls.
struct Plan {
    /// Row after row, each from the left.
    private(set) var frames: [CGRect] = []
    private var isGrid = false

    static let gridInset: CGFloat = 10, gridGap: CGFloat = 2, gridSpacing: CGFloat = 4, titleHeight: CGFloat = 24, dividerHeight: CGFloat = 13
    static func cellHeight(_ columns: Int) -> CGFloat { columns > 8 ? 58 : 96 }

    init() {}

    init(_ sections: [ResultSection], _ layout: ScreenLayout) {
        frames.reserveCapacity(sections.reduce(0) { $0 + $1.items.count })
        if case .grid(let columns) = layout {
            isGrid = true
            let height = Self.cellHeight(columns), width = (LauncherView.width - 2 * Self.gridInset - Self.gridGap * CGFloat(columns - 1)) / CGFloat(columns)
            var top = Self.gridInset
            for (n, section) in sections.enumerated() {
                if section.title != nil { top += Self.titleHeight + Self.gridSpacing } else if n > 0 { top += Self.dividerHeight + Self.gridSpacing }
                for i in section.items.indices {
                    frames.append(CGRect(x: Self.gridInset + CGFloat(i % columns) * (width + Self.gridGap), y: top + CGFloat(i / columns) * (height + Self.gridGap), width: width, height: height))
                }
                let rows = CGFloat((section.items.count + columns - 1) / columns)
                top += rows * height + max(rows - 1, 0) * Self.gridGap + Self.gridSpacing
            }
            return
        }
        let width: CGFloat = switch layout { case .split: 340; case .sidebar: LauncherView.width - LauncherView.sidebar - 1; default: LauncherView.width }
        var top: CGFloat = 6
        for section in sections {
            if section.title != nil { top += LauncherModel.headerHeight }
            for item in section.items {
                let height = item.height
                frames.append(CGRect(x: 8, y: top, width: width - 16, height: height))
                top += height
            }
        }
    }

    /// The entry at a point; none between two or over a title.
    func entry(at point: CGPoint) -> Int? {
        var low = 0, high = frames.count
        // The last that begins above the point, in its row the one furthest left of it.
        while low < high { let mid = (low + high) / 2; if frames[mid].minY <= point.y { low = mid + 1 } else { high = mid } }
        var at = low - 1
        guard at >= 0, point.y < frames[at].maxY else { return nil }
        guard isGrid else { return at }
        let row = frames[at].minY
        while at >= 0, frames[at].minY == row { if frames[at].minX <= point.x { return point.x < frames[at].maxX ? at : nil }; at -= 1 }
        return nil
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
        (text as NSString).size(withAttributes: [.font: field.font ?? NSFont.systemFont(ofSize: 22)]).width  // aza: the search field
    }

    func setPlaceholder(_ text: String) {
        field.placeholderAttributedString = NSAttributedString(string: text, attributes: [
            .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 22, weight: .regular),  // aza: the search field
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
