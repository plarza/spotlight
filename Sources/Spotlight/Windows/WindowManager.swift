import AppKit
import Carbon.HIToolbox

/// Placing the window in front: halves, quarters, thirds, maximize, center,
/// other displays. The green button and these commands share one memory of
/// where each window was before Spotlight moved it, so Restore always goes
/// back to the window as you left it.
nonisolated enum WindowManager {
    enum Placement: String, CaseIterable, Sendable {
        case leftHalf, rightHalf, topHalf, bottomHalf
        case topLeft, topRight, bottomLeft, bottomRight
        case firstThird, centerThird, lastThird, firstTwoThirds, lastTwoThirds
        case maximize, almostMaximize, maximizeHeight, center, restore
        case larger, smaller, nextDisplay, previousDisplay, fullScreen

        var title: String {
            switch self {
            case .leftHalf: return "Left Half"
            case .rightHalf: return "Right Half"
            case .topHalf: return "Top Half"
            case .bottomHalf: return "Bottom Half"
            case .topLeft: return "Top Left Quarter"
            case .topRight: return "Top Right Quarter"
            case .bottomLeft: return "Bottom Left Quarter"
            case .bottomRight: return "Bottom Right Quarter"
            case .firstThird: return "First Third"
            case .centerThird: return "Center Third"
            case .lastThird: return "Last Third"
            case .firstTwoThirds: return "First Two Thirds"
            case .lastTwoThirds: return "Last Two Thirds"
            case .maximize: return "Maximize"
            case .almostMaximize: return "Almost Maximize"
            case .maximizeHeight: return "Maximize Height"
            case .center: return "Center"
            case .restore: return "Restore"
            case .larger: return "Make Larger"
            case .smaller: return "Make Smaller"
            case .nextDisplay: return "Next Display"
            case .previousDisplay: return "Previous Display"
            case .fullScreen: return "Toggle Full Screen"
            }
        }

        var symbol: String {
            switch self {
            case .leftHalf: return "rectangle.lefthalf.filled"
            case .rightHalf: return "rectangle.righthalf.filled"
            case .topHalf: return "rectangle.tophalf.filled"
            case .bottomHalf: return "rectangle.bottomhalf.filled"
            case .topLeft: return "rectangle.inset.topleft.filled"
            case .topRight: return "rectangle.inset.topright.filled"
            case .bottomLeft: return "rectangle.inset.bottomleft.filled"
            case .bottomRight: return "rectangle.inset.bottomright.filled"
            case .firstThird, .firstTwoThirds: return "rectangle.leadingthird.inset.filled"
            case .centerThird: return "rectangle.center.inset.filled"
            case .lastThird, .lastTwoThirds: return "rectangle.trailingthird.inset.filled"
            case .maximize: return "rectangle.inset.filled"
            case .almostMaximize: return "rectangle.center.inset.filled"
            case .maximizeHeight: return "arrow.up.and.down.square"
            case .center: return "rectangle.center.inset.filled"
            case .restore: return "arrow.uturn.backward.square"
            case .larger: return "plus.rectangle"
            case .smaller: return "minus.rectangle"
            case .nextDisplay: return "rectangle.righthalf.inset.filled.arrow.right"
            case .previousDisplay: return "rectangle.lefthalf.inset.filled.arrow.left"
            case .fullScreen: return "arrow.up.left.and.arrow.down.right"
            }
        }

        var keywords: [String] {
            switch self {
            case .leftHalf, .rightHalf, .topHalf, .bottomHalf: return ["snap", "tile", "split", "half"]
            case .topLeft, .topRight, .bottomLeft, .bottomRight: return ["corner", "quarter", "snap"]
            case .firstThird, .centerThird, .lastThird, .firstTwoThirds, .lastTwoThirds: return ["third", "snap", "column"]
            case .maximize, .almostMaximize, .maximizeHeight: return ["fill", "zoom", "big", "full"]
            case .center: return ["middle"]
            case .restore: return ["undo", "back", "original", "reset"]
            case .larger: return ["grow", "bigger", "increase"]
            case .smaller: return ["shrink", "decrease"]
            case .nextDisplay, .previousDisplay: return ["monitor", "screen", "move"]
            case .fullScreen: return ["fullscreen"]
            }
        }

        /// The part of the screen it fills, for drawing it (unit coordinates,
        /// top left origin). Nil for placements that are not one place.
        var glyph: CGRect? {
            let third = 1.0 / 3
            switch self {
            case .leftHalf: return CGRect(x: 0, y: 0, width: 0.5, height: 1)
            case .rightHalf: return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
            case .topHalf: return CGRect(x: 0, y: 0, width: 1, height: 0.5)
            case .bottomHalf: return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)
            case .topLeft: return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)
            case .topRight: return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
            case .bottomLeft: return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
            case .bottomRight: return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)
            case .firstThird: return CGRect(x: 0, y: 0, width: third, height: 1)
            case .centerThird: return CGRect(x: third, y: 0, width: third, height: 1)
            case .lastThird: return CGRect(x: 2 * third, y: 0, width: third, height: 1)
            case .firstTwoThirds: return CGRect(x: 0, y: 0, width: 2 * third, height: 1)
            case .lastTwoThirds: return CGRect(x: third, y: 0, width: 2 * third, height: 1)
            case .maximize: return CGRect(x: 0, y: 0, width: 1, height: 1)
            case .almostMaximize: return CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.84)
            case .maximizeHeight: return CGRect(x: 0.3, y: 0, width: 0.4, height: 1)
            case .center: return CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.6)
            default: return nil
            }
        }

        /// Rectangle-style defaults: ⌃⌥ with arrows and letters.
        var defaultShortcut: Shortcut? {
            let held: NSEvent.ModifierFlags = [.control, .option]
            switch self {
            case .leftHalf: return Shortcut(key: UInt16(kVK_LeftArrow), held)
            case .rightHalf: return Shortcut(key: UInt16(kVK_RightArrow), held)
            case .topHalf: return Shortcut(key: UInt16(kVK_UpArrow), held)
            case .bottomHalf: return Shortcut(key: UInt16(kVK_DownArrow), held)
            case .topLeft: return Shortcut(key: UInt16(kVK_ANSI_U), held)
            case .topRight: return Shortcut(key: UInt16(kVK_ANSI_I), held)
            case .bottomLeft: return Shortcut(key: UInt16(kVK_ANSI_J), held)
            case .bottomRight: return Shortcut(key: UInt16(kVK_ANSI_K), held)
            case .firstThird: return Shortcut(key: UInt16(kVK_ANSI_D), held)
            case .centerThird: return Shortcut(key: UInt16(kVK_ANSI_F), held)
            case .lastThird: return Shortcut(key: UInt16(kVK_ANSI_G), held)
            case .firstTwoThirds: return Shortcut(key: UInt16(kVK_ANSI_E), held)
            case .lastTwoThirds: return Shortcut(key: UInt16(kVK_ANSI_T), held)
            case .maximize: return Shortcut(key: UInt16(kVK_Return), held)
            case .center: return Shortcut(key: UInt16(kVK_ANSI_C), held)
            case .restore: return Shortcut(key: UInt16(kVK_Delete), held)
            case .larger: return Shortcut(key: UInt16(kVK_ANSI_Equal), held)
            case .smaller: return Shortcut(key: UInt16(kVK_ANSI_Minus), held)
            case .maximizeHeight: return Shortcut(key: UInt16(kVK_UpArrow), held.union(.shift))
            case .nextDisplay: return Shortcut(key: UInt16(kVK_RightArrow), held.union(.command))
            case .previousDisplay: return Shortcut(key: UInt16(kVK_LeftArrow), held.union(.command))
            case .almostMaximize, .fullScreen: return nil
            }
        }
    }

    @MainActor static let commands: [Command] = Placement.allCases.map { placement in
        Command(
            id: "window." + placement.rawValue, title: placement.title, group: "Window", symbol: placement.symbol,
            keywords: placement.keywords + ["window"], defaultShortcut: placement.defaultShortcut,
            setting: Pref.windowManagement, run: { place(placement) })
    }

    // MARK: State, only ever touched on the window actions queue

    /// Where each window was before Spotlight first moved it.
    nonisolated(unsafe) private static var original: [CGWindowID: CGRect] = [:]
    /// The last placement, to cycle sizes on a repeat press.
    nonisolated(unsafe) private static var last: (window: CGWindowID, placement: Placement, step: Int, frame: CGRect)?

    /// A display, as the window server places windows on it (top left
    /// origin), less the room for the gap between windows.
    private struct Display: Sendable {
        let frame: CGRect
        let area: CGRect
    }

    /// The displays, left to right, as they are now.
    @MainActor private static func displays() -> [Display] {
        let gap = CGFloat(Pref.windowGap.value)
        return NSScreen.screens.sorted { $0.frame.minX < $1.frame.minX }
            .map { Display(frame: $0.frame.flipped, area: $0.visibleFrame.flipped.insetBy(dx: gap, dy: gap)) }
    }

    /// Places the window in front.
    @MainActor static func place(_ placement: Placement) {
        let (displays, gap) = (displays(), CGFloat(Pref.windowGap.value))
        WindowActions.async {
            guard let window = WindowActions.focusedWindow() else {
                Task { @MainActor in NSSound.beep() }
                return
            }
            place(window, placement, displays: displays, gap: gap)
        }
    }

    /// The green button: fill the screen, or go back if already filled.
    @MainActor static func toggleMaximize(_ window: AXUIElement) {
        let (displays, gap) = (displays(), CGFloat(Pref.windowGap.value))
        WindowActions.async {
            guard let frame = window.frame, let display = display(for: frame, in: displays) else { return }
            let filled = frame.isClose(to: display.area) && window.windowID.map { original[$0] != nil } == true
            place(window, filled ? .restore : .maximize, displays: displays, gap: gap)
        }
    }

    private static func place(_ window: AXUIElement, _ placement: Placement, displays: [Display], gap: CGFloat) {
        guard let id = window.windowID, let frame = window.frame else { return }
        if placement == .fullScreen {
            window.set("AXFullScreen", (!window.isFullScreen) as CFBoolean)
            return
        }
        guard !window.isFullScreen, let display = display(for: frame, in: displays) else { return }

        // The same placement again on the same window, still where it was
        // put, moves on to the next size: ½ → ⅔ → ⅓.
        var step = 0
        if let last, last.window == id, last.placement == placement, frame.isClose(to: last.frame) {
            step = last.step + 1
        }
        guard let target = self.target(placement, frame: frame, on: display, of: displays, gap: gap, step: step, window: id)
        else { return }
        if placement == .restore {
            original[id] = nil
            self.last = nil
        } else if original[id] == nil {
            original[id] = frame
        }
        set(window, target)
        if placement != .restore {
            self.last = (id, placement, step, window.frame ?? target)
        }
    }

    /// Moves a window, without the animation some apps play for assistive
    /// software ("enhanced user interface"), which makes them slow to place.
    private static func set(_ window: AXUIElement, _ frame: CGRect) {
        let app = AXUIElement.application(window.pid)
        let enhanced: Bool = app.value("AXEnhancedUserInterface") ?? false
        if enhanced { app.set("AXEnhancedUserInterface", kCFBooleanFalse) }
        window.frame = frame
        if enhanced { app.set("AXEnhancedUserInterface", kCFBooleanTrue) }
    }

    // MARK: Geometry (window-server coordinates: top left origin)

    /// The display a window is mostly on.
    private static func display(for frame: CGRect, in displays: [Display]) -> Display? {
        displays.max { $0.frame.intersection(frame).area < $1.frame.intersection(frame).area }
    }

    private static func target(_ placement: Placement, frame: CGRect, on display: Display, of displays: [Display], gap: CGFloat,
                               step: Int, window: CGWindowID) -> CGRect? {
        let area = display.area
        // ½, then ⅔, then ⅓ of the width or height.
        let cycle: [CGFloat] = [1.0 / 2, 2.0 / 3, 1.0 / 3]
        let share = cycle[step % cycle.count]
        func columns(_ start: CGFloat, _ width: CGFloat) -> CGRect {
            let x = area.minX + area.width * start
            return CGRect(x: x, y: area.minY, width: area.width * width, height: area.height).insetBy(dx: gap / 2, dy: 0)
        }
        func quarter(right: Bool, bottom: Bool) -> CGRect {
            let w = area.width / 2, h = area.height / 2
            return CGRect(x: area.minX + (right ? w : 0), y: area.minY + (bottom ? h : 0), width: w, height: h)
                .insetBy(dx: gap / 2, dy: gap / 2)
        }
        switch placement {
        case .leftHalf: return columns(0, share)
        case .rightHalf: return columns(1 - share, share)
        case .topHalf:
            return CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height * share).insetBy(dx: 0, dy: gap / 2)
        case .bottomHalf:
            return CGRect(x: area.minX, y: area.maxY - area.height * share, width: area.width, height: area.height * share)
                .insetBy(dx: 0, dy: gap / 2)
        case .topLeft: return quarter(right: false, bottom: false)
        case .topRight: return quarter(right: true, bottom: false)
        case .bottomLeft: return quarter(right: false, bottom: true)
        case .bottomRight: return quarter(right: true, bottom: true)
        case .firstThird: return columns(0, 1.0 / 3)
        case .centerThird: return columns(1.0 / 3, 1.0 / 3)
        case .lastThird: return columns(2.0 / 3, 1.0 / 3)
        case .firstTwoThirds: return columns(0, 2.0 / 3)
        case .lastTwoThirds: return columns(1.0 / 3, 2.0 / 3)
        case .maximize: return area
        case .almostMaximize: return area.insetBy(dx: area.width * 0.05, dy: area.height * 0.05)
        case .maximizeHeight: return CGRect(x: frame.minX, y: area.minY, width: frame.width, height: area.height)
        case .center:
            return CGRect(x: area.midX - frame.width / 2, y: area.midY - frame.height / 2, width: frame.width, height: frame.height)
        case .restore: return original[window]
        case .larger, .smaller:
            let delta = (placement == .larger ? 1 : -1) * area.width * 0.04
            var grown = frame.insetBy(dx: -delta, dy: -delta * area.height / area.width)
            guard grown.width > 200, grown.height > 150 else { return nil }
            grown = grown.intersection(area)
            return grown.isNull ? nil : grown
        case .nextDisplay, .previousDisplay:
            guard displays.count > 1, let index = displays.firstIndex(where: { $0.frame == display.frame }) else { return nil }
            let to = displays[(index + (placement == .nextDisplay ? 1 : displays.count - 1)) % displays.count].area
            // The same place and share of the display, on the other one.
            let x = (frame.minX - area.minX) / area.width, y = (frame.minY - area.minY) / area.height
            let w = min(frame.width / area.width, 1), h = min(frame.height / area.height, 1)
            return CGRect(x: to.minX + x * to.width, y: to.minY + y * to.height, width: w * to.width, height: h * to.height)
                .intersection(to)
        case .fullScreen: return nil
        }
    }
}

nonisolated extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }

    func isClose(to other: CGRect, within tolerance: CGFloat = 4) -> Bool {
        abs(minX - other.minX) < tolerance && abs(minY - other.minY) < tolerance
            && abs(width - other.width) < tolerance && abs(height - other.height) < tolerance
    }
}
