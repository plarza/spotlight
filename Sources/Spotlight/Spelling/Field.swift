import AppKit
import ApplicationServices

/// The text field he is writing in, in whatever app: what it says, where its words are on screen, and putting one in place of
/// another. Asked through accessibility and off the main thread, since a busy app takes its time to answer.
actor Field {
    static let shared = Field()
    private let queue = DispatchSerialQueue(label: "field", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    struct Seen: Sendable {
        let element: AXUIElement
        /// What was read, and where in the whole it begins.
        let text: String, from: Int
        /// The caret, or the end of what is selected, in the whole.
        let caret: Int, isSelecting: Bool
        /// Where it is on screen, from the top left.
        let frame: CGRect
    }
    /// Read around the caret where there is more.
    private static let most = 4096

    /// The field with the keyboard, if text is written in it and it isn't a password.
    func focused(_ pid: pid_t) -> AXUIElement? {
        guard let field = AXUIElement.application(pid).element(kAXFocusedUIElementAttribute), Self.isText(field) else { return nil }
        return field
    }

    static func isText(_ field: AXUIElement) -> Bool {
        guard let role = field.role, [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"].contains(role), field.subrole != kAXSecureTextFieldSubrole, field.subrole != "AXSearchField" else { return false }
        var can = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(field, kAXSelectedTextRangeAttribute as CFString, &can) == .success && can.boolValue
    }

    func read(_ field: AXUIElement) -> Seen? {
        guard let selected = Self.range(field), let frame = field.frame else { return nil }
        let caret = selected.location + selected.length
        let count = (field.value(kAXNumberOfCharactersAttribute) as NSNumber?)?.intValue
        if let count, count > Self.most {
            let from = max(0, min(caret - Self.most / 2, count - Self.most))
            guard let text = Self.string(field, CFRange(location: from, length: min(Self.most, count - from))) else { return nil }
            return Seen(element: field, text: text, from: from, caret: caret, isSelecting: selected.length > 0, frame: frame)
        }
        guard let text: String = field.value(kAXValueAttribute), text.utf16.count <= Self.most * 4 else { return nil }
        return Seen(element: field, text: text, from: 0, caret: caret, isSelecting: selected.length > 0, frame: frame)
    }

    /// Where pieces of it are on screen; nil for one that can't be seen.
    func places(_ field: AXUIElement, _ ranges: [NSRange]) -> [CGRect?] {
        let window = field.window?.frame, seen = field.frame.map { own in window.map(own.intersection) ?? own }
        return ranges.map { range in
            var wanted = CFRange(location: range.location, length: range.length), found: CFTypeRef?, rect = CGRect.zero
            guard let asked = AXValueCreate(.cfRange, &wanted), AXUIElementCopyParameterizedAttributeValue(field, kAXBoundsForRangeParameterizedAttribute as CFString, asked, &found) == .success,
                  let found, CFGetTypeID(found) == AXValueGetTypeID(), AXValueGetValue(found as! AXValue, .cgRect, &rect), rect.width > 1, rect.height > 4, rect.height < 200 else { return nil }
            // Scrolled out of its field it isn't there to be marked. Some give a whole line for a word: that's no place either.
            guard let seen, seen.insetBy(dx: -2, dy: -2).contains(rect), rect.width < 48 * CGFloat(range.length) + 16 else { return nil }
            return rect
        }
    }

    enum Outcome { case done, typed, gone }
    /// Puts `word` in place of what stands at `range`, if that is still there. `.typed`: it is selected, and has to be typed over.
    func replace(_ field: AXUIElement, _ range: NSRange, _ was: String, _ word: String) -> Outcome {
        let place = CFRange(location: range.location, length: range.length)
        guard Self.string(field, place) == was, Self.select(field, place) else { return .gone }
        if field.set(kAXSelectedTextAttribute, word as CFString), Self.string(field, CFRange(location: range.location, length: word.utf16.count)) == word { return .done }
        // A web page says yes and does nothing: then it's typed, as he would.
        guard let now = Self.range(field), now.location == range.location, now.length == range.length else { return .gone }
        return .typed
    }

    func select(_ field: AXUIElement, _ location: Int) { _ = Self.select(field, CFRange(location: location, length: 0)) }

    private static func select(_ field: AXUIElement, _ range: CFRange) -> Bool { var range = range; return AXValueCreate(.cfRange, &range).map { field.set(kAXSelectedTextRangeAttribute, $0) } ?? false }
    private static func range(_ field: AXUIElement) -> CFRange? {
        guard let at: AXValue = field.value(kAXSelectedTextRangeAttribute) else { return nil }
        var range = CFRange()
        return AXValueGetValue(at, .cfRange, &range) ? range : nil
    }
    private static func string(_ field: AXUIElement, _ range: CFRange) -> String? {
        var range = range, found: CFTypeRef?
        if let asked = AXValueCreate(.cfRange, &range), AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString, asked, &found) == .success, let text = found as? String { return text }
        // A field that only gives the whole.
        guard let all: String = field.value(kAXValueAttribute), range.location + range.length <= all.utf16.count else { return nil }
        return (all as NSString).substring(with: NSRange(location: range.location, length: range.length))
    }

    /// An app made with web technology says nothing of its fields until it's asked to.
    func open(_ pid: pid_t) { AXUIElement.application(pid).set("AXManualAccessibility", kCFBooleanTrue) }
}
