import AppKit
import SwiftUI

/// Hover a Dock icon to see that app's windows, from every Space. Click a
/// card to go to that window; the ✕ closes it.
final class DockPreview: Feature {
    static let shared = DockPreview()
    let setting = Pref.dockPreview

    private let model = DockPreviewModel()
    private lazy var panel = OverlayPanel { DockPreviewView(model: model, previews: model.previews) }

    private var monitor: Any?
    private var pointer: Int?
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var lastLook = Date.distantPast

    /// The app whose windows are showing, and where its icon is.
    private var shown: (pid: pid_t, tile: CGRect)?
    /// The icon the pointer is resting on, waiting out the delay.
    private var pending: (pid: pid_t, work: DispatchWorkItem)?
    private var hide: DispatchWorkItem?
    private var pointerReachedPanel = false

    func start() {
        model.onPick = { [weak self] window in self?.pick(window) }
        model.onClose = { [weak self] window in self?.close(window) }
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
            center.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in self?.dismiss() }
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
            let work = DispatchWorkItem { [weak self] in self?.open(pid, tile: tile.frame) }
            pending = (pid, work)
            // Moving along the Dock with a preview open switches quickly.
            let delay = shown == nil ? Pref.double(Pref.dockPreviewDelay) : 0.1
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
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
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func cancelPending() {
        pending?.work.cancel()
        pending = nil
    }

    /// While a preview is open or about to be, the pointer is checked on a
    /// timer: moves over Spotlight's own panel never reach the global monitor.
    private func watch() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.look() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopWatching() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: Panel

    private func open(_ pid: pid_t, tile: CGRect) {
        pending = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let windows = AppWindows.list(pid)
            DispatchQueue.main.async {
                // The pointer may have moved on while the windows were listed.
                guard Dock.tile(at: NSEvent.mouseLocation.flipped)?.app?.processIdentifier == pid else { return }
                self.show(windows, pid: pid, tile: tile)
            }
        }
    }

    private func show(_ windows: [AppWindow], pid: pid_t, tile: CGRect) {
        guard !windows.isEmpty else { return dismiss() }
        stay()
        shown = (pid, tile)
        pointerReachedPanel = false
        model.windows = windows
        model.icon = NSRunningApplication(processIdentifier: pid)?.icon

        let edge = Dock.edge
        let anchor = tile.flipped
        let screen = (NSScreen.containing(anchor.center) ?? NSScreen.screens[0]).visibleFrame
        // A bottom Dock gets a row of cards, a side Dock a column.
        let room = (edge == .bottom ? screen.width : screen.height) - 2 * Grid.inset
        let most = max(1, Int((room + Card.spacing) / ((edge == .bottom ? Card.width : Card.height) + Card.spacing)))
        if edge == .bottom {
            model.columns = min(windows.count, most)
        } else {
            model.columns = (windows.count + most - 1) / most
        }
        let rows = (windows.count + model.columns - 1) / model.columns
        let size = Grid.size(columns: model.columns, rows: rows)
        // The glass sits a few points off the Dock; its margin overlaps it.
        let gap = 6 - Grid.margin
        var origin: NSPoint
        switch edge {
        case .bottom: origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.maxY + gap)
        case .left: origin = NSPoint(x: anchor.maxX + gap, y: anchor.midY - size.height / 2)
        case .right: origin = NSPoint(x: anchor.minX - gap - size.width, y: anchor.midY - size.height / 2)
        }
        let bounds = NSScreen.containing(anchor.center)?.frame ?? screen
        origin.x = min(max(origin.x, bounds.minX - Grid.margin + 8), bounds.maxX + Grid.margin - 8 - size.width)
        origin.y = min(max(origin.y, bounds.minY - Grid.margin + 8), bounds.maxY + Grid.margin - 8 - size.height)
        panel.show(NSRect(origin: origin, size: size))
        model.previews.start(windows.map(\.id))
        if Pref.bool(Pref.dockPreviewKeepDock) { Dock.hold() }
        watch()
    }

    private func dismiss() {
        cancelPending()
        stay()
        stopWatching()
        guard shown != nil else { return }
        shown = nil
        panel.orderOut(nil)
        model.previews.stop()
        Dock.release()
    }

    /// The visible slab, without the transparent margin around it.
    private var glassFrame: NSRect { panel.frame.insetBy(dx: Grid.margin, dy: Grid.margin) }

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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { WindowActions.focus(window) }
    }

    private func close(_ window: AppWindow) {
        guard let pid = shown?.pid else { return }
        WindowActions.close(window)
        model.windows.removeAll { $0.id == window.id }
        // The app may refuse (unsaved changes): look again once it has had
        // time to answer, and show what is really there.
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.8) { [weak self] in
            // Listing asks the app: off the main thread.
            let windows = AppWindows.list(pid)
            DispatchQueue.main.async {
                guard let self, let shown = self.shown, shown.pid == pid else { return }
                self.show(windows, pid: pid, tile: shown.tile)
            }
        }
        if model.windows.isEmpty { panel.orderOut(nil) }
    }
}

final class DockPreviewModel: ObservableObject {
    @Published var windows: [AppWindow] = []
    @Published var columns = 1
    var icon: NSImage?
    let previews = LivePreviews()
    var onPick: (AppWindow) -> Void = { _ in }
    var onClose: (AppWindow) -> Void = { _ in }
}

struct DockPreviewView: View {
    @ObservedObject var model: DockPreviewModel
    @ObservedObject var previews: LivePreviews

    var body: some View {
        GlassPanel {
            VStack(spacing: Card.spacing) {
                ForEach(Grid.rows(model.windows.count, columns: model.columns), id: \.lowerBound) { row in
                    HStack(spacing: Card.spacing) {
                        ForEach(model.windows[row]) { window in
                            Card(
                                image: previews.images[window.id],
                                icon: model.icon,
                                title: WindowTitles.display(window.title, app: NSRunningApplication(processIdentifier: window.pid)?.localizedName),
                                isSelected: false,
                                onHover: { _ in },
                                onClick: { model.onPick(window) },
                                onClose: { model.onClose(window) }
                            )
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
