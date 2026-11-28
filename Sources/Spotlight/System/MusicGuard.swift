import AppKit

/// Keeps Apple Music from opening by itself. Play/pause on the keyboard,
/// AirPods or other headphones opens Music whenever nothing else is playing;
/// Spotlight quits it straight away.
///
/// Music opened on purpose (from the Dock, Finder, the launcher, a terminal)
/// is left alone: those all follow a click or a key press, and play/pause is
/// neither (the media keys are system events, not key presses).
final class MusicGuard: Feature {
    static let shared = MusicGuard()
    let setting = Pref.blockMusic

    private static let music: Set<String> = ["com.apple.Music", "com.apple.iTunes"]

    private var monitor: Any?
    private var observer: NSObjectProtocol?
    /// When you last clicked or typed.
    private var lastInput = Date.distantPast

    func start() {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] _ in
            self?.lastInput = Date()
        }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  Self.music.contains(app.bundleIdentifier ?? "") else { return }
            // Asked for: a click or key press a moment ago.
            if Date().timeIntervalSince(self.lastInput) < 3 { return }
            app.forceTerminate()
        }
    }

    /// Something in Spotlight was asked for (a launcher key, a shortcut):
    /// whatever opens next was wanted.
    func userActed() { lastInput = Date() }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        monitor = nil
        observer = nil
    }
}
