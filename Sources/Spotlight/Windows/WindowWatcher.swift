import AppKit
import ApplicationServices

/// Watches every app's windows through accessibility, once, for everything in
/// Spotlight that cares: which window was used last (the switcher's order),
/// windows opening and closing (the switcher's cards, quit on close).
///
/// The observers run on a thread of their own: asking a hung app anything
/// can take as long as its timeout, and nothing here may hold up the main
/// thread. Events are handed to listeners on the main thread.
final class WindowWatcher: @unchecked Sendable {
    static let shared = WindowWatcher()

    enum Event {
        /// A window of the app in front got the keyboard.
        case focused(pid_t, CGWindowID)
        /// A window opened, closed, was minimized or brought back.
        case changed(pid_t)
        /// A window was destroyed.
        case closed(pid_t)
    }

    private let lock = NSLock()
    /// Windows by how recently they had the keyboard, most recent first.
    private var order: [CGWindowID] = []
    /// A switch Spotlight just made: until the deadline, the app's focus
    /// reports about other windows are the switch's own noise (the app
    /// passing through its previous key window), not the person's choice.
    private var expected: (pid: pid_t, window: CGWindowID, until: Date)?

    private var users = 0
    private var listeners: [Int: (Event) -> Void] = [:]
    private var nextListener = 0

    /// The watching thread's run loop.
    private var runLoop: CFRunLoop?
    private var observers: [pid_t: AXObserver] = [:]
    private var workspace: [NSObjectProtocol] = []
    private var thread: Thread?

    /// Window ids, most recently used first.
    var recent: [CGWindowID] { lock.withLock { order } }

    // MARK: Users

    /// Starts watching (if nobody else has) and adds a listener. Returns a
    /// token for `stop`.
    func start(_ listener: @escaping (Event) -> Void) -> Int {
        let token = nextListener
        nextListener += 1
        listeners[token] = listener
        users += 1
        if users == 1 { begin() }
        return token
    }

    func stop(_ token: Int) {
        guard listeners.removeValue(forKey: token) != nil else { return }
        users -= 1
        if users == 0 { end() }
    }

    /// Puts a window at the front of the history.
    func touch(_ window: CGWindowID) {
        lock.withLock { touchLocked(window) }
    }

    /// Spotlight is about to bring `window` forward: it goes to the front of
    /// the history now, and the app's reports of passing focus through other
    /// windows on the way are ignored for a moment.
    func expect(_ window: CGWindowID, pid: pid_t) {
        lock.withLock {
            expected = (pid, window, Date().addingTimeInterval(1.2))
            touchLocked(window)
        }
    }

    private func touchLocked(_ window: CGWindowID) {
        if order.first == window { return }
        order.removeAll { $0 == window }
        order.insert(window, at: 0)
        if order.count > 400 { order.removeLast(order.count - 400) }
    }

    private func begin() {
        // Until something is heard, the windows on screen, front to back.
        let onScreen = WindowServer.windows(onScreenOnly: true).map(\.id)
        lock.withLock { order = onScreen }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.runLoop = CFRunLoopGetCurrent()
            // A run loop with nothing in it returns at once.
            RunLoop.current.add(NSMachPort(), forMode: .default)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "window watcher"
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()
        self.thread = thread

        let center = NSWorkspace.shared.notificationCenter
        workspace = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                self?.perform { self?.watch(pid); self?.heardFocus(in: pid) }
            },
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                // An app is not ready to be watched the instant it launches.
                for delay in [0.5, 2.0, 5.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self?.perform { self?.watch(pid) } }
                }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                self?.perform { self?.unwatch(pid) }
                self?.emit(.closed(pid))
            },
        ]
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map(\.processIdentifier)
        perform { [weak self] in apps.forEach { self?.watch($0) } }
    }

    private func end() {
        workspace.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspace = []
        perform { [weak self] in
            guard let self else { return }
            self.observers.keys.forEach(self.unwatch)
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        runLoop = nil
        thread = nil
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [weak self] in
            self?.listeners.values.forEach { $0(event) }
        }
    }

    // MARK: On the watching thread

    private func perform(_ work: @escaping () -> Void) {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, work)
        CFRunLoopWakeUp(runLoop)
    }

    private static let appNotifications = [
        kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowCreatedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    private func watch(_ pid: pid_t) {
        guard observers[pid] == nil, pid != ProcessInfo.processInfo.processIdentifier,
              NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular
        else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, context in
            let watcher = Unmanaged<WindowWatcher>.fromOpaque(context!).takeUnretainedValue()
            watcher.heard(notification as String, element)
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let observer = created else { return }
        let app = AXUIElement.application(pid)
        // An app still starting up does not answer yet; it is watched again
        // when it is first activated.
        guard AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, context)
            == .success
        else { return }
        for name in Self.appNotifications.dropFirst() {
            AXObserverAddNotification(observer, app, name as CFString, context)
        }
        observers[pid] = observer
        CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
        for window in app.windows where window.isRealWindow { follow(window, with: observer) }
    }

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    /// Asks to hear when a window goes away.
    private func follow(_ window: AXUIElement, with observer: AXObserver) {
        AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, context)
    }

    private func unwatch(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    private func heard(_ notification: String, _ element: AXUIElement) {
        let pid = element.pid
        switch notification {
        case kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification:
            heardFocus(of: element, pid: pid)
        case kAXWindowCreatedNotification:
            AXUIElementSetMessagingTimeout(element, 0.3)
            // A window says what kind it is a moment after it appears. Only
            // real windows are followed, so a popover closing is never taken
            // for an app's last window going.
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.perform {
                    guard let self, let observer = self.observers[pid], element.isRealWindow else { return }
                    self.follow(element, with: observer)
                }
            }
            emit(.changed(pid))
        case kAXUIElementDestroyedNotification:
            emit(.closed(pid))
        default:
            emit(.changed(pid))
        }
    }

    private func heardFocus(in pid: pid_t) {
        guard let window = AXUIElement.application(pid).element(kAXFocusedWindowAttribute) else { return }
        heardFocus(of: window, pid: pid)
    }

    private func heardFocus(of element: AXUIElement, pid: pid_t) {
        // Only the app in front counts: a background app moving its own focus
        // is not the person using that window.
        guard pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        AXUIElementSetMessagingTimeout(element, 0.3)
        guard let id = element.windowID, element.isRealWindow || element.role == kAXWindowRole else { return }
        // The app keeps reporting its old window for a while after a switch,
        // even after it has reported the new one: the whole window of time
        // is noise, unless the window reported really is the app's top one
        // (you clicked it).
        let suspect = lock.withLock { () -> Bool in
            guard let expected, Date() < expected.until, expected.pid == pid else { return false }
            return expected.window != id
        }
        if suspect, WindowServer.windows(onScreenOnly: true).first(where: { $0.pid == pid })?.id != id { return }
        lock.withLock { touchLocked(id) }
        let accepted = true
        if accepted { emit(.focused(pid, id)) }
    }
}
