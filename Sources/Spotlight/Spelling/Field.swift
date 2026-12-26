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
    /// `inPage`: only one in a web page, not the address bar.
    func focused(_ pid: pid_t, inPage: Bool = false) -> AXUIElement? {
        guard let field = AXUIElement.application(pid).element(kAXFocusedUIElementAttribute), Self.isText(field), !inPage || Self.isInPage(field) else { return nil }
        return field
    }

    static func isInPage(_ field: AXUIElement) -> Bool {
        var at: AXUIElement? = field
        for _ in 0..<256 { guard let one = at else { return false }; if one.role == "AXWebArea" { return true }; at = one.element(kAXParentAttribute) }
        return false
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
        func isSelected() -> Bool { Self.range(field).map { $0.location == place.location && $0.length == place.length } ?? false }
        // A web page does as it's told a moment after it says it has.
        guard Self.string(field, place) == was, Self.select(field, place), Self.soon(32, isSelected) else { return .gone }
        // Chromium says yes and does nothing: then it's typed, as he would.
        if webs.contains(field.pid) { return .typed }
        if field.set(kAXSelectedTextAttribute, word as CFString), Self.soon(32, { Self.string(field, CFRange(location: range.location, length: word.utf16.count)) == word && !isSelected() }) { return .done }
        // As others may.
        return isSelected() && Self.string(field, place) == was ? .typed : .gone
    }
    /// Whether what was typed has arrived.
    func stands(_ field: AXUIElement, _ word: String, at location: Int) -> Bool {
        let end = location + word.utf16.count
        return Self.soon(128) { Self.string(field, CFRange(location: location, length: word.utf16.count)) == word && Self.range(field).map { $0.location == end && $0.length == 0 } ?? false }
    }
    private static func soon(_ times: Int = 32, _ isSo: () -> Bool) -> Bool {
        for _ in 0..<times { if isSo() { return true }; usleep(8192) }
        return false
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

    /// Browsers and apps on Chromium's engine say nothing of what is in a page until they're asked to.
    enum Web { case electron, browser }
    nonisolated static func web(_ app: URL) -> Web? {
        let folder = app.appendingPathComponent("Contents/Frameworks"), files = FileManager.default
        guard let engine = (try? files.contentsOfDirectory(atPath: folder.path))?.first(where: { files.fileExists(atPath: folder.appendingPathComponent("\($0)/Versions/Current/Helpers/chrome_crashpad_handler").path) }) else { return nil }
        return engine.hasPrefix("Electron ") ? .electron : .browser
    }
    /// Browsers asked by us and not by VoiceOver: they are let go of when he turns this off.
    private var asked: Set<pid_t> = [], webs: Set<pid_t> = []
    func open(_ pid: pid_t, _ web: Web) {
        let app = AXUIElement.application(pid); webs.insert(pid)
        guard web == .browser else { app.set("AXManualAccessibility", kCFBooleanTrue); return }
        guard app.value("AXEnhancedUserInterface") as Bool? != true else { return }
        app.set("AXEnhancedUserInterface", kCFBooleanTrue); asked.insert(pid)
    }
    func close() {
        for pid in asked { AXUIElement.application(pid).set("AXEnhancedUserInterface", kCFBooleanFalse) }
        asked = []
    }
}
