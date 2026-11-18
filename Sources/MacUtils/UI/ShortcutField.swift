import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A settings row that shows a shortcut and records a new one when clicked.
struct ShortcutField: View {
    let title: String
    /// The setting the shortcut is stored in.
    let key: String
    /// The switcher is driven by holding a modifier, so it must have one.
    var needsModifier = false

    @AppStorage private var stored: String
    @StateObject private var recorder = ShortcutRecorder()

    init(_ title: String, key: String, needsModifier: Bool = false) {
        self.title = title
        self.key = key
        self.needsModifier = needsModifier
        _stored = AppStorage(wrappedValue: "", key)
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Button {
                    recorder.isRecording ? recorder.stop() : recorder.start(needsModifier: needsModifier) { stored = $0?.rawValue ?? "" }
                } label: {
                    Text(label)
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(recorder.isRecording || shortcut == nil ? .secondary : .primary)
                        .frame(minWidth: 86)
                }
                .buttonStyle(.glass)
                if shortcut != nil, !recorder.isRecording {
                    Button { stored = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .help("Remove shortcut")
                }
            }
        }
        .onDisappear { recorder.stop() }
    }

    private var shortcut: Shortcut? { Shortcut(rawValue: stored) }

    private var label: String {
        if recorder.isRecording { return "Type shortcut…" }
        return shortcut?.description ?? "None"
    }
}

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

    func start(needsModifier: Bool, onRecord: @escaping (Shortcut?) -> Void) {
        guard !isRecording else { return }
        self.needsModifier = needsModifier
        self.onRecord = onRecord
        isRecording = true
        // MacUtils' own shortcuts would otherwise fire instead of recording.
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
        ) { [weak self] _ in self?.stop() }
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
        if Int(key) == kVK_Escape, shortcut.modifiers.isEmpty { return stop() }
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
