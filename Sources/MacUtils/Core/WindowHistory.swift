import AppKit
import ApplicationServices

/// Windows by how recently they had the keyboard, most recent first, across
/// every app and Space.
///
/// Every app is watched for its focused window changing, on a thread of its
/// own: asking a hung app anything can take as long as its timeout, and
/// nothing here may hold up the main thread.
final class WindowHistory: @unchecked Sendable {
    static let shared = WindowHistory()

    private let lock = NSLock()
    private var order: [CGWindowID] = []
    private var users = 0

    /// The watching thread's run loop, and the work it is handed.
    private var runLoop: CFRunLoop?
    private var observers: [pid_t: AXObserver] = [:]
    private var workspace: [NSObjectProtocol] = []

    var recent: [CGWindowID] { lock.withLock { order } }

    /// Puts a window at the front of the history.
    func touch(_ window: CGWindowID) {
        lock.withLock {
            order.removeAll { $0 == window }
            order.insert(window, at: 0)
            if order.count > 400 { order.removeLast(order.count - 400) }
        }
    }

    func start() {
        users += 1
        guard users == 1 else { return }
        // Until something is heard, the windows on screen, front to back.
        lock.withLock { order = WindowServer.windows(onScreenOnly: true).map(\.id) }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            self?.runLoop = CFRunLoopGetCurrent()
            // A run loop with nothing in it returns at once.
            RunLoop.current.add(NSMachPort(), forMode: .default)
            ready.signal()
            CFRunLoopRun()
        }
        thread.name = "window history"
        thread.qualityOfService = .userInitiated
        thread.start()
        ready.wait()

        let center = NSWorkspace.shared.notificationCenter
        workspace = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.perform { self?.watch(app.processIdentifier); self?.heardFocus(in: app.processIdentifier) }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.perform { self?.unwatch(app.processIdentifier) }
            },
        ]
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        perform { [weak self] in apps.forEach { self?.watch($0.processIdentifier) } }
    }

    func stop() {
        users -= 1
        guard users == 0 else { return }
        workspace.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspace = []
        perform { [weak self] in
            guard let self else { return }
            self.observers.keys.forEach(self.unwatch)
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        runLoop = nil
    }

    // MARK: On the watching thread

    private func perform(_ work: @escaping () -> Void) {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, work)
        CFRunLoopWakeUp(runLoop)
    }

    private func watch(_ pid: pid_t) {
        guard observers[pid] == nil, pid != ProcessInfo.processInfo.processIdentifier else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, _, context in
            let history = Unmanaged<WindowHistory>.fromOpaque(context!).takeUnretainedValue()
            history.heard(element)
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let observer = created else { return }
        let app = AXUIElement.application(pid)
        let context = Unmanaged.passUnretained(self).toOpaque()
        // An app still starting up does not answer yet; it is watched again
        // when it is first activated.
        guard AXObserverAddNotification(observer, app, kAXFocusedWindowChangedNotification as CFString, context)
            == .success
        else { return }
        AXObserverAddNotification(observer, app, kAXMainWindowChangedNotification as CFString, context)
        observers[pid] = observer
        CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    private func unwatch(_ pid: pid_t) {
        guard let observer = observers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    private func heardFocus(in pid: pid_t) {
        guard let window = AXUIElement.application(pid).element(kAXFocusedWindowAttribute) else { return }
        heard(window)
    }

    private func heard(_ element: AXUIElement) {
        // Only the app in front counts: a background app moving its own focus
        // is not the person using that window.
        guard element.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        AXUIElementSetMessagingTimeout(element, 0.3)
        guard let id = element.windowID else { return }
        touch(id)
    }
}
