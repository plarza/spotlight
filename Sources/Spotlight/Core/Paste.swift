import AppKit
import Carbon.HIToolbox

/// Pastes into the app in front, as if ⌘V were pressed there.
enum Paste {
    /// The clipboard; a test copy has one of its own and never sees yours.
    static let board = Store.isInstalled ? NSPasteboard.general : NSPasteboard(name: NSPasteboard.Name("network.aza.spotlight.lab"))

    /// Press ⌘V once the launcher has gone and the app has the keyboard
    /// back. Needs Accessibility; without it the text is left on the
    /// clipboard for you to paste.
    static func paste(after delay: TimeInterval = 0.05) {
        // A test copy presses no keys.
        guard Store.isInstalled else { return }
        guard Permissions.shared.accessibility else { return Toast.show("Copied: press ⌘V to paste", symbol: "doc.on.clipboard") }
        Task { 
            try? await Task.sleep(for: .seconds(delay))
            let source = CGEventSource(stateID: .combinedSessionState)
            // Modifiers still held from the shortcut would turn ⌘V into ⌥⌘V.
            source?.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitSystemDefinedEvents],
                                                               state: .eventSuppressionStateSuppressionInterval)
            let key = CGKeyCode(kVK_ANSI_V)
            let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true)
            let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false)
            down?.flags = .maskCommand
            up?.flags = .maskCommand
            down?.post(tap: .cgSessionEventTap)
            up?.post(tap: .cgSessionEventTap)
        }
    }

    /// Puts text on the clipboard and pastes it.
    static func text(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
        paste()
    }

    static func copy(_ text: String) {
        board.clearContents()
        board.setString(text, forType: .string)
    }
}
