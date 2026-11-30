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

    // The pointer is checked against the Dock many times a second, so what
    // is costly to ask is kept for a moment: the Dock's process, which edge
    // it is on, whether it is out, and its icons.

    private static var dock: NSRunningApplication?

    static var pid: pid_t? {
        if let dock, !dock.isTerminated { return dock.processIdentifier }
        dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        return dock?.processIdentifier
    }

    private static var cachedEdge: (edge: Edge, at: Date)?

    static var edge: Edge {
        if let cachedEdge, Date().timeIntervalSince(cachedEdge.at) < 2 { return cachedEdge.edge }
        let edge: Edge
        switch CFPreferencesCopyAppValue("orientation" as CFString, "com.apple.dock" as CFString) as? String {
        case "left": edge = .left
        case "right": edge = .right
        default: edge = .bottom
        }
        cachedEdge = (edge, Date())
        return edge
    }

    private static var showing: (frames: [CGRect], at: Date)?

    /// Whether the Dock is showing on the display under `point`. The Dock's
    /// window covers its whole display, and only exists while the Dock is
    /// out: an auto-hidden Dock has none.
    static func isShowing(under point: CGPoint) -> Bool {
        guard let pid else { return false }
        if showing == nil || Date().timeIntervalSince(showing!.at) > 0.2 {
            // Only the windows above the desktop, which the Dock's is: far
            // fewer to go through than every window.
            let level = Int(CGWindowLevelForKey(.dockWindow))
            let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            let frames = windows.compactMap { window -> CGRect? in
                guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                      window[kCGWindowLayer as String] as? Int == level,
                      let box = window[kCGWindowBounds as String] as? NSDictionary
                else { return nil }
                return CGRect(dictionaryRepresentation: box)
            }
            showing = (frames, Date())
        }
        return showing!.frames.contains { $0.insetBy(dx: -8, dy: -8).contains(point) }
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
            return Tile(app: app(for: item, pid: pid), frame: place)
        }
        return nil
    }

    private static var cachedIcons: (pid: pid_t, at: Date, icons: [(AXUIElement, CGRect)])?
    /// The app each icon stands for, as last asked: the Dock's icons are
    /// the same objects from one look to the next.
    private static var cachedApps: (pid: pid_t, at: Date, apps: [AXUIElement: NSRunningApplication?])?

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

    private static func app(for item: AXUIElement, pid: pid_t) -> NSRunningApplication? {
        if let cached = cachedApps, cached.pid == pid, Date().timeIntervalSince(cached.at) < 1, let app = cached.apps[item] {
            return app
        }
        let app = lookUp(item)
        if cachedApps == nil || cachedApps!.pid != pid || Date().timeIntervalSince(cachedApps!.at) >= 1 {
            cachedApps = (pid, Date(), [:])
        }
        cachedApps!.apps[item] = .some(app)
        return app
    }

    private static func lookUp(_ item: AXUIElement) -> NSRunningApplication? {
        guard item.subrole == "AXApplicationDockItem", item.value("AXIsApplicationRunning") == true,
              let url: URL = item.value(kAXURLAttribute)
        else { return nil }
        guard let app = RunningApps.app(at: url.path), app.activationPolicy == .regular else { return nil }
        return app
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
        guard Pref.store.bool(forKey: heldKey) else { return }
        CoreDockSetAutoHideEnabled(true)
        Pref.store.removeObject(forKey: heldKey)
    }
}
