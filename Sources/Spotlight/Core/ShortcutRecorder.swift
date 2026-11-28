import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Listens for the next key combination. Its tap sits where keys enter the
/// system, so combinations macOS would otherwise act on (⌘Tab, ⌃←) can be
/// recorded too.
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var isRecording = false

    private var tap: EventTap?
    private var monitor: Any?
    private var observer: NSObjectProtocol?
    private var needsModifier = false
    private var onRecord: (Shortcut?) -> Void = { _ in }
    /// Called when recording ends without a shortcut: ⎋, or the window
    /// losing the keyboard.
    var onCancel: (() -> Void)?

    func start(needsModifier: Bool, onRecord: @escaping (Shortcut?) -> Void) {
        guard !isRecording else { return }
        self.needsModifier = needsModifier
        self.onRecord = onRecord
        isRecording = true
        // Spotlight's own shortcuts would otherwise fire instead of recording.
        Hotkeys.shared.isPaused = true
        tap = EventTap([.keyDown], hardware: true) { [weak self] _, event in
            let key = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))
            DispatchQueue.main.async { self?.typed(key, flags) }
            return nil
        }
        if tap == nil {
            // Without Accessibility, only keys that reach the window are seen.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.typed(event.keyCode, event.modifierFlags)
                return nil
            }
        }
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.cancel() }
    }

    private func cancel() {
        guard isRecording else { return }
        stop()
        onCancel?()
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        tap = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        monitor = nil
        observer = nil
        Hotkeys.shared.isPaused = false
    }

    private func typed(_ key: UInt16, _ flags: NSEvent.ModifierFlags) {
        guard isRecording else { return }
        let shortcut = Shortcut(key: key, flags)
        if Int(key) == kVK_Escape, shortcut.modifiers.isEmpty { return cancel() }
        if Int(key) == kVK_Delete, shortcut.modifiers.isEmpty {
            onRecord(nil)
            return stop()
        }
        // A bare letter would swallow typing; ⇧ alone is still typing.
        let strong = !shortcut.modifiers.intersection([.command, .control, .option]).isEmpty
        guard strong || (!needsModifier && Shortcut.functionKeys.contains(Int(key))) else { return NSSound.beep() }
        onRecord(shortcut)
        stop()
    }
}
