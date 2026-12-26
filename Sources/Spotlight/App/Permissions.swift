import AppKit
import ApplicationServices
import AVFoundation

/// The two macOS permissions Spotlight relies on. Accessibility covers nearly
/// everything; Screen Recording is for window previews and screenshots.
@Observable final class Permissions {
    static let shared = Permissions()

    private(set) var accessibility = AXIsProcessTrusted()
    private(set) var screenRecording = CGPreflightScreenCaptureAccess()

    static var screenRecording: Bool { shared.screenRecording }

    /// Watches for a grant: macOS sends no notification when one is given.
    /// Asking takes several milliseconds, so it is done off the main thread:
    /// every few seconds while something is still to be allowed, so a grant
    /// takes effect at once, and rarely once everything is (only to notice
    /// one being taken back).
    func watch() {
        Task {
            var wait = Duration.seconds(2)
            while true {
                try? await Task.sleep(for: wait, tolerance: wait / 4)
                let (trusted, recording) = await Self.ask()
                if recording != screenRecording { screenRecording = recording }
                if trusted != accessibility {
                    accessibility = trusted
                    Features.shared.sync()
                }
                wait = accessibility && screenRecording ? .seconds(10) : .seconds(3)
            }
        }
    }

    @concurrent private nonisolated static func ask() async -> (Bool, Bool) { (AXIsProcessTrusted(), CGPreflightScreenCaptureAccess()) }

    func requestAccessibility() {
        // kAXTrustedCheckOptionPrompt, which Swift sees as shared state.
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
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

    func requestMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { AVCaptureDevice.requestAccess(for: .audio) { _ in } } else { open("Privacy_Microphone") }
    }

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
