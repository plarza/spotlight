import AppKit

/// The green traffic light fills the screen with the window instead of taking
/// it full screen. Clicking it again puts the window back. With a modifier
/// held, the click is left to macOS (⌥-click still zooms).
final class GreenButton: Feature {
    static let shared = GreenButton()
    let setting = Pref.greenButton

    private var tap: EventTap?
    /// The window whose green button is being pressed. Input thread only.
    private var pressed: (window: AXUIElement, at: CGPoint)?
    /// Where each filled window was before, to put it back. Main thread only.
    private var restore: [CGWindowID: CGRect] = [:]

    func start() {
        // Every click passes through here: off the main thread, so a busy
        // moment in MacUtils never holds one up.
        tap = EventTap([.leftMouseDown, .leftMouseUp], offMain: true) { [weak self] type, event in
            guard let self else { return event }
            return self.handle(type, event) ? nil : event
        }
    }

    func stop() {
        tap = nil
    }

    /// Returns true to swallow the event.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let point = event.location
        if type == .leftMouseDown {
            pressed = nil
            guard event.flags.isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl, .maskShift]),
                  let window = greenButtonWindow(at: point)
            else { return false }
            pressed = (window, point)
            return true
        }
        guard let press = pressed else { return false }
        pressed = nil
        if hypot(point.x - press.at.x, point.y - press.at.y) < 8 {
            DispatchQueue.main.async { self.toggle(press.window) }
        }
        return true
    }

    /// The window whose green button is under `point`, unless the window is
    /// already full screen (where the button leaves full screen, as it should).
    private func greenButtonWindow(at point: CGPoint) -> AXUIElement? {
        // Cheap first: is the pointer in the top-left corner of a window,
        // where the traffic lights live? Only then ask the app.
        guard let hit = WindowServer.window(at: point),
              hit.pid != ProcessInfo.processInfo.processIdentifier,
              (30...120).contains(point.x - hit.bounds.minX), (0...52).contains(point.y - hit.bounds.minY),
              let window = AXUIElement.application(hit.pid, timeout: 0.25).hitTest(point)?.window,
              !window.isFullScreen,
              let button = window.element(kAXFullScreenButtonAttribute) ?? window.element(kAXZoomButtonAttribute),
              button.value(kAXEnabledAttribute) ?? true,
              button.frame?.insetBy(dx: -3, dy: -3).contains(point) == true
        else { return nil }
        return window
    }

    private func toggle(_ window: AXUIElement) {
        guard let frame = window.frame, let id = window.windowID else { return }
        // The screen the window is mostly on.
        let screen = NSScreen.screens.max {
            $0.frame.flipped.intersection(frame).area < $1.frame.flipped.intersection(frame).area
        }
        guard let target = screen?.visibleFrame.flipped else { return }
        if frame.isClose(to: target), let previous = restore.removeValue(forKey: id) {
            window.frame = previous
        } else {
            if !frame.isClose(to: target) { restore[id] = frame }
            window.frame = target
        }
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }

    func isClose(to other: CGRect) -> Bool {
        abs(minX - other.minX) < 4 && abs(minY - other.minY) < 4
            && abs(width - other.width) < 4 && abs(height - other.height) < 4
    }
}
