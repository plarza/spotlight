import AppKit

/// Closing an app's last window quits the app.
///
/// When the window watcher hears one of an app's real windows go, the app's
/// windows are counted, across every Space and including minimized ones, and
/// an app left with none is asked to quit.
final class QuitOnClose: Feature {
    static let shared = QuitOnClose()
    let setting = Pref.quitOnClose

    /// Finder cannot usefully quit.
    private static let never: Set<String> = ["com.apple.finder"]

    private var watcher: Int?
    private var checks: [pid_t: DispatchWorkItem] = [:]

    func start() {
        watcher = WindowWatcher.shared.start { [weak self] event in
            switch event {
            // A closing window lingers on screen while it fades.
            case .closed(let pid): self?.check(pid, after: 0.5, confirming: false)
            // A new window means the app is not done.
            case .changed(let pid), .focused(let pid, _): self?.checks.removeValue(forKey: pid)?.cancel()
            }
        }
    }

    func stop() {
        if let watcher { WindowWatcher.shared.stop(watcher) }
        watcher = nil
        checks.values.forEach { $0.cancel() }
        checks = [:]
    }

    private func check(_ pid: pid_t, after delay: TimeInterval, confirming: Bool) {
        checks[pid]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
                  app.activationPolicy == .regular,
                  // A hidden app's windows are all off screen: no verdict.
                  !app.isHidden, !self.isException(app),
                  // A splash screen closing is not the last window closing.
                  Date().timeIntervalSince(app.launchDate ?? .distantPast) > 10
            else { return }
            // Counting asks the app; never on the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                guard !AppWindows.hasAny(pid) else { return }
                DispatchQueue.main.async {
                    guard self.checks[pid] != nil else { return }
                    if confirming {
                        self.checks[pid] = nil
                        app.terminate()
                    } else {
                        // Look twice: a window going full screen, or being
                        // replaced by another, is gone for a moment too.
                        self.check(pid, after: 1.5, confirming: true)
                    }
                }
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
