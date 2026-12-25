import AppKit
import SwiftUI

/// The ⌘Tab switcher: one card per window, on every Space, most recently used
/// first, each a live picture of its window. Apps with no window come last.
/// Tab moves forward, ⇧Tab back, letting go of the modifier switches, Esc
/// cancels.
///
/// The cards come from what was last known about each app's windows, so the
/// panel never waits on an app. What is known is kept current as windows
/// open and close, and each app's fresh list replaces its cards as it answers.
final class AppSwitcher: Feature {
    static let shared = AppSwitcher()
    let setting = Pref.switcher

    static let commandID = "switcher"
    static let defaultShortcut = Shortcut(key: 48, [.command])

    private let stage = CardStage()
    private lazy var panel = OverlayPanel(level: .popUpMenu) { CardStageView(stage: stage) }
    private var entries: [Entry] = []
    private var selection = 0 { didSet { stage.selected = entries.indices.contains(selection) ? entries[selection].id : nil } }
    /// Windows whose ✕ was pressed: gone from the cards at once, and back if the app keeps them open.
    private var closing: Set<CGWindowID> = []

    /// A window, or an app with no window.
    private struct Entry {
        let app: NSRunningApplication
        let window: AppWindow?
        var id: Int { window.map { Int($0.id) } ?? -Int(app.processIdentifier) }
        var title: String { WindowTitles.display(window?.title ?? "", app: app.localizedName) }
        var card: CardStage.Entry { CardStage.Entry(id: id, window: window, icon: app.icon, title: title) }
    }

    /// Apps by how recently they were frontmost: the order of the apps with
    /// no window.
    private var recent: [pid_t] = []
    /// Each app's windows as last listed.
    private var known: [pid_t: [AppWindow]] = [:]
    private var observers: [NSObjectProtocol] = []
    private var watcher: Int?
    /// Apps whose windows changed and are due to be listed again.
    private var stale: Set<pid_t> = []
    private var relisting: Task<Void, Never>?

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
    /// The window the keyboard was in when the switcher opened.
    private var frontWindow: CGWindowID?
    private var answered: Set<pid_t> = []

    static var shortcut: Shortcut? {
        guard let stored = Pref.store.string(forKey: Pref.shortcutKey(commandID)) else { return defaultShortcut }
        return Shortcut(rawValue: stored)
    }

    func start() {
        stage.onPick = { [weak self] id in self?.pick(id) }
        stage.onClose = { [weak self] id in self?.closeCard(id) }
        stage.onHover = { [weak self] id in self?.hover(id) }
        watcher = WindowWatcher.shared.start { [weak self] event in self?.heard(event) }
        recent = [NSWorkspace.shared.frontmostApplication?.processIdentifier].compactMap { $0 }
        for window in WindowServer.windows(onScreenOnly: true) where !recent.contains(window.pid) {
            recent.append(window.pid)
        }
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.observe(NSWorkspace.didActivateApplicationNotification) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.recent.removeAll { $0 == app.processIdentifier }
                self?.recent.insert(app.processIdentifier, at: 0)
                // Keep what is known current, so the next ⌘Tab has it.
                self?.list([app], session: nil)
            },
            // The app being left is pictured as it was, for the next ⌘Tab.
            center.observe(NSWorkspace.didDeactivateApplicationNotification) {
                note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                LivePreviews.remember([app.processIdentifier])
            },
            center.observe(NSWorkspace.didTerminateApplicationNotification) {
                [weak self] note in
                guard let self,
                      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                self.recent.removeAll { $0 == app.processIdentifier }
                self.known[app.processIdentifier] = nil
                self.apps.removeAll { $0.processIdentifier == app.processIdentifier }
                if self.isOpen, self.isReady { self.update() }
            },
            // Windows on the Space just left are now listed differently.
            center.observe(NSWorkspace.activeSpaceDidChangeNotification) {
                [weak self] _ in
                guard let self else { return }
                self.list(self.regularApps(), session: nil)
            },
        ]
        _ = panel  // Built now: the first render of a SwiftUI panel is slow.
        // Learn every app's windows, and picture them, before the first ⌘Tab.
        let pids = regularApps().map(\.processIdentifier)
        Task {
            let lists = await AppWindows.listed(pids)
            known.merge(lists) { current, _ in current }
            LivePreviews.remember(windows: lists.values.flatMap { $0.map(\.id) })
        }
        refresh()
    }

    func stop() {
        close()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        known = [:]
        if let watcher { WindowWatcher.shared.stop(watcher) }
        watcher = nil
        relisting?.cancel()
        Hotkeys.shared.remove("switcher.forward")
        Hotkeys.shared.remove("switcher.back")
    }

    func refresh() {
        shortcut = Self.shortcut
        let stopRepeating = { [weak self] in self?.repeatTimer?.invalidate() ?? () }
        Hotkeys.shared.set("switcher.forward", shortcut, press: { [weak self] in self?.press(1) }, release: stopRepeating)
        Hotkeys.shared.set("switcher.back", shortcut?.shifted, press: { [weak self] in self?.press(-1) }, release: stopRepeating)
    }

    /// A window opened or closed somewhere: that app is listed again soon,
    /// so a quick ⌘Tab right after works from the truth.
    private func heard(_ event: WindowWatcher.Event) {
        switch event {
        case .changed(let pid), .closed(let pid):
            stale.insert(pid)
            relisting?.cancel()
            relisting = Task { [weak self] in
                guard (try? await Task.sleep(for: .milliseconds(150))) != nil, let self else { return }
                let pids = self.stale
                self.stale = []
                let apps = pids.compactMap { NSRunningApplication(processIdentifier: $0) }
                if self.isOpen { self.server = WindowServer.windows() }
                self.list(apps, session: self.isOpen ? self.session : nil)
            }
        case .focused:
            break
        }
    }

    // MARK: Keys

    private func press(_ step: Int) {
        if isOpen { move(step, wrap: true) } else { open(step) }
        // Holding Tab keeps moving, as in the system switcher.
        repeatTimer?.invalidate()
        repeatTimer = .onMain(at: Date().addingTimeInterval(0.4), every: 0.09) { [weak self] in self?.move(step, wrap: false) }
    }

    private func move(_ step: Int, wrap: Bool) {
        guard isOpen else { return }
        guard isReady else { return pendingMoves += step }
        let count = entries.count
        guard count > 0 else { return }
        let next = selection + step
        selection = wrap ? ((next % count) + count) % count : min(max(next, 0), count - 1)
    }

    // MARK: Session

    private func open(_ step: Int) {
        guard let shortcut else { return }
        isOpen = true
        isReady = false
        commitWhenReady = false
        pendingMoves = step
        openedAt = NSEvent.mouseLocation
        Overlay.isPresenting = true

        // Esc cancels. It is only held while the switcher is open.
        let escape = Shortcut(key: 53, shortcut.modifiers)
        Hotkeys.shared.set("switcher.cancel", escape, overridesSystem: false) { [weak self] in self?.close() }
        Hotkeys.shared.set("switcher.cancelShifted", escape.shifted, overridesSystem: false) { [weak self] in self?.close() }

        // Letting go of the modifiers picks the selection. Polled rather than
        // observed: it needs no permission and works during secure input.
        let held = shortcut.cgFlags.subtracting(.maskShift)
        modifierTimer = .onMain(every: 1.0 / 120) { [weak self] in
            if !CGEventSource.flagsState(.combinedSessionState).contains(held) { self?.commit() }
        }

        session += 1
        apps = regularApps()
        // The window server answers at once, whatever the apps are doing.
        server = WindowServer.windows()
        frontWindow = currentWindow()
        answered = []

        list(apps, session: session)
        if apps.allSatisfy({ known[$0.processIdentifier] != nil }) {
            ready()
        } else {
            // Something is not known yet (an app just launched): give the apps
            // a moment to answer, then go with what there is.
            let opened = session
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.15))
                guard let self, self.session == opened else { return }
                self.ready()
            }
        }
    }

    /// The window the keyboard is in: the frontmost of the front app's real
    /// windows. The window server's own frontmost window for the app can be
    /// an invisible helper (Chrome and Electron apps keep several), which
    /// would make the first press land on the window already in front.
    private func currentWindow() -> CGWindowID? {
        guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let real = Set((known[front] ?? []).map(\.id))
        if let window = server.first(where: { $0.isOnScreen && $0.pid == front && real.contains($0.id) }) {
            return window.id
        }
        // Not known yet: what the history last heard from that app.
        let mine = Set(server.filter { $0.pid == front }.map(\.id))
        return WindowWatcher.shared.recent.first { mine.contains($0) }
    }

    /// Asks each app for its windows, off the main thread and each on its
    /// own: a busy app holds up only its own cards.
    private func list(_ apps: [NSRunningApplication], session: Int?) {
        let server = session == nil ? nil : self.server
        for pid in apps.map(\.processIdentifier) {
            Task { heard(pid, await AppWindows.listed(pid, from: server), session: session) }
        }
    }

    private func heard(_ pid: pid_t, _ windows: [AppWindow], session: Int?) {
        guard NSRunningApplication(processIdentifier: pid)?.isTerminated == false else { return }
        known[pid] = windows
        LivePreviews.remember(new: windows.map(\.id))
        guard let session, session == self.session, isOpen else { return }
        answered.insert(pid)
        if isReady {
            update()
        } else if apps.allSatisfy({ answered.contains($0.processIdentifier) }) {
            ready()
        }
    }

    /// The cards for what is known now: the window with the keyboard, then
    /// windows most recently brought forward first, then apps with no window.
    private func cards() -> [Entry] {
        let stacking = Dictionary(server.enumerated().map { ($1.id, $0) }) { first, _ in first }
        let history = Dictionary(WindowWatcher.shared.recent.enumerated().map { ($1, $0) }) { first, _ in first }
        var windows: [Entry] = []
        var windowless: [Entry] = []
        var seen: Set<CGWindowID> = []
        for app in apps {
            guard let list = known[app.processIdentifier] else { continue }
            let open = list.filter { stacking[$0.id] != nil && !closing.contains($0.id) && seen.insert($0.id).inserted }
            if open.isEmpty {
                // Finder always runs; it only earns a card when it has a window.
                if app.bundleIdentifier != "com.apple.finder" {
                    windowless.append(Entry(app: app, window: nil))
                }
            } else {
                windows += open.map { Entry(app: app, window: $0) }
            }
        }
        windows.sort { left, right in
            let a = history[left.window!.id] ?? Int.max, b = history[right.window!.id] ?? Int.max
            if a != b { return a < b }
            // Never focused since Spotlight started: front to back.
            return stacking[left.window!.id]! < stacking[right.window!.id]!
        }
        // The window with the keyboard leads even when it was never brought
        // forward (focus follows mouse gives the keyboard without raising),
        // so the first press goes to the window used before it.
        if let index = windows.firstIndex(where: { $0.window?.id == frontWindow }), index > 0 {
            windows.insert(windows.remove(at: index), at: 0)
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
        self.entries = entries
        // The first press moves off the window in front. If that window has
        // no card (a full-screen video, a panel), it lands on the first card.
        var moves = pendingMoves
        if entries.first?.window?.id != frontWindow || frontWindow == nil, moves > 0 { moves -= 1 }
        selection = ((moves % count) + count) % count
        isReady = true
        if commitWhenReady { return commit() }

        layout(on: NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0], moving: false)
    }

    /// Replaces the cards with what is known now, keeping the selection on
    /// the same card.
    private func update() {
        let selected = entries.indices.contains(selection) ? entries[selection].id : nil
        let new = cards()
        guard !new.isEmpty else { return close() }
        guard new.map(\.id) != entries.map(\.id) || new.map(\.title) != entries.map(\.title) else { return }
        entries = new
        selection = new.firstIndex { $0.id == selected } ?? min(selection, new.count - 1)
        guard !commitWhenReady else { return }
        layout(on: panel.screen ?? NSScreen.screens[0], moving: true)
    }

    private func layout(on screen: NSScreen, moving: Bool) {
        let visible = screen.visibleFrame, frame = screen.frame
        let room = CGSize(width: visible.width * 0.94 - 2 * Card.spacing, height: visible.height * 0.94 - 2 * Card.spacing)
        let grid = CardGrid.fit(entries.count, in: room), size = CardStage.slabSize(entries.count, grid)
        let slab = CGRect(x: visible.midX - frame.minX - size.width / 2, y: frame.maxY - visible.midY - size.height / 2, width: size.width, height: size.height)
        stage.set(entries.map(\.card), grid: grid, slab: slab, moving: moving)
        if !moving { panel.show(frame) }
    }

    private func commit() {
        guard isOpen else { return }
        guard isReady else {
            // Released before the cards were ready: a quick ⌘Tab. Switch as
            // soon as they are, without ever showing the panel.
            modifierTimer?.invalidate()
            return commitWhenReady = true
        }
        let entry = entries.indices.contains(selection) ? entries[selection] : nil
        close()
        guard let entry else { return }
        WindowActions.activate(entry.app, window: entry.window)
    }

    private func close() {
        guard isOpen else { return }
        isOpen = false
        Overlay.isPresenting = false
        session += 1
        modifierTimer?.invalidate()
        repeatTimer?.invalidate()
        Hotkeys.shared.remove("switcher.cancel")
        Hotkeys.shared.remove("switcher.cancelShifted")
        panel.orderOut(nil)
        closing = []
        stage.previews.stop()
    }

    // MARK: Pointer

    private func hover(_ id: Int) {
        // A card that appears under a resting pointer is not a choice.
        let pointer = NSEvent.mouseLocation
        guard hypot(pointer.x - openedAt.x, pointer.y - openedAt.y) > 2, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        openedAt = NSPoint(x: -1e6, y: -1e6)
        selection = index
    }

    private func pick(_ id: Int) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        selection = index
        commit()
    }

    /// The ✕ closes a window, or quits an app that has none. Its card goes at once; if the app keeps the window (it
    /// may ask first), the card is back a second later.
    private func closeCard(_ id: Int) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        guard let window = entry.window else { return _ = entry.app.terminate() }
        closing.insert(window.id)
        WindowActions.close(window)
        update()
        // Cards moving under the pointer aren't a choice either.
        openedAt = NSEvent.mouseLocation
        let opened = session
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1024))
            guard let self, self.session == opened, self.closing.remove(window.id) != nil else { return }
            self.server = WindowServer.windows()
            self.list([entry.app], session: opened)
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
