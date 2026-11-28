import AppKit

/// The window under the pointer gets the keyboard, once the pointer has
/// rested on it for a moment. Optionally it is brought to the front as well.
final class FocusFollowsMouse: Feature {
    static let shared = FocusFollowsMouse()
    let setting = Pref.focusFollowsMouse

    private var monitor: Any?
    private var pointer: Int?
    private var observer: NSObjectProtocol?
    /// Fires once the pointer has rested for the delay. One timer, moved
    /// on every movement: nothing is made per mouse event.
    private var timer: Timer?
    /// The window last given focus, so resting on it again does nothing.
    private var last: CGWindowID?

    func start() {
        let timer = Timer(fire: .distantFuture, interval: 0, repeats: false) { [weak self] _ in self?.settle() }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        pointer = PointerWatch.shared.add { [weak self] _ in
            self?.timer?.fireDate = Date().addingTimeInterval(Pref.double(Pref.focusFollowsMouseDelay))
        }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            // A click may have moved the keyboard elsewhere: the window
            // under the pointer is no longer known to have it.
            self?.last = nil
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.last = nil }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let pointer { PointerWatch.shared.remove(pointer) }
        pointer = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        monitor = nil
        observer = nil
        timer?.invalidate()
        timer = nil
    }

    /// The pointer has stopped: focus what it stopped on.
    private func settle() {
        // Mid-drag or mid-shortcut is no time to move the keyboard, nor while
        // a Spotlight panel (the launcher, the switcher) is being used.
        guard NSEvent.pressedMouseButtons == 0, !Overlay.isPresenting,
              NSEvent.modifierFlags.intersection(Shortcut.modifierMask).isEmpty
        else { return }
        let point = NSEvent.mouseLocation.flipped
        // The topmost thing under the pointer must be an ordinary window:
        // not the Dock, the menu bar, a menu or one of Spotlight's panels.
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        // Resting on the window that already has the keyboard is the usual
        // case: it costs nothing.
        guard number > 0, CGWindowID(number) != last, let target = WindowServer.window(CGWindowID(number)),
              target.bounds.contains(point),
              let app = NSRunningApplication(processIdentifier: target.pid), app.activationPolicy == .regular
        else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let raise = Pref.bool(Pref.focusFollowsMouseRaise)
        // Asking the app in front waits on it: never on the main thread.
        WindowActions.async { [weak self] in
            let focused = front.flatMap { AXUIElement.application($0).element(kAXFocusedWindowAttribute) }
            // Already there, or the app in front is in the middle of a sheet
            // or dialog that should not lose the keyboard.
            if focused?.windowID == target.id {
                DispatchQueue.main.async { self?.last = target.id }
                return
            }
            if focused?.subrole == kAXSystemDialogSubrole || focused?.value(kAXModalAttribute) == true { return }
            DispatchQueue.main.async {
                // The pointer may have moved on, or a panel opened, meanwhile.
                guard let self, !Overlay.isPresenting else { return }
                self.last = target.id
                if raise {
                    WindowActions.focus(AppWindow(id: target.id, pid: target.pid, title: "", hiddenSpace: nil, element: nil))
                } else {
                    WindowActions.focusWithoutRaising(target.id, pid: target.pid)
                }
            }
        }
    }
}
