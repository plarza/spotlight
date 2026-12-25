import AppKit
import SwiftUI

/// Hover a Dock icon to see that app's windows, from every Space. Click a
/// card to go to that window; the ✕ closes it.
final class DockPreview: Feature {
    static let shared = DockPreview()
    let setting = Pref.dockPreview

    private let stage = CardStage()
    private lazy var panel = OverlayPanel { CardStageView(stage: stage) }
    private var windows: [AppWindow] = []

    private var monitor: Any?
    private var pointer: Int?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var lastLook = Date.distantPast

    /// The app whose windows are showing, and where its icon is.
    private var shown: (pid: pid_t, tile: CGRect)?
    /// The icon the pointer is resting on, waiting out the delay.
    private var pending: (pid: pid_t, task: Task<Void, Never>)?
    private var hide: Task<Void, Never>?
    private var pointerReachedPanel = false

    func start() {
        stage.onPick = { [weak self] id in self?.windows.first { Int($0.id) == id }.map { self?.pick($0) } }
        stage.onClose = { [weak self] id in self?.windows.first { Int($0.id) == id }.map { self?.close($0) } }
        // Thirty looks a second at most, while the pointer moves.
        pointer = PointerWatch.shared.add { [weak self] _ in
            guard let self, Date().timeIntervalSince(self.lastLook) > 1.0 / 40 else { return }
            self.look()
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            // A click anywhere else, the Dock included, ends the preview.
            self?.dismiss()
        }
        let center = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.willSleepNotification].map {
            center.observe($0) { [weak self] _ in self?.dismiss() }
        }
    }

    func stop() {
        dismiss()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let pointer { PointerWatch.shared.remove(pointer) }
        pointer = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
    }

    // MARK: Hover

    /// Works out what the pointer is over and what should follow from it.
    private func look() {
        lastLook = Date()
        let pointer = NSEvent.mouseLocation
        if shown != nil, glassFrame.insetBy(dx: -6, dy: -6).contains(pointer) {
            pointerReachedPanel = true
            return stay()
        }
        let point = pointer.flipped
        let tile = Dock.isNear(point) ? Dock.tile(at: point) : nil
        if let app = tile?.app, let tile {
            let pid = app.processIdentifier
            if shown?.pid == pid { return stay() }
            guard pending?.pid != pid else { return }
            cancelPending()
            // Moving along the Dock with a preview open switches quickly.
            let delay = shown == nil ? Pref.dockPreviewDelay.value : 0.1
            pending = (pid, Task { [weak self] in
                guard (try? await Task.sleep(for: .seconds(delay))) != nil else { return }
                self?.open(pid, tile: tile.frame)
            })
            watch()
        } else {
            cancelPending()
            guard let shown else { return stopWatching() }
            // On the way from the icon up to the panel the pointer crosses a
            // gap; it only counts as leaving once it is outside that too.
            if !pointerReachedPanel, corridor(from: shown.tile).contains(pointer) { return stay() }
            leave()
        }
    }

    private func stay() {
        hide?.cancel()
        hide = nil
    }

    private func leave() {
        guard hide == nil else { return }
        hide = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
            self?.dismiss()
        }
    }

    private func cancelPending() {
        pending?.task.cancel()
        pending = nil
    }

    /// While a preview is open or about to be, the pointer is checked on a
    /// timer: moves over Spotlight's own panel never reach the global monitor.
    private func watch() {
        guard timer == nil else { return }
        timer = .onMain(every: 1.0 / 30) { [weak self] in self?.look() }
    }

    private func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Panel

    private func open(_ pid: pid_t, tile: CGRect) {
        pending = nil
        Task {
            let windows = await AppWindows.listed(pid)
            // The pointer may have moved on while the windows were listed.
            guard Dock.tile(at: NSEvent.mouseLocation.flipped)?.app?.processIdentifier == pid else { return }
            show(windows, pid: pid, tile: tile)
        }
    }

    private func show(_ windows: [AppWindow], pid: pid_t, tile: CGRect) {
        guard !windows.isEmpty else { return dismiss() }
        stay()
        // Over another icon with a preview up: the slab goes there.
        let moving = shown != nil && panel.isVisible
        if shown?.pid != pid { pointerReachedPanel = false }
        shown = (pid, tile)
        self.windows = windows

        let edge = Dock.edge, anchor = tile.flipped
        let screen = NSScreen.containing(anchor.center) ?? NSScreen.screens[0]
        let visible = screen.visibleFrame, bounds = screen.frame
        // A bottom Dock gets rows of cards, a side Dock a column, or more when one isn't enough.
        var room = CGSize(width: visible.width - 48, height: visible.height * 0.75)
        if edge != .bottom { room = CGSize(width: visible.width * 0.5, height: visible.height - 48) }
        var grid = CardGrid.fit(windows.count, in: room)
        if edge != .bottom {
            let most = max(1, Int((room.height + Card.spacing) / (Card.size(1).height + Card.spacing)))
            grid = CardGrid.fit(windows.count, in: room, most: (windows.count + most - 1) / most)
        }
        let size = CardStage.slabSize(windows.count, grid), gap: CGFloat = 6
        var origin: NSPoint
        switch edge {
        case .bottom: origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + gap)
        case .left: origin = NSPoint(x: anchor.maxX + gap, y: anchor.midY - size.height / 2)
        case .right: origin = NSPoint(x: anchor.minX - gap - size.width, y: anchor.midY - size.height / 2)
        }
        origin.x = min(max(origin.x, bounds.minX + 8), bounds.maxX - 8 - size.width)
        origin.y = min(max(origin.y, bounds.minY + 8), bounds.maxY - 8 - size.height)
        glassFrame = NSRect(origin: origin, size: size)
        let icon = NSRunningApplication(processIdentifier: pid)?.icon, name = NSRunningApplication(processIdentifier: pid)?.localizedName
        stage.set(windows.map { CardStage.Entry(id: Int($0.id), window: $0, icon: icon, title: WindowTitles.display($0.title, app: name)) }, grid: grid,
                  slab: CGRect(x: origin.x - bounds.minX, y: bounds.maxY - origin.y - size.height, width: size.width, height: size.height), moving: moving && panel.frame == bounds)
        panel.show(bounds)
        if Pref.dockPreviewKeepDock.value { Dock.hold() }
        watch()
    }

    private func dismiss() {
        cancelPending()
        stay()
        stopWatching()
        guard shown != nil else { return }
        shown = nil
        panel.orderOut(nil)
        stage.previews.stop()
        Dock.release()
    }

    /// The slab, on the screen.
    private var glassFrame = NSRect.zero

    /// The strip between an icon and the panel above (or beside) it.
    private func corridor(from tile: CGRect) -> NSRect {
        let icon = tile.flipped.insetBy(dx: -12, dy: -12)
        let glass = glassFrame
        switch Dock.edge {
        case .bottom: return NSRect(x: icon.minX, y: icon.minY, width: icon.width, height: glass.minY - icon.minY)
        case .left: return NSRect(x: icon.minX, y: icon.minY, width: glass.minX - icon.minX, height: icon.height)
        case .right: return NSRect(x: glass.maxX, y: icon.minY, width: icon.maxX - glass.maxX, height: icon.height)
        }
    }

    // MARK: Cards

    private func pick(_ window: AppWindow) {
        dismiss()
        // The Dock goes back to auto-hiding first: a window brought forward
        // while the Dock is pinned open gets squeezed to make room for it.
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            WindowActions.focus(window)
        }
    }

    private func close(_ window: AppWindow) {
        guard let shown else { return }
        let pid = shown.pid, left = windows.filter { $0.id != window.id }
        WindowActions.close(window)
        // The others close up at once.
        if left.isEmpty { panel.orderOut(nil) } else { show(left, pid: pid, tile: shown.tile) }
        // The app may refuse (unsaved changes): look again once it has had
        // time to answer, and show what is really there.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            let windows = await AppWindows.listed(pid)
            guard let self, let shown = self.shown, shown.pid == pid else { return }
            self.show(windows, pid: pid, tile: shown.tile)
        }
    }
}
