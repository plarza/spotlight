import AppKit
import ApplicationServices

/// Closing an app's last window quits the app.
///
/// Each app's windows are watched through accessibility. When one is
/// destroyed, the app's windows are counted, across every Space and including
/// minimized ones, and an app left with none is asked to quit.
final class QuitOnClose: Feature {
    static let shared = QuitOnClose()
    let setting = Pref.quitOnClose

    /// Finder cannot usefully quit.
    private static let never: Set<String> = ["com.apple.finder"]

    private var watched: [pid_t: AXObserver] = [:]
    private var checks: [pid_t: DispatchWorkItem] = [:]
    private var observers: [NSObjectProtocol] = []

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        observers = [
            center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                // An app is not ready to be watched the instant it launches.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.watch(app) }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.unwatch(app.processIdentifier)
            },
        ]
        NSWorkspace.shared.runningApplications.forEach(watch)
    }

    func stop() {
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        watched.keys.forEach(unwatch)
    }

    // MARK: Watching

    private func watch(_ app: NSRunningApplication) { watch(app, attempt: 1) }

    private func watch(_ app: NSRunningApplication, attempt: Int) {
        let pid = app.processIdentifier
        guard watched[pid] == nil, app.activationPolicy == .regular, !app.isTerminated,
              pid != ProcessInfo.processInfo.processIdentifier,
              !Self.never.contains(app.bundleIdentifier ?? "")
        else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { _, element, notification, context in
            let feature = Unmanaged<QuitOnClose>.fromOpaque(context!).takeUnretainedValue()
            feature.heard(notification as String, from: element)
        }
        guard AXObserverCreate(pid, callback, &created) == .success, let observer = created else { return }
        let element = AXUIElement.application(pid)
        guard AXObserverAddNotification(observer, element, kAXWindowCreatedNotification as CFString, context) == .success
        else {
            // An app still starting up does not answer yet: try again shortly.
            guard attempt < 5 else { return }
            return DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.watch(app, attempt: attempt + 1)
            }
        }
        watched[pid] = observer
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        element.windows.forEach { follow($0, with: observer) }
    }

    private func unwatch(_ pid: pid_t) {
        checks.removeValue(forKey: pid)?.cancel()
        guard let observer = watched.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    /// Asks to hear when a window goes away. Only real windows are followed,
    /// so an app is never judged before it has had one.
    private func follow(_ window: AXUIElement, with observer: AXObserver) {
        guard window.isRealWindow else { return }
        AXObserverAddNotification(observer, window, kAXUIElementDestroyedNotification as CFString, context)
    }

    private var context: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func heard(_ notification: String, from element: AXUIElement) {
        let pid = element.pid
        if notification == kAXWindowCreatedNotification {
            checks.removeValue(forKey: pid)?.cancel()
            // A window says what kind it is a moment after it appears.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if let self, let observer = self.watched[pid] { self.follow(element, with: observer) }
            }
        } else {
            // A closing window lingers on screen while it fades.
            check(pid, after: 0.5, confirming: false)
        }
    }

    // MARK: Quitting

    private func check(_ pid: pid_t, after delay: TimeInterval, confirming: Bool) {
        checks[pid]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                  // A hidden app's windows are all off screen: no verdict.
                  !app.isHidden, !self.isException(app),
                  // A splash screen closing is not the last window closing.
                  Date().timeIntervalSince(app.launchDate ?? .distantPast) > 10,
                  !AppWindows.hasAny(pid)
            else { return }
            if confirming {
                app.terminate()
            } else {
                // Look twice: a window going full screen, or being replaced
                // by another, is gone for a moment too.
                self.check(pid, after: 1.5, confirming: true)
            }
        }
        checks[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func isException(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier else { return true }
        return Self.never.contains(id) || Pref.strings(Pref.quitOnCloseExceptions).contains(id)
    }
}
