import AppKit
import ApplicationServices

/// The two macOS permissions Spotlight relies on. Accessibility covers nearly
/// everything; Screen Recording is for window previews and screenshots.
final class Permissions: ObservableObject {
    static let shared = Permissions()

    @Published private(set) var accessibility = AXIsProcessTrusted()
    @Published private(set) var screenRecording = CGPreflightScreenCaptureAccess()

    static var screenRecording: Bool { shared.screenRecording }

    private var timer: DispatchSourceTimer?

    /// Watches for a grant: macOS sends no notification when one is given.
    /// Asking takes several milliseconds, so it is done off the main thread:
    /// every few seconds while something is still to be allowed, so a grant
    /// takes effect at once, and rarely once everything is (only to notice
    /// one being taken back).
    func watch() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.setEventHandler { [weak self] in
            let trusted = AXIsProcessTrusted()
            let recording = CGPreflightScreenCaptureAccess()
            DispatchQueue.main.async { self?.update(trusted: trusted, recording: recording) }
        }
        self.timer = timer
        schedule()
        timer.resume()
    }

    private var allGranted: Bool { accessibility && screenRecording }

    private func schedule() {
        let every: Double = allGranted ? 10 : 3
        timer?.schedule(deadline: .now() + min(every, 2), repeating: every, leeway: .seconds(allGranted ? 3 : 1))
    }

    private func update(trusted: Bool, recording: Bool) {
        let wasAllGranted = allGranted
        if recording != screenRecording { screenRecording = recording }
        if trusted != accessibility {
            accessibility = trusted
            Features.shared.sync()
        }
        if allGranted != wasAllGranted { schedule() }
    }

    func requestAccessibility() {
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(prompt) { open("Privacy_Accessibility") }
    }

    /// Full Disk Access, for the file index. There is no call to ask; a
    /// file only it can read tells.
    static var hasFullDiskAccess: Bool {
        let probe = "/Library/Application Support/com.apple.TCC/TCC.db"
        let handle = fopen(probe, "r")
        if let handle { fclose(handle) }
        return handle != nil
    }

    func requestFullDiskAccess() { open("Privacy_AllFiles") }

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() { open("Privacy_ScreenCapture") }
    }

    private func open(_ pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Screen Recording only reaches a process started after the grant.
    static func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.5; open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }
}
