import AppKit
import ApplicationServices

/// Watches every app's windows through accessibility, once, for everything in
/// Spotlight that cares: which window was brought forward last (the
/// switcher's order), windows opening and closing (the switcher's cards,
/// quit on close).
///
/// The observers run on a thread of their own: asking a hung app anything
/// can take as long as its timeout, and nothing here may hold up the main
/// thread. Events are handed to listeners on the main thread.
nonisolated final class WindowWatcher: @unchecked Sendable {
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
    private var history = WindowHistory()

    private var users = 0
    private var listeners: [Int: (Event) -> Void] = [:]
    private var nextListener = 0

    /// The watching thread's run loop.
    private var runLoop: CFRunLoop?
    private var observers: [pid_t: AXObserver] = [:]
    private var workspace: [NSObjectProtocol] = []
    private var thread: Thread?

    /// Window ids, most recently brought to the front first, after catching
    /// up with the window server.
    var recent: [CGWindowID] {
        let stacking = WindowServer.windows(onScreenOnly: true).map(\.id)
        return lock.withLock {
            history.observe(stacking)
            return history.order
        }
    }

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

    /// Spotlight is about to bring `window` forward: it goes to the front of
    /// the history now, and whatever else the switch shuffles on the way
    /// (an app raising its previous window as it activates) is not taken for
    /// use.
    func expect(_ window: CGWindowID, pid: pid_t) {
        lock.withLock { history.expect(window) }
        // Looked at during the switch, so what it shuffles is seen as its own,
        // and once after.
        for delay in [0.15, 0.4, 0.8, WindowHistory.expectation - 0.1, WindowHistory.expectation + 0.05] {
            settleSoon(after: delay)
        }
    }

    /// Windows sent out of the way (minimized, their app hidden) go to the
    /// back, as Windows does with a minimized window.
    private func sendToBack(_ windows: [CGWindowID]) {
        lock.withLock { history.sendToBack(windows) }
    }

    /// Catches the history up with the window server's stacking, a moment
    /// after something moved: the window server is the truth about what was
    /// brought forward; an app's focus reports lag and pass through other
    /// windows, and focus follows mouse moves the keyboard without anything
    /// being brought forward.
    private func settleSoon(after delay: TimeInterval = 0.1) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.settle()
        }
    }

    private func settle() {
        let stacking = WindowServer.windows(onScreenOnly: true).map(\.id)
        lock.withLock { history.observe(stacking) }
    }

    private func begin() {
        // Until something moves, the windows on screen, front to back.
        let onScreen = WindowServer.windows(onScreenOnly: true).map(\.id)
        lock.withLock { history = WindowHistory(onScreen) }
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
                self?.settleSoon()
            },
            center.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                let pid = app.processIdentifier
                self?.sendToBack(WindowServer.windows().filter { $0.pid == pid }.map(\.id))
                self?.settleSoon()
            },
            center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) {
                [weak self] _ in self?.settleSoon()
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
        case kAXWindowMiniaturizedNotification:
            if let id = element.windowID { sendToBack([id]) }
            emit(.changed(pid))
        default:
            emit(.changed(pid))
        }
        settleSoon()
    }

    private func heardFocus(in pid: pid_t) {
        guard let window = AXUIElement.application(pid).element(kAXFocusedWindowAttribute) else { return }
        heardFocus(of: window, pid: pid)
    }

    private func heardFocus(of element: AXUIElement, pid: pid_t) {
        guard pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        AXUIElementSetMessagingTimeout(element, 0.3)
        guard let id = element.windowID, element.isRealWindow || element.role == kAXWindowRole else { return }
        emit(.focused(pid, id))
    }
}

/// Windows by how recently they were brought to the front, as Windows orders
/// Alt-Tab: the order follows the window server's stacking, not the keyboard.
/// A window counts as brought forward when it is seen in front of a window it
/// was behind, or appears in front of everything; windows that only come
/// into view (on another Space, from a hidden app) keep their place.
nonisolated struct WindowHistory {
    /// How long the shuffling after a switch Spotlight makes is its own.
    static let expectation: TimeInterval = 1.2
    static let limit = 400

    /// Most recent first.
    private(set) var order: [CGWindowID]
    /// The window server's on-screen stacking when last looked at, front
    /// to back.
    private var stacking: [CGWindowID]
    private var expected: (window: CGWindowID, until: Date)?

    init(_ stacking: [CGWindowID] = []) {
        order = stacking
        self.stacking = stacking
    }

    mutating func expect(_ window: CGWindowID, now: Date = Date()) {
        expected = (window, now.addingTimeInterval(Self.expectation))
        touch(window)
    }

    mutating func sendToBack(_ windows: [CGWindowID]) {
        let moving = Set(windows)
        guard !moving.isEmpty else { return }
        let kept = order.filter { !moving.contains($0) }
        order = kept + order.filter { moving.contains($0) }
        stacking.removeAll { moving.contains($0) }
    }

    /// Takes in the window server's on-screen stacking, front to back.
    mutating func observe(_ now: [CGWindowID], at time: Date = Date()) {
        defer { stacking = now }
        var before: [CGWindowID: Int] = [:]
        for (index, id) in stacking.enumerated() where before[id] == nil { before[id] = index }
        // A window was brought forward when it is now in front of one it was
        // behind. A window not there before (opened, brought back, on the
        // Space just arrived on) counts only when it is the one in front:
        // the rest only came into view.
        var raised: [CGWindowID] = []
        var frontmostBelow = Int.max
        for (index, id) in now.enumerated().reversed() {
            if let rank = before[id] {
                if rank > frontmostBelow { raised.append(id) }
                frontmostBelow = min(frontmostBelow, rank)
            } else if index == 0, !stacking.isEmpty {
                raised.append(id)
            }
        }
        if let expected, time < expected.until {
            // Mid-switch: the window asked for is the only one used.
            raised = raised.filter { $0 == expected.window }
        } else {
            expected = nil
        }
        // Back to front, so the frontmost ends up first.
        for id in raised { touch(id) }
        // Windows never seen before that were not brought forward join at the
        // back, front to back.
        var known = Set(order)
        order += now.filter { known.insert($0).inserted }
        if order.count > Self.limit { order.removeLast(order.count - Self.limit) }
    }

    private mutating func touch(_ window: CGWindowID) {
        if order.first == window { return }
        order.removeAll { $0 == window }
        order.insert(window, at: 0)
    }
}
