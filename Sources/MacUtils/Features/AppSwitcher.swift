import AppKit
import SwiftUI

/// The ⌘Tab switcher: one card per app, each a live picture of the app's most
/// recent window. Tab moves forward, ⇧Tab back, letting go of the modifier
/// switches, Esc cancels.
final class AppSwitcher: Feature {
    static let shared = AppSwitcher()
    let setting = Pref.switcher

    private let model = SwitcherModel()
    private lazy var panel = OverlayPanel(level: .popUpMenu) { SwitcherView(model: model) }

    /// Apps by how recently they were frontmost.
    private var recent: [pid_t] = []
    private var observers: [NSObjectProtocol] = []

    private var shortcut: Shortcut?
    private var isOpen = false
    /// The windows have been listed and the cards are final.
    private var isReady = false
    private var commitWhenReady = false
    /// Tab presses that arrived before the cards were ready.
    private var pendingMoves = 0
    private var openedAt = NSPoint.zero
    private var modifierTimer: Timer?
    private var repeatTimer: Timer?

    func start() {
        model.onPick = { [weak self] index in self?.pick(index) }
        model.onQuit = { [weak self] index in self?.quit(index) }
        model.onHover = { [weak self] index in self?.hover(index) }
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
            },
            // The app being left is pictured as it was, for the next ⌘Tab.
            center.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) {
                note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                LivePreviews.remember([app.processIdentifier])
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.recent.removeAll { $0 == app.processIdentifier }
                self?.remove(app.processIdentifier)
            },
        ]
        _ = panel  // Built now: the first render of a SwiftUI panel is slow.
        LivePreviews.remember(
            NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier),
            mainWindows: true)
        refresh()
    }

    func stop() {
        close()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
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

        let apps = orderedApps()
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        DispatchQueue.global(qos: .userInteractive).async {
            // Asking every app for its windows takes a few milliseconds each,
            // and far longer for a hung one: off the main thread, in parallel.
            let server = WindowServer.windows()
            let visible = WindowServer.visibleSpaces()
            var windows = [[AppWindow]](repeating: [], count: apps.count)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: apps.count) { index in
                let list = AppWindows.list(apps[index].processIdentifier, from: server, visible: visible)
                lock.withLock { windows[index] = list }
            }
            DispatchQueue.main.async { self.ready(apps, windows, frontmost: frontmost) }
        }
    }

    private func ready(_ apps: [NSRunningApplication], _ windows: [[AppWindow]], frontmost: pid_t?) {
        guard isOpen, !isReady else { return }
        model.entries = zip(apps, windows).compactMap { app, windows in
            // Finder always runs; it only earns a card when it has a window.
            if app.bundleIdentifier == "com.apple.finder", windows.isEmpty { return nil }
            return SwitcherModel.Entry(app: app, window: windows.first)
        }
        let count = model.entries.count
        guard count > 0 else { return close() }
        // The first press moves off the frontmost app. If that app has no
        // card, the first press lands on the first card instead.
        var moves = pendingMoves
        if model.entries.first?.id != frontmost, moves > 0 { moves -= 1 }
        model.selection = ((moves % count) + count) % count
        isReady = true
        if commitWhenReady { return commit() }

        let screen = NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        let room = area.width * 0.94 - Grid.inset
        model.columns = max(1, min(count, Int((room + Card.spacing) / (Card.width + Card.spacing))))
        let size = model.size
        panel.show(NSRect(
            x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height))
        model.previews.start(model.entries.compactMap { $0.window?.id })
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
        if let entry { WindowActions.activate(entry.app, window: entry.window) }
    }

    private func close() {
        guard isOpen else { return }
        isOpen = false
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

    private func quit(_ index: Int) {
        guard model.entries.indices.contains(index) else { return }
        // The card goes when the app has actually quit: it may ask first.
        model.entries[index].app.terminate()
    }

    private func remove(_ pid: pid_t) {
        guard isOpen, isReady, let index = model.entries.firstIndex(where: { $0.id == pid }) else { return }
        model.entries.remove(at: index)
        guard !model.entries.isEmpty else { return close() }
        if model.selection > index || model.selection >= model.entries.count { model.selection -= 1 }
        model.columns = min(model.columns, model.entries.count)
        let size = model.size
        panel.show(NSRect(
            x: panel.frame.midX - size.width / 2, y: panel.frame.midY - size.height / 2,
            width: size.width, height: size.height))
    }

    // MARK: Apps

    private func orderedApps() -> [NSRunningApplication] {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        var rank: [pid_t: Int] = [:]
        for (index, pid) in recent.enumerated() { rank[pid] = index }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier { rank[front] = -1 }
        return apps.sorted {
            let left = rank[$0.processIdentifier] ?? Int.max, right = rank[$1.processIdentifier] ?? Int.max
            if left != right { return left < right }
            return ($0.launchDate ?? .distantPast) > ($1.launchDate ?? .distantPast)
        }
    }
}

final class SwitcherModel: ObservableObject {
    struct Entry: Identifiable {
        let app: NSRunningApplication
        let window: AppWindow?
        var id: pid_t { app.processIdentifier }
    }

    @Published var entries: [Entry] = []
    @Published var selection = 0
    @Published var columns = 1
    let previews = LivePreviews()

    var onPick: (Int) -> Void = { _ in }
    var onQuit: (Int) -> Void = { _ in }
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
                                title: entry.app.localizedName ?? "",
                                isSelected: index == model.selection,
                                onHover: { if $0 { model.onHover(index) } },
                                onClick: { model.onPick(index) },
                                onClose: { model.onQuit(index) }
                            )
                            .id(entry.id)
                        }
                    }
                }
            }
        }
    }
}
