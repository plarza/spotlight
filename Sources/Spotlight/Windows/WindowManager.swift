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

        /// What a placement is called and drawn as, the words it answers
        /// to, the part of the screen it fills (unit coordinates, top left
        /// origin; nil when it is not one place) and its Rectangle-style
        /// default key, held with ⌃⌥ and `extra`.
        struct Spec {
            let title: String, symbol: String, keywords: [String], glyph: CGRect?, key: Int?, extra: NSEvent.ModifierFlags

            init(_ title: String, _ symbol: String, _ keywords: [String], _ glyph: CGRect?, _ key: Int?, _ extra: NSEvent.ModifierFlags = []) {
                (self.title, self.symbol, self.keywords, self.glyph, self.key, self.extra) = (title, symbol, keywords, glyph, key, extra)
            }
        }

        var spec: Spec {
            let third = 1.0 / 3
            let half = ["snap", "tile", "split", "half"], corner = ["corner", "quarter", "snap"], column = ["third", "snap", "column"]
            let fill = ["fill", "maximize", "zoom", "big", "full"], display = ["monitor", "screen", "move"]
            func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }
            switch self {
            case .leftHalf: return Spec("Left half", "rectangle.lefthalf.filled", half, box(0, 0, 0.5, 1), kVK_LeftArrow)
            case .rightHalf: return Spec("Right half", "rectangle.righthalf.filled", half, box(0.5, 0, 0.5, 1), kVK_RightArrow)
            case .topHalf: return Spec("Top half", "rectangle.tophalf.filled", half, box(0, 0, 1, 0.5), kVK_UpArrow)
            case .bottomHalf: return Spec("Bottom half", "rectangle.bottomhalf.filled", half, box(0, 0.5, 1, 0.5), kVK_DownArrow)
            case .topLeft: return Spec("Top left quarter", "rectangle.inset.topleft.filled", corner, box(0, 0, 0.5, 0.5), kVK_ANSI_U)
            case .topRight: return Spec("Top right quarter", "rectangle.inset.topright.filled", corner, box(0.5, 0, 0.5, 0.5), kVK_ANSI_I)
            case .bottomLeft: return Spec("Bottom left quarter", "rectangle.inset.bottomleft.filled", corner, box(0, 0.5, 0.5, 0.5), kVK_ANSI_J)
            case .bottomRight:
                return Spec("Bottom right quarter", "rectangle.inset.bottomright.filled", corner, box(0.5, 0.5, 0.5, 0.5), kVK_ANSI_K)
            case .firstThird: return Spec("First third", "rectangle.leadingthird.inset.filled", column, box(0, 0, third, 1), kVK_ANSI_D)
            case .centerThird: return Spec("Centre third", "rectangle.center.inset.filled", column + ["center"], box(third, 0, third, 1), kVK_ANSI_F)
            case .lastThird: return Spec("Last third", "rectangle.trailingthird.inset.filled", column, box(2 * third, 0, third, 1), kVK_ANSI_G)
            case .firstTwoThirds:
                return Spec("First two thirds", "rectangle.leadingthird.inset.filled", column, box(0, 0, 2 * third, 1), kVK_ANSI_E)
            case .lastTwoThirds:
                return Spec("Last two thirds", "rectangle.trailingthird.inset.filled", column, box(third, 0, 2 * third, 1), kVK_ANSI_T)
            case .maximize: return Spec("Maximise", "rectangle.inset.filled", fill, box(0, 0, 1, 1), kVK_Return)
            case .almostMaximize: return Spec("Almost maximise", "rectangle.center.inset.filled", fill, box(0.08, 0.08, 0.84, 0.84), nil)
            case .maximizeHeight: return Spec("Maximise height", "arrow.up.and.down.square", fill, box(0.3, 0, 0.4, 1), kVK_UpArrow, .shift)
            case .center: return Spec("Centre", "rectangle.center.inset.filled", ["middle", "center"], box(0.25, 0.2, 0.5, 0.6), kVK_ANSI_C)
            case .restore: return Spec("Restore", "arrow.uturn.backward.square", ["undo", "back", "original", "reset"], nil, kVK_Delete)
            case .larger: return Spec("Make larger", "plus.rectangle", ["grow", "bigger", "increase"], nil, kVK_ANSI_Equal)
            case .smaller: return Spec("Make smaller", "minus.rectangle", ["shrink", "decrease"], nil, kVK_ANSI_Minus)
            case .nextDisplay:
                return Spec("Next display", "rectangle.righthalf.inset.filled.arrow.right", display, nil, kVK_RightArrow, .command)
            case .previousDisplay:
                return Spec("Previous display", "rectangle.lefthalf.inset.filled.arrow.left", display, nil, kVK_LeftArrow, .command)
            case .fullScreen: return Spec("Toggle full screen", "arrow.up.left.and.arrow.down.right", ["fullscreen"], nil, nil)
            }
        }
    }

    @MainActor static let commands: [Command] = Placement.allCases.map { placement in
        let spec = placement.spec
        return Command(
            id: "window." + placement.rawValue, title: spec.title, group: "Window", symbol: spec.symbol,
            keywords: spec.keywords + ["window"], defaultShortcut: spec.key.map { Shortcut(key: UInt16($0), spec.extra.union([.control, .option])) },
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
