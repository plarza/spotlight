import AppKit
import Private
import Synchronization

/// One display's Spaces, in Mission Control order.
nonisolated struct DisplaySpaces: Sendable {
    let display: String
    let spaces: [UInt64]
    let current: UInt64

    var currentIndex: Int? { spaces.firstIndex(of: current) }
}

/// What the window server knows about a window.
nonisolated struct ServerWindow: Sendable {
    let id: CGWindowID
    let pid: pid_t
    /// Top-left-origin screen coordinates.
    let bounds: CGRect
    let isOnScreen: Bool
    let title: String?
}

nonisolated enum WindowServer {
    static let connection = CGSMainConnectionID()

    // MARK: Spaces

    static func displays() -> [DisplaySpaces] {
        let raw = CGSCopyManagedDisplaySpaces(connection) as? [[String: Any]] ?? []
        return raw.compactMap { display in
            guard let identifier = display["Display Identifier"] as? String,
                  let spaces = display["Spaces"] as? [[String: Any]],
                  let current = (display["Current Space"] as? [String: Any])?["id64"] as? UInt64
            else { return nil }
            return DisplaySpaces(display: identifier, spaces: spaces.compactMap { $0["id64"] as? UInt64 }, current: current)
        }
    }

    static func visibleSpaces() -> Set<UInt64> { Set(displays().map(\.current)) }

    static func spaces(of window: CGWindowID) -> [UInt64] {
        CGSCopySpacesForWindows(connection, 0x7, [window] as CFArray) as? [UInt64] ?? []
    }

    /// The Spaces of the display under the pointer, which is the display a
    /// Space-switching gesture acts on.
    @MainActor static func pointerDisplay() -> DisplaySpaces? {
        let all = displays()
        guard let screen = NSScreen.containing(NSEvent.mouseLocation),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue()
        else { return all.first }
        let identifier = CFUUIDCreateString(nil, uuid) as String
        // With "Displays have separate Spaces" off there is a single entry
        // named "Main".
        return all.first { $0.display == identifier } ?? all.first
    }

    // MARK: Windows

    /// Every ordinary window, front to back, on any Space. Includes leftovers
    /// that are not really windows: see `AppWindows` for the filter.
    static func windows(onScreenOnly: Bool = false) -> [ServerWindow] {
        let options: CGWindowListOption = onScreenOnly
            ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll, .excludeDesktopElements]
        let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return raw.compactMap { entry in
            guard entry[kCGWindowLayer as String] as? Int == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let box = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: box),
                  bounds.width >= 80, bounds.height >= 60
            else { return nil }
            return ServerWindow(
                id: id, pid: pid, bounds: bounds,
                isOnScreen: entry[kCGWindowIsOnscreen as String] as? Bool ?? false,
                title: entry[kCGWindowName as String] as? String)
        }
    }

    /// One window, asked about alone: far cheaper than listing them all.
    static func window(_ id: CGWindowID) -> ServerWindow? {
        guard let entry = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              entry[kCGWindowLayer as String] as? Int == 0,
              let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
              let box = entry[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: box)
        else { return nil }
        return ServerWindow(id: id, pid: pid, bounds: bounds, isOnScreen: entry[kCGWindowIsOnscreen as String] as? Bool ?? false,
                            title: entry[kCGWindowName as String] as? String)
    }

    /// The frontmost ordinary window under a point (top-left coordinates).
    static func window(at point: CGPoint) -> ServerWindow? {
        windows(onScreenOnly: true).first { $0.bounds.contains(point) }
    }

    // MARK: Capture

    /// A picture of a window, wherever it is. Needs Screen Recording.
    ///
    /// Taken at one pixel per point: a preview is small, and a Retina
    /// picture has four times the pixels to copy and shrink.
    /// `whole`: with every pixel it has, for reading.
    static func capture(_ window: CGWindowID, whole: Bool = false) -> CGImage? {
        var id = window
        if whole { return (CGSHWCaptureWindowList(connection, &id, 1, (1 << 8) | (1 << 11)) as? [CGImage])?.first }
        // One pixel per point, and ignore the clipping to the visible
        // display. This reaches windows on other Spaces and minimized ones.
        let images = CGSHWCaptureWindowList(connection, &id, 1, (1 << 9) | (1 << 11)) as? [CGImage]
        if let image = images?.first, hasShape(image, of: window) { return image }
        // For some windows that call hands back only a strip of the window.
        return SPWindowListCreateImage(.null, .optionIncludingWindow, window, [.boundsIgnoreFraming, .nominalResolution])
            ?? images?.first
    }

    /// Whether a capture has the proportions of the window it is meant to show.
    private static func hasShape(_ image: CGImage, of window: CGWindowID) -> Bool {
        let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]]
        guard let box = info?.first?[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: box), bounds.height > 0, image.height > 0
        else { return true }
        let expected = bounds.width / bounds.height
        let actual = CGFloat(image.width) / CGFloat(image.height)
        return abs(actual - expected) / expected < 0.03
    }
}

/// A window as Spotlight shows it: in the switcher and in the Dock preview.
nonisolated struct AppWindow: Identifiable, Sendable {
    let id: CGWindowID
    let pid: pid_t
    let title: String
    /// The Space to travel to before the window can be focused, if it is not
    /// on a visible one.
    let hiddenSpace: UInt64?
    /// The window's accessibility element, when it could be found.
    let element: AXUIElement?
}

nonisolated enum AppWindows {
    /// What accessibility says about one of an app's windows.
    private struct Listed {
        let element: AXUIElement
        let isReal: Bool
        let title: String
    }

    /// Windows on Spaces that are not showing, which an app does not list,
    /// as found by asking for its elements one by one. A window id is never
    /// reused while the window server runs, so a verdict holds for good.
    private static let offSpace = Mutex<[CGWindowID: AXUIElement?]>([:])

    /// The app's real windows on every Space, most recently used first.
    ///
    /// The window server lists far more than a person would count: closed
    /// windows kept around, off-screen buffers, popovers, the helper windows
    /// Chrome and Electron apps keep on every Space. A window is real when the
    /// app itself shows it as a standard window or dialog: from its window
    /// list for the Spaces showing, and by asking for each of its elements for
    /// the others.
    static func list(_ pid: pid_t, from server: [ServerWindow]? = nil, visible: Set<UInt64>? = nil) -> [AppWindow] {
        let server = (server ?? WindowServer.windows()).filter { $0.pid == pid }
        guard !server.isEmpty else { return [] }
        let visible = visible ?? WindowServer.visibleSpaces()
        let app = AXUIElement.application(pid)
        var answer: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &answer) == .apiDisabled {
            return serverOnly(server, pid: pid, visible: visible)
        }
        var listed: [CGWindowID: Listed] = [:]
        for element in (answer as? [AXUIElement]) ?? [] {
            guard let id = element.windowID else { continue }
            listed[id] = Listed(
                element: element, isReal: element.isRealWindow || element.isMinimized, title: element.title ?? "")
        }
        // The windows on hidden Spaces, each with the Space it is on.
        var hidden: [(ServerWindow, UInt64)] = []
        for window in server where listed[window.id] == nil {
            let spaces = WindowServer.spaces(of: window.id)
            guard let space = spaces.first, visible.isDisjoint(with: spaces) else { continue }
            hidden.append((window, space))
        }
        let unknown = offSpace.withLock { offSpace in hidden.map(\.0.id).filter { offSpace[$0] == nil } }
        if !unknown.isEmpty {
            let found = AXUIElement.windowsByElement(pid)
            offSpace.withLock { offSpace in
                for id in unknown {
                    // Not found: a helper, unless the search ran out of time.
                    if let element = found.windows[id] {
                        offSpace[id] = element.isRealWindow ? element : .some(nil)
                    } else if found.complete {
                        offSpace[id] = .some(nil)
                    }
                }
            }
        }
        let verdicts = offSpace.withLock { $0 }
        var hiddenByID: [CGWindowID: UInt64] = [:]
        for (window, space) in hidden { hiddenByID[window.id] = space }

        let main = app.element(kAXMainWindowAttribute)?.windowID
        var windows: [AppWindow] = []
        for window in server {
            if let match = listed[window.id] {
                guard match.isReal else { continue }
                windows.append(AppWindow(id: window.id, pid: pid, title: match.title, hiddenSpace: nil, element: match.element))
            } else if let space = hiddenByID[window.id] {
                let verdict = verdicts[window.id]
                // A window with no verdict yet is given the benefit of the doubt.
                if let verdict, verdict == nil { continue }
                let element = verdict ?? nil
                let title = element?.title ?? window.title ?? ""
                windows.append(AppWindow(id: window.id, pid: pid, title: title, hiddenSpace: space, element: element))
            }
        }
        if let index = windows.firstIndex(where: { $0.id == main }), index > 0 {
            windows.insert(windows.remove(at: index), at: 0)
        }
        return windows
    }

    /// The list, off the main thread: asking an app waits on it.
    @concurrent static func listed(_ pid: pid_t, from server: [ServerWindow]? = nil) async -> [AppWindow] { list(pid, from: server) }

    /// Every app's windows, from one look at the window server.
    @concurrent static func listed(_ pids: [pid_t]) async -> [pid_t: [AppWindow]] {
        let (server, visible) = (WindowServer.windows(), WindowServer.visibleSpaces())
        return Dictionary(uniqueKeysWithValues: pids.map { ($0, list($0, from: server, visible: visible)) })
    }

    /// An app that turns accessibility away (some Electron and Tauri apps
    /// answer every question with "API disabled") has its windows judged by
    /// the window server alone: what is on screen, and what is on a Space not
    /// showing. Its kept-around windows on the Spaces showing are off screen
    /// and so left out, and with them its minimized ones, which cannot be
    /// told apart.
    private static func serverOnly(_ server: [ServerWindow], pid: pid_t, visible: Set<UInt64>) -> [AppWindow] {
        server.compactMap { window in
            if window.isOnScreen {
                return AppWindow(id: window.id, pid: pid, title: window.title ?? "", hiddenSpace: nil, element: nil)
            }
            let spaces = WindowServer.spaces(of: window.id)
            guard let space = spaces.first, visible.isDisjoint(with: spaces), window.title?.isEmpty == false else { return nil }
            return AppWindow(id: window.id, pid: pid, title: window.title ?? "", hiddenSpace: space, element: nil)
        }
    }

    /// Whether the app still has a window open anywhere, judged cautiously:
    /// anything that might be a window counts. Used before quitting an app.
    @concurrent static func anyOpen(_ pid: pid_t) async -> Bool {
        let server = WindowServer.windows().filter { $0.pid == pid }
        guard !server.isEmpty else { return false }
        if server.contains(where: \.isOnScreen) { return true }
        let app = AXUIElement.application(pid)
        if app.windows.contains(where: { $0.isMinimized || $0.isRealWindow }) { return true }
        let visible = WindowServer.visibleSpaces()
        let verdicts = offSpace.withLock { $0 }
        return server.contains { window in
            let spaces = WindowServer.spaces(of: window.id)
            guard !spaces.isEmpty, visible.isDisjoint(with: spaces) else { return false }
            // A known helper window does not keep an app alive.
            if let verdict = verdicts[window.id], verdict == nil { return false }
            return true
        }
    }
}

/// Keeps window pictures fresh while a panel is showing them.
///
/// The last picture of every window is kept, so a panel opens with its
/// pictures already in place and live ones replace them a moment later. The
/// app in front is pictured as it is left, which keeps every app's picture
/// close to current without capturing anything in the background.
@Observable final class LivePreviews {
    private(set) var images: [CGWindowID: CGImage] = [:]

    /// The windows being pictured.
    @ObservationIgnored private(set) var windows: [CGWindowID] = []

    /// The last picture of each window.
    private static var cache: [CGWindowID: CGImage] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?

    /// The longest side a preview is kept at: a card's picture at 2×.
    nonisolated static let size = 400

    /// For a picture of the switcher: windows that are only drawn.
    func pretend(_ made: [CGWindowID: CGImage]) { stop(); images = made }

    /// Starts capturing `windows` over and over until `stop()`.
    func start(_ windows: [CGWindowID]) {
        loop?.cancel()
        self.windows = windows
        images = Self.cache.filter { windows.contains($0.key) }
        guard Permissions.screenRecording, !windows.isEmpty else { return }
        loop = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                let started = ContinuousClock.now
                let fresh = await Self.capture(windows)
                guard let self, !Task.isCancelled else { return }
                Self.store(fresh)
                self.images.merge(fresh) { $1 }
                // Then a pass at most four times a second.
                if !first { try? await Task.sleep(until: started + .milliseconds(250)) }
                first = false
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        windows = []
    }

    /// Pictures each app's front window for later, without showing it
    /// anywhere.
    static func remember(_ pids: [pid_t]) {
        guard Permissions.screenRecording, !pids.isEmpty else { return }
        let server = WindowServer.windows(onScreenOnly: true)
        remember(windows: pids.compactMap { pid in server.first { $0.pid == pid }?.id })
    }

    /// Pictures windows there is no picture of yet, so a card never opens without one.
    static func remember(new windows: [CGWindowID]) { remember(windows: windows.filter { cache[$0] == nil }) }

    /// Pictures the given windows for later.
    static func remember(windows: [CGWindowID]) {
        guard Permissions.screenRecording, !windows.isEmpty else { return }
        Task { store(await capture(windows)) }
    }

    private static func store(_ fresh: [CGWindowID: CGImage]) {
        for (window, image) in fresh { cache[window] = image }
        // Pictures of windows that have since closed go.
        if cache.count > 120 {
            let open = Set(WindowServer.windows().map(\.id))
            cache = cache.filter { open.contains($0.key) }
        }
    }

    /// Every window at once: each capture mostly waits on the window server.
    @concurrent private nonisolated static func capture(_ windows: [CGWindowID]) async -> [CGWindowID: CGImage] {
        await withTaskGroup { group in
            for window in windows { group.addTask { (window, WindowServer.capture(window)?.fitted(to: size)) } }
            var images: [CGWindowID: CGImage] = [:]
            for await (window, image) in group { images[window] = image }
            return images
        }
    }
}
