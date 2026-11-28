import AppKit
import Private

/// What Spotlight needs to know about the Dock: where its icons are and which
/// app each one stands for.
enum Dock {
    enum Edge { case bottom, left, right }

    struct Tile {
        /// The running app the icon stands for, if it stands for one.
        let app: NSRunningApplication?
        /// The icon's place on screen, top-left coordinates.
        let frame: CGRect
    }

    static var pid: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
    }

    static var edge: Edge {
        switch UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") {
        case "left": return .left
        case "right": return .right
        default: return .bottom
        }
    }

    /// Whether the Dock is showing on the display under `point`. The Dock's
    /// window covers its whole display, and only exists while the Dock is
    /// out: an auto-hidden Dock has none.
    static func isShowing(under point: CGPoint) -> Bool {
        guard let pid else { return false }
        let level = Int(CGWindowLevelForKey(.dockWindow))
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.contains { window in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  window[kCGWindowLayer as String] as? Int == level,
                  let box = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: box)
            else { return false }
            return bounds.insetBy(dx: -8, dy: -8).contains(point)
        }
    }

    /// Whether `point` is close enough to the Dock's edge of its screen to be
    /// worth a closer look. Costs nothing, so it gates everything else.
    static func isNear(_ point: CGPoint, within distance: CGFloat = 180) -> Bool {
        guard let screen = NSScreen.containing(point.flipped) else { return false }
        return depth(of: point, on: screen.frame.flipped) <= distance
    }

    /// The icon under `point` (top-left coordinates), if the Dock is showing
    /// there.
    static func tile(at point: CGPoint) -> Tile? {
        guard isNear(point), let pid, isShowing(under: point),
              let screen = NSScreen.containing(point.flipped)?.frame.flipped
        else { return nil }
        let edge = self.edge
        for (item, frame) in icons(pid) {
            // Only the position along the Dock is taken from the icon:
            // across it, macOS 27 can report the icon well off screen, so
            // the icon is taken to sit against the screen edge.
            let thickness = edge == .bottom ? frame.height : frame.width
            let along = edge == .bottom ? frame.minX...frame.maxX : frame.minY...frame.maxY
            guard along.contains(edge == .bottom ? point.x : point.y), depth(of: point, on: screen) <= thickness + 12
            else { continue }
            let place: CGRect
            switch edge {
            case .bottom: place = CGRect(x: frame.minX, y: screen.maxY - thickness, width: frame.width, height: thickness)
            case .left: place = CGRect(x: screen.minX, y: frame.minY, width: thickness, height: frame.height)
            case .right: place = CGRect(x: screen.maxX - thickness, y: frame.minY, width: thickness, height: frame.height)
            }
            return Tile(app: app(for: item), frame: place)
        }
        return nil
    }

    private static var cachedIcons: (pid: pid_t, at: Date, icons: [(AXUIElement, CGRect)])?

    /// Every icon in the Dock with its frame. Asking the Dock costs a round
    /// trip per icon, and the pointer is checked many times a second, so the
    /// answer is kept for a moment.
    private static func icons(_ pid: pid_t) -> [(AXUIElement, CGRect)] {
        if let cached = cachedIcons, cached.pid == pid, Date().timeIntervalSince(cached.at) < 0.5 { return cached.icons }
        let dock = AXUIElement.application(pid, timeout: 0.25)
        let lists: [AXUIElement] = dock.value(kAXChildrenAttribute) ?? []
        var icons: [(AXUIElement, CGRect)] = []
        for list in lists where list.role == kAXListRole {
            let items: [AXUIElement] = list.value(kAXChildrenAttribute) ?? []
            for item in items {
                if let frame = item.frame { icons.append((item, frame)) }
            }
        }
        cachedIcons = (pid, Date(), icons)
        return icons
    }

    /// How far `point` is in from the edge of `screen` the Dock sits on.
    private static func depth(of point: CGPoint, on screen: CGRect) -> CGFloat {
        switch edge {
        case .bottom: return screen.maxY - point.y
        case .left: return point.x - screen.minX
        case .right: return screen.maxX - point.x
        }
    }

    private static func app(for item: AXUIElement) -> NSRunningApplication? {
        guard item.subrole == "AXApplicationDockItem", item.value("AXIsApplicationRunning") == true,
              let url: URL = item.value(kAXURLAttribute)
        else { return nil }
        let path = url.standardizedFileURL.path
        return NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.bundleURL?.standardizedFileURL.path == path
        }
    }

    // MARK: Keeping an auto-hidden Dock showing

    private static let heldKey = "dockAutoHideHeld"
    private static var isHeld = false

    /// Stops an auto-hiding Dock from sliding away, until `release()`. There
    /// is no way to pin the Dock open, so auto-hide is switched off for the
    /// moment and back on afterwards.
    static func hold() {
        guard !isHeld, CoreDockGetAutoHideEnabled() else { return }
        isHeld = true
        Pref.store.set(true, forKey: heldKey)
        CoreDockSetAutoHideEnabled(false)
    }

    static func release() {
        guard isHeld else { return }
        isHeld = false
        CoreDockSetAutoHideEnabled(true)
        Pref.store.removeObject(forKey: heldKey)
    }

    /// Turns auto-hide back on if a previous run died while holding the Dock.
    static func recover() {
        guard Pref.bool(heldKey) else { return }
        CoreDockSetAutoHideEnabled(true)
        Pref.store.removeObject(forKey: heldKey)
    }
}
