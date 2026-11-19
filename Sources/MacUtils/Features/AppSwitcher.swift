import AppKit
import SwiftUI

/// The ⌘Tab switcher: one card per window, on every Space, most recently used
/// first, each a live picture of its window. Apps with no window come last.
/// Tab moves forward, ⇧Tab back, letting go of the modifier switches, Esc
/// cancels.
///
/// The cards come from what was last known about each app's windows, so the
/// panel never waits on an app; each app's fresh list replaces its cards as it
/// answers.
final class AppSwitcher: Feature {
    static let shared = AppSwitcher()
    let setting = Pref.switcher

    private let model = SwitcherModel()
    private lazy var panel = OverlayPanel(level: .popUpMenu) { SwitcherView(model: model) }

    /// Apps by how recently they were frontmost: the order of the apps with
    /// no window.
    private var recent: [pid_t] = []
    /// Each app's windows as last listed.
    private var known: [pid_t: [AppWindow]] = [:]
    private var observers: [NSObjectProtocol] = []

    private var shortcut: Shortcut?
    private var isOpen = false
    /// The cards are on screen, or would be but for a quick ⌘Tab.
    private var isReady = false
    private var commitWhenReady = false
    /// Tab presses that arrived before the cards were ready.
    private var pendingMoves = 0
    private var openedAt = NSPoint.zero
    private var modifierTimer: Timer?
    private var repeatTimer: Timer?

    /// What this opening of the switcher is working from.
    private var session = 0
    private var apps: [NSRunningApplication] = []
    private var server: [ServerWindow] = []
    private var frontWindow: CGWindowID?
    private var answered: Set<pid_t> = []

    func start() {
        model.onPick = { [weak self] index in self?.pick(index) }
        model.onClose = { [weak self] index in self?.closeCard(index) }
        model.onHover = { [weak self] index in self?.hover(index) }
        WindowHistory.shared.start()
        recent = [NSWorkspace.shared.frontmostApplication?.processIdentifier].compactMap { $0 }
        for window in WindowServer.windows(onScreenOnly: true) where !recent.contains(window.pid) {
            recent.append(window.pid)
        }
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.recent.removeAll { $0 == app.processIdentifier }
                self?.recent.insert(app.processIdentifier, at: 0)
                // Keep what is known current, so the next ⌘Tab has it.
                self?.list([app], session: nil)
            },
            // The app being left is pictured as it was, for the next ⌘Tab.
            center.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) {
                note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                LivePreviews.remember([app.processIdentifier])
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let self,
                      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                self.recent.removeAll { $0 == app.processIdentifier }
                self.known[app.processIdentifier] = nil
                self.apps.removeAll { $0.processIdentifier == app.processIdentifier }
                if self.isOpen, self.isReady { self.update() }
            },
        ]
        _ = panel  // Built now: the first render of a SwiftUI panel is slow.
        // Learn every app's windows, and picture them, before the first ⌘Tab.
        let apps = regularApps()
        DispatchQueue.global(qos: .utility).async {
            let server = WindowServer.windows()
            let visible = WindowServer.visibleSpaces()
            var lists: [pid_t: [AppWindow]] = [:]
            for app in apps {
                lists[app.processIdentifier] = AppWindows.list(app.processIdentifier, from: server, visible: visible)
            }
            DispatchQueue.main.async {
                self.known.merge(lists) { current, _ in current }
                LivePreviews.remember(windows: lists.values.flatMap { $0.map(\.id) })
            }
        }
        refresh()
    }

    func stop() {
        close()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        known = [:]
        WindowHistory.shared.stop()
        Hotkeys.shared.remove("switcher.forward")
        Hotkeys.shared.remove("switcher.back")
    }

    func refresh() {
        shortcut = Pref.shortcut(Pref.switcherShortcut)
        let stopRepeating = { [weak self] in self?.repeatTimer?.invalidate() ?? () }
        Hotkeys.shared.set("switcher.forward", shortcut, press: { [weak self] in self?.press(1) }, release: stopRepeating)
        Hotkeys.shared.set("switcher.back", shortcut?.shifted, press: { [weak self] in self?.press(-1) }, release: stopRepeating)
    }

    // MARK: Keys

    private func press(_ step: Int) {
        if isOpen { move(step, wrap: true) } else { open(step) }
        // Holding Tab keeps moving, as in the system switcher.
        repeatTimer?.invalidate()
        let timer = Timer(fire: Date().addingTimeInterval(0.4), interval: 0.09, repeats: true) { [weak self] _ in
            self?.move(step, wrap: false)
        }
        RunLoop.main.add(timer, forMode: .common)
        repeatTimer = timer
    }

    private func move(_ step: Int, wrap: Bool) {
        guard isOpen else { return }
        guard isReady else { return pendingMoves += step }
        let count = model.entries.count
        guard count > 0 else { return }
        let next = model.selection + step
        model.selection = wrap ? ((next % count) + count) % count : min(max(next, 0), count - 1)
    }

    // MARK: Session

    private func open(_ step: Int) {
        guard let shortcut else { return }
        isOpen = true
        isReady = false
        commitWhenReady = false
        pendingMoves = step
        openedAt = NSEvent.mouseLocation

        // Esc cancels. It is only held while the switcher is open.
        let escape = Shortcut(key: 53, shortcut.modifiers)
        Hotkeys.shared.set("switcher.cancel", escape, overridesSystem: false) { [weak self] in self?.close() }
        Hotkeys.shared.set("switcher.cancelShifted", escape.shifted, overridesSystem: false) { [weak self] in self?.close() }

        // Letting go of the modifiers picks the selection. Polled rather than
        // observed: it needs no permission and works during secure input.
        let held = shortcut.cgFlags.subtracting(.maskShift)
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            if !CGEventSource.flagsState(.combinedSessionState).contains(held) { self?.commit() }
        }
        RunLoop.main.add(timer, forMode: .common)
        modifierTimer = timer

        session += 1
        apps = regularApps()
        // The window server answers at once, whatever the apps are doing.
        server = WindowServer.windows()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        frontWindow = server.first { $0.isOnScreen && $0.pid == front }?.id
        if let frontWindow { WindowHistory.shared.touch(frontWindow) }
        answered = []

        list(apps, session: session)
        if apps.allSatisfy({ known[$0.processIdentifier] != nil }) {
            ready()
        } else {
            // Something is not known yet (an app just launched): give the apps
            // a moment to answer, then go with what there is.
            let opened = session
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.session == opened else { return }
                self.ready()
            }
        }
    }

    /// Asks each app for its windows, off the main thread and each on its
    /// own: a busy app holds up only its own cards.
    private func list(_ apps: [NSRunningApplication], session: Int?) {
        let server = session == nil ? nil : self.server
        for app in apps {
            let pid = app.processIdentifier
            DispatchQueue.global(qos: .userInteractive).async {
                let windows = AppWindows.list(pid, from: server)
                DispatchQueue.main.async { self.heard(pid, windows, session: session) }
            }
        }
    }

    private func heard(_ pid: pid_t, _ windows: [AppWindow], session: Int?) {
        guard NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { return }
        known[pid] = windows
        guard let session, session == self.session, isOpen else { return }
        answered.insert(pid)
        if isReady {
            update()
        } else if apps.allSatisfy({ answered.contains($0.processIdentifier) }) {
            ready()
        }
    }

    /// The cards for what is known now: windows most recently used first,
    /// then apps with no window.
    private func cards() -> [SwitcherModel.Entry] {
        let stacking = Dictionary(server.enumerated().map { ($1.id, $0) }) { first, _ in first }
        let history = Dictionary(WindowHistory.shared.recent.enumerated().map { ($1, $0) }) { first, _ in first }
        var windows: [SwitcherModel.Entry] = []
        var windowless: [SwitcherModel.Entry] = []
        for app in apps {
            guard let list = known[app.processIdentifier] else { continue }
            let open = list.filter { stacking[$0.id] != nil }
            if open.isEmpty {
                // Finder always runs; it only earns a card when it has a window.
                if app.bundleIdentifier != "com.apple.finder" {
                    windowless.append(SwitcherModel.Entry(app: app, window: nil))
                }
            } else {
                windows += open.map { SwitcherModel.Entry(app: app, window: $0) }
            }
        }
        windows.sort { left, right in
            let a = history[left.window!.id] ?? Int.max, b = history[right.window!.id] ?? Int.max
            if a != b { return a < b }
            // Never focused since MacUtils started: front to back.
            return stacking[left.window!.id]! < stacking[right.window!.id]!
        }
        return windows + windowless
    }

    private func ready() {
        guard isOpen, !isReady else { return }
        let entries = cards()
        let count = entries.count
        guard count > 0 else {
            // Nothing known yet: wait for the apps, unless they have all
            // answered and there really is nothing.
            if apps.allSatisfy({ answered.contains($0.processIdentifier) }) { close() }
            return
        }
        model.entries = entries
        // The first press moves off the window in front. If it has no card,
        // the first press lands on the first card instead.
        var moves = pendingMoves
        if entries.first?.window?.id != frontWindow || frontWindow == nil, moves > 0 { moves -= 1 }
        model.selection = ((moves % count) + count) % count
        isReady = true
        if commitWhenReady { return commit() }

        let screen = NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]
        layout(around: CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY), on: screen)
        model.previews.start(model.entries.compactMap { $0.window?.id })
    }

    /// Replaces the cards with what is known now, keeping the selection on
    /// the same card.
    private func update() {
        let selected = model.entries.indices.contains(model.selection) ? model.entries[model.selection].id : nil
        let entries = cards()
        guard !entries.isEmpty else { return close() }
        guard entries.map(\.id) != model.entries.map(\.id) || entries.map(\.window?.title) != model.entries.map(\.window?.title)
        else { return }
        let before = model.entries.compactMap { $0.window?.id }
        model.entries = entries
        model.selection = entries.firstIndex { $0.id == selected } ?? min(model.selection, entries.count - 1)
        guard !commitWhenReady else { return }
        let screen = panel.screen ?? NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]
        layout(around: CGPoint(x: panel.frame.midX, y: panel.frame.midY), on: screen)
        let after = entries.compactMap { $0.window?.id }
        if after != before { model.previews.start(after) }
    }

    private func layout(around center: CGPoint, on screen: NSScreen) {
        let room = screen.visibleFrame.width * 0.94 - Grid.inset
        let count = model.entries.count
        model.columns = max(1, min(count, Int((room + Card.spacing) / (Card.width + Card.spacing))))
        let size = model.size
        panel.show(NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height))
    }

    private func commit() {
        guard isOpen else { return }
        guard isReady else {
            // Released before the cards were ready: a quick ⌘Tab. Switch as
            // soon as they are, without ever showing the panel.
            modifierTimer?.invalidate()
            return commitWhenReady = true
        }
        let entry = model.entries.indices.contains(model.selection) ? model.entries[model.selection] : nil
        close()
        guard let entry else { return }
        if let window = entry.window { WindowHistory.shared.touch(window.id) }
        WindowActions.activate(entry.app, window: entry.window)
    }

    private func close() {
        guard isOpen else { return }
        isOpen = false
        session += 1
        modifierTimer?.invalidate()
        repeatTimer?.invalidate()
        Hotkeys.shared.remove("switcher.cancel")
        Hotkeys.shared.remove("switcher.cancelShifted")
        panel.orderOut(nil)
        model.previews.stop()
    }

    // MARK: Pointer

    private func hover(_ index: Int) {
        // A card that appears under a resting pointer is not a choice.
        let pointer = NSEvent.mouseLocation
        guard hypot(pointer.x - openedAt.x, pointer.y - openedAt.y) > 2 else { return }
        model.selection = index
    }

    private func pick(_ index: Int) {
        model.selection = index
        commit()
    }

    /// The ✕ closes a window, or quits an app that has none. The card goes
    /// when that has actually happened: the app may ask first.
    private func closeCard(_ index: Int) {
        guard model.entries.indices.contains(index) else { return }
        let entry = model.entries[index]
        guard let window = entry.window else { return _ = entry.app.terminate() }
        WindowActions.close(window)
        let current = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.session == current else { return }
            self.server = WindowServer.windows()
            self.list([entry.app], session: current)
        }
    }

    // MARK: Apps

    private func regularApps() -> [NSRunningApplication] {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        var rank: [pid_t: Int] = [:]
        for (index, pid) in recent.enumerated() { rank[pid] = index }
        return apps.sorted {
            let left = rank[$0.processIdentifier] ?? Int.max, right = rank[$1.processIdentifier] ?? Int.max
            if left != right { return left < right }
            return ($0.launchDate ?? .distantPast) > ($1.launchDate ?? .distantPast)
        }
    }
}

final class SwitcherModel: ObservableObject {
    /// A window, or an app with no window.
    struct Entry: Identifiable {
        let app: NSRunningApplication
        let window: AppWindow?
        var id: Int { window.map { Int($0.id) } ?? -Int(app.processIdentifier) }
        var title: String {
            if let title = window?.title, !title.isEmpty { return title }
            return app.localizedName ?? ""
        }
    }

    @Published var entries: [Entry] = []
    @Published var selection = 0
    @Published var columns = 1
    let previews = LivePreviews()

    var onPick: (Int) -> Void = { _ in }
    var onClose: (Int) -> Void = { _ in }
    var onHover: (Int) -> Void = { _ in }

    var rows: Int { (entries.count + columns - 1) / max(columns, 1) }

    /// The panel size that fits the cards exactly.
    var size: CGSize { Grid.size(columns: columns, rows: rows) }
}

/// The card grid both panels share.
enum Grid {
    /// Clear space around the glass for its shadow and highlights.
    static let margin: CGFloat = 24
    /// Everything around the cards: the margin and the glass's own padding.
    static var inset: CGFloat { 2 * (margin + Card.spacing) }

    static func size(columns: Int, rows: Int) -> CGSize {
        return CGSize(
            width: CGFloat(columns) * (Card.width + Card.spacing) - Card.spacing + inset,
            height: CGFloat(rows) * (Card.height + Card.spacing) - Card.spacing + inset)
    }

    /// Splits `count` items into rows of `columns`.
    static func rows(_ count: Int, columns: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: max(columns, 1)).map { $0..<min($0 + max(columns, 1), count) }
    }
}

struct SwitcherView: View {
    @ObservedObject var model: SwitcherModel

    var body: some View {
        SwitcherGrid(model: model, previews: model.previews)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct SwitcherGrid: View {
    @ObservedObject var model: SwitcherModel
    @ObservedObject var previews: LivePreviews

    var body: some View {
        GlassPanel {
            VStack(spacing: Card.spacing) {
                ForEach(Grid.rows(model.entries.count, columns: model.columns), id: \.lowerBound) { row in
                    HStack(spacing: Card.spacing) {
                        ForEach(Array(row), id: \.self) { index in
                            let entry = model.entries[index]
                            Card(
                                image: entry.window.flatMap { previews.images[$0.id] },
                                icon: entry.app.icon,
                                title: entry.title,
                                isSelected: index == model.selection,
                                onHover: { if $0 { model.onHover(index) } },
                                onClick: { model.onPick(index) },
                                onClose: { model.onClose(index) }
                            )
                            .id(entry.id)
                        }
                    }
                }
            }
        }
    }
}
