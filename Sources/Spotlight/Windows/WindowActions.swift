import AppKit
import Private

/// Bringing windows forward and closing them, for windows anywhere.
nonisolated enum WindowActions {
    /// Brings one window to the front and gives it the keyboard, travelling to
    /// its Space first if need be.
    @MainActor static func focus(_ window: AppWindow) {
        // The history learns of the switch now, not from the app's focus
        // reports, which pass through its previous window first.
        WindowWatcher.shared.expect(window.id, pid: window.pid)
        if let space = window.hiddenSpace {
            let travelling = SpaceSwitcher.shared.travel(to: space) { bringForward(window) }
            if travelling { return }
        }
        bringForward(window)
    }

    /// Accessibility calls wait on the app, which may be busy: never on the
    /// main thread.
    private static let queue = DispatchQueue(label: "window actions", qos: .userInteractive)

    /// Brings an app forward: its most recent window if it has one.
    @MainActor static func activate(_ app: NSRunningApplication, window: AppWindow?) {
        if let window {
            focus(window)
        } else {
            if app.isHidden { app.unhide() }
            front(app.processIdentifier, window: 0)
            app.activate()
        }
    }

    /// The window with the keyboard, in whichever app is in front.
    static func focusedWindow() -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElement.application(app.processIdentifier)
        if let window = element.element(kAXFocusedWindowAttribute) { return window }
        return element.element(kAXMainWindowAttribute)
    }

    /// Runs accessibility work off the main thread, in order.
    static func async(_ work: @escaping @Sendable () -> Void) { queue.async(execute: work) }

    /// Clicks a window's close button, so the app gets to ask about unsaved
    /// changes as it would for a real click.
    @MainActor static func close(_ window: AppWindow) {
        guard let element = window.element ?? AXUIElement.window(window.id, pid: window.pid) else { return }
        let press = { _ = element.element(kAXCloseButtonAttribute)?.perform(kAXPressAction) }
        if element.isFullScreen {
            // A full-screen window's close button is disabled.
            element.set("AXFullScreen", kCFBooleanFalse)
            Task {
                try? await Task.sleep(for: .seconds(1))
                press()
            }
        } else {
            press()
        }
    }

    /// Gives a window the keyboard without bringing it in front of the others.
    static func focusWithoutRaising(_ window: CGWindowID, pid: pid_t) {
        queue.async {
            var process = ProcessSerialNumber()
            guard SPGetProcessForPID(pid, &process) == noErr else { return }
            let front = NSWorkspace.shared.frontmostApplication
            if front?.processIdentifier == pid,
               let current = AXUIElement.application(pid).element(kAXFocusedWindowAttribute)?.windowID {
                // Within one app the old window has to be told it lost the
                // keyboard before the new one is told it gained it.
                post(&process, keyState(current, gained: false))
                Thread.sleep(forTimeInterval: 0.04)
                post(&process, keyState(window, gained: true))
            } else {
                _ = _SLPSSetFrontProcessWithOptions(&process, window, 0x400)
                post(&process, keyState(window, gained: true))
            }
        }
    }

    private static func bringForward(_ window: AppWindow) {
        let id = window.id, pid = window.pid
        queue.async {
            guard let app = NSRunningApplication(processIdentifier: pid) else { return }
            if app.isHidden { app.unhide() }
            // A window on another Space was listed without its element; once
            // there, the app lists it.
            let element = window.element ?? AXUIElement.window(id, pid: pid)
            if element?.isMinimized == true { element?.set(kAXMinimizedAttribute, kCFBooleanFalse) }
            raise(id, pid: pid, element: element, app: app)
            // An app being activated brings its own last window forward too,
            // sometimes after this one (Finder does): with several windows of
            // one app, the one asked for could lose. Check, and raise again.
            for delay in [0.05, 0.1, 0.15, 0.25] {
                Thread.sleep(forTimeInterval: delay)
                let top = WindowServer.windows(onScreenOnly: true).first { $0.pid == pid }?.id
                if top == id || top == nil { break }
                raise(id, pid: pid, element: element, app: app)
            }
        }
    }

    private static func raise(_ id: CGWindowID, pid: pid_t, element: AXUIElement?, app: NSRunningApplication) {
        if let element {
            front(pid, window: id)
            element.perform(kAXRaiseAction)
            element.set(kAXMainAttribute, kCFBooleanTrue)
        } else {
            // No element to raise (the app turns accessibility away): made
            // frontmost at that window alone, the app is in front with the
            // window left behind the others. Activated the way an app is
            // switched to, its windows come forward, then that one on top.
            front(pid, window: 0)
            app.activate()
            front(pid, window: id)
        }
    }

    /// Makes a process frontmost with one of its windows on top. Unlike
    /// `NSRunningApplication.activate`, this works from a background app and
    /// raises only the window asked for.
    private static func front(_ pid: pid_t, window: CGWindowID) {
        var process = ProcessSerialNumber()
        guard SPGetProcessForPID(pid, &process) == noErr else { return }
        _ = _SLPSSetFrontProcessWithOptions(&process, window, 0x200)
        guard window != 0 else { return }
        // The window server's own "this window was clicked" record, down then
        // up, aimed far outside any window so nothing under it is pressed.
        var record = [UInt8](repeating: 0, count: 0x100)
        record[0x04] = 0xf8
        record[0x3a] = 0x10
        write(window, to: &record, at: 0x3c)
        write(CGPoint(x: 300_000, y: 300_000), to: &record, at: 0x20)
        for phase: UInt8 in [0x01, 0x02] {
            record[0x08] = phase
            post(&process, record)
        }
    }

    private static func keyState(_ window: CGWindowID, gained: Bool) -> [UInt8] {
        var record = [UInt8](repeating: 0, count: 0x100)
        record[0x04] = 0xf8
        record[0x08] = 0x0d
        record[0x8a] = gained ? 0x01 : 0x02
        write(window, to: &record, at: 0x3c)
        return record
    }

    private static func post(_ process: inout ProcessSerialNumber, _ record: [UInt8]) {
        var record = record
        _ = SLPSPostEventRecordTo(&process, &record)
    }

    private static func write<T>(_ value: T, to record: inout [UInt8], at offset: Int) {
        withUnsafeBytes(of: value) { bytes in
            for (index, byte) in bytes.enumerated() { record[offset + index] = byte }
        }
    }
}
