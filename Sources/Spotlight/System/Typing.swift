import AppKit
import Carbon.HIToolbox

/// Text put where the cursor is in the app in front, leaving the clipboard as it was.
nonisolated enum Typing {
    /// On every key pressed here, so nobody of ours takes it for one of his.
    static let mark: Int64 = 0x617A_6100
    /// What other clipboard histories go by, and ours.
    static let passing = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    static func press(_ key: Int, _ flags: CGEventFlags = [], times: Int = 1) {
        guard Store.isInstalled else { return }
        let source = CGEventSource(stateID: .privateState)
        for _ in 0..<times {
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(key), keyDown: down)
                event?.flags = flags
                event?.setIntegerValueField(.eventSourceUserData, value: mark)
                event?.post(tap: .cgSessionEventTap)
            }
        }
    }

    /// Short and on one line it is typed. Longer it is pasted: a line's end typed into a chat would send it.
    @MainActor static func insert(_ text: String) {
        guard Store.isInstalled, !text.isEmpty else { return }
        guard text.utf16.count > 48 || text.contains(where: \.isNewline) else {
            let source = CGEventSource(stateID: .privateState), units = Array(text.utf16)
            var from = 0
            while from < units.count {
                // An event holds twenty units; a character of two is never cut.
                var to = min(from + 16, units.count)
                if to < units.count, UTF16.isLeadSurrogate(units[to - 1]) { to -= 1 }
                let part = Array(units[from..<to])
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                    event?.flags = []
                    event?.keyboardSetUnicodeString(stringLength: part.count, unicodeString: part)
                    event?.setIntegerValueField(.eventSourceUserData, value: mark)
                    event?.post(tap: .cgSessionEventTap)
                }
                from = to
            }
            return
        }
        let board = Paste.board, before = (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string); item.setString("", forType: passing)
        board.writeObjects([item])
        let count = board.changeCount
        press(kVK_ANSI_V, .maskCommand)
        Task {
            // Once the app has taken it; not over something copied meanwhile.
            try? await Task.sleep(for: .milliseconds(512))
            guard board.changeCount == count else { return }
            board.clearContents()
            // It was in the history already: put back, it isn't a new copy.
            before.first?.setString("", forType: passing)
            if !before.isEmpty { board.writeObjects(before) }
        }
    }

    /// What is selected in the app in front. Asked for; an app that doesn't say is made to copy it, and the clipboard put back.
    @concurrent static func selection() async -> String? {
        guard let front = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }) else { return nil }
        let app = AXUIElement.application(front)
        if let focused = app.element(kAXFocusedUIElementAttribute) {
            // Never a password.
            if focused.subrole == kAXSecureTextFieldSubrole { return nil }
            if let text: String = focused.value(kAXSelectedTextAttribute), let some = text.trimmed.nonEmpty { return some }
        }
        guard !IsSecureEventInputEnabled() else { return nil }
        return await copied()
    }

    @MainActor private static func copied() async -> String? {
        guard Store.isInstalled else { return nil }
        let board = Paste.board, count = board.changeCount
        let before = (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        ClipboardHistory.shared.isPaused = true
        defer { ClipboardHistory.shared.isPaused = false }
        // Modifiers still held from the shortcut would make it another one.
        for _ in 0..<32 where !NSEvent.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty { try? await Task.sleep(for: .milliseconds(16)) }
        press(kVK_ANSI_C, .maskCommand)
        for _ in 0..<16 where board.changeCount == count { try? await Task.sleep(for: .milliseconds(16)) }
        guard board.changeCount != count else { return nil }
        let text = board.string(forType: .string)?.trimmed.nonEmpty
        board.clearContents()
        if !before.isEmpty { board.writeObjects(before) }
        return text
    }
}
