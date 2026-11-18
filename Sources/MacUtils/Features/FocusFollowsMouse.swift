import AppKit

/// The window under the pointer gets the keyboard, once the pointer has
/// rested on it for a moment. Optionally it is brought to the front as well.
final class FocusFollowsMouse: Feature {
    static let shared = FocusFollowsMouse()
    let setting = Pref.focusFollowsMouse

    private var monitor: Any?
    private var pending: DispatchWorkItem?
    private var observer: NSObjectProtocol?
    /// The window last given focus, so resting on it again does nothing.
    private var last: CGWindowID?

    func start() {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in self?.moved() }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.last = nil }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        monitor = nil
        observer = nil
        pending?.cancel()
    }

    private func moved() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settle() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Pref.double(Pref.focusFollowsMouseDelay), execute: work)
    }

    /// The pointer has stopped: focus what it stopped on.
    private func settle() {
        // Mid-drag or mid-shortcut is no time to move the keyboard.
        guard NSEvent.pressedMouseButtons == 0,
              NSEvent.modifierFlags.intersection(Shortcut.modifierMask).isEmpty
        else { return }
        let point = NSEvent.mouseLocation.flipped
        // The topmost thing under the pointer must be an ordinary window:
        // not the Dock, the menu bar, a menu or one of MacUtils' panels.
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        guard number > 0, let target = WindowServer.windows(onScreenOnly: true).first(where: { $0.id == number }),
              target.bounds.contains(point), target.id != last,
              let app = NSRunningApplication(processIdentifier: target.pid), app.activationPolicy == .regular
        else { return }
        let front = NSWorkspace.shared.frontmostApplication
        let focused = front.flatMap { AXUIElement.application($0.processIdentifier).element(kAXFocusedWindowAttribute) }
        // Already there, or the app in front is in the middle of a sheet or
        // dialog that should not lose the keyboard.
        guard focused?.windowID != target.id else { return last = target.id }
        if let subrole = focused?.subrole, subrole == kAXSystemDialogSubrole || focused?.value(kAXModalAttribute) == true {
            return
        }
        last = target.id
        if Pref.bool(Pref.focusFollowsMouseRaise) {
            WindowActions.focus(AppWindow(
                id: target.id, pid: target.pid, title: "", isMinimized: false, hiddenSpace: nil, element: nil))
        } else {
            WindowActions.focusWithoutRaising(target.id, pid: target.pid)
        }
    }
}
