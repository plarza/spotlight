import AppKit
import ApplicationServices
import Private

/// An element is a reference into the app it belongs to, and any thread may
/// ask it things: accessibility work is done off the main thread, since a
/// busy app can take its timeout to answer.
extension AXUIElement: @retroactive @unchecked Sendable {}

nonisolated extension AXUIElement {
    /// An app's accessibility element. The timeout keeps a hung app from
    /// stalling Spotlight.
    static func application(_ pid: pid_t, timeout: Float = 0.3) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    func value<T>(_ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    func element(_ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    @discardableResult
    func set(_ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, attribute as CFString, value) == .success
    }

    @discardableResult
    func perform(_ action: String) -> AXError {
        AXUIElementPerformAction(self, action as CFString)
    }

    var role: String? { value(kAXRoleAttribute) }
    var subrole: String? { value(kAXSubroleAttribute) }
    var title: String? { value(kAXTitleAttribute) }
    var isMinimized: Bool { value(kAXMinimizedAttribute) ?? false }
    var isFullScreen: Bool { value("AXFullScreen") ?? false }
    var windows: [AXUIElement] { value(kAXWindowsAttribute) ?? [] }

    var pid: pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(self, &pid)
        return pid
    }

    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(self, &id) == .success && id != 0 ? id : nil
    }

    /// Position and size in screen coordinates with the origin at the top
    /// left of the main display, as the window server counts them.
    var frame: CGRect? {
        get {
            var origin = CGPoint.zero, size = CGSize.zero
            guard let position: AXValue = value(kAXPositionAttribute), let extent: AXValue = value(kAXSizeAttribute),
                  AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(extent, .cgSize, &size)
            else { return nil }
            return CGRect(origin: origin, size: size)
        }
        set {
            guard var frame = newValue else { return }
            if let position = AXValueCreate(.cgPoint, &frame.origin) { set(kAXPositionAttribute, position) }
            if let size = AXValueCreate(.cgSize, &frame.size) { set(kAXSizeAttribute, size) }
            // Some apps clamp the size to the old position: place it again.
            if let position = AXValueCreate(.cgPoint, &frame.origin) { set(kAXPositionAttribute, position) }
        }
    }

    /// The window this element belongs to (itself, if it is one).
    var window: AXUIElement? {
        if role == kAXWindowRole { return self }
        if let window = element(kAXWindowAttribute) { return window }
        var current = self
        for _ in 0..<8 {
            guard let parent = current.element(kAXParentAttribute) else { return nil }
            if parent.role == kAXWindowRole { return parent }
            current = parent
        }
        return nil
    }

    /// Whether this is a window a person would call a window: not a popover,
    /// tooltip or palette.
    var isRealWindow: Bool {
        guard let subrole else { return false }
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole || subrole == "AXFullScreenWindow"
    }

    func hitTest(_ point: CGPoint) -> AXUIElement? {
        var element: AXUIElement?
        AXUIElementCopyElementAtPosition(self, Float(point.x), Float(point.y), &element)
        return element
    }

    /// The element for a window id. Apps only list windows on the visible
    /// Spaces, so a window elsewhere is found by asking for the app's elements
    /// one id at a time.
    static func window(_ id: CGWindowID, pid: pid_t) -> AXUIElement? {
        let app = application(pid)
        var listed: CFTypeRef?
        let answer = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &listed)
        // An app that turns accessibility away has no element to find.
        if answer == .apiDisabled { return nil }
        if let match = (listed as? [AXUIElement])?.first(where: { $0.windowID == id }) { return match }
        return windowsByElement(pid, stopAt: id).windows[id]
    }

    /// Every window element of an app, on every Space, found by asking for
    /// its elements one id at a time. `complete` is false when time ran out
    /// before every id was asked.
    static func windowsByElement(_ pid: pid_t, stopAt wanted: CGWindowID? = nil) -> (windows: [CGWindowID: AXUIElement], complete: Bool) {
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f_636f)) { Data($0) })
        let deadline = Date().addingTimeInterval(0.4)
        var windows: [CGWindowID: AXUIElement] = [:]
        for elementID in UInt64(0)..<2000 {
            token.replaceSubrange(12..<20, with: withUnsafeBytes(of: elementID) { Data($0) })
            if let element = _AXUIElementCreateWithRemoteToken(token as CFData) {
                AXUIElementSetMessagingTimeout(element, 0.05)
                if element.role == kAXWindowRole, let id = element.windowID {
                    AXUIElementSetMessagingTimeout(element, 0.3)
                    windows[id] = element
                    if id == wanted { return (windows, false) }
                }
            }
            if elementID % 64 == 0, Date() > deadline { return (windows, false) }
        }
        return (windows, true)
    }
}

extension NSScreen {
    /// Height of the main display: the pivot between AppKit's bottom-left
    /// coordinates and the window server's top-left ones.
    static var mainHeight: CGFloat { screens.first?.frame.height ?? 0 }

    static func containing(_ point: NSPoint) -> NSScreen? {
        screens.first { NSMouseInRect(point, $0.frame, false) } ?? main
    }
}

extension CGRect {
    /// Converts between AppKit and window-server screen coordinates. The
    /// conversion is its own inverse.
    var flipped: CGRect { CGRect(x: minX, y: NSScreen.mainHeight - maxY, width: width, height: height) }
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

extension CGPoint {
    var flipped: CGPoint { CGPoint(x: x, y: NSScreen.mainHeight - y) }
}
