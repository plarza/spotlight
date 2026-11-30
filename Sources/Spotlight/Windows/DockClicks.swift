import AppKit

/// Clicking the Dock icon of the app in front hides that app.
///
/// The click itself is left alone, so the Dock's own handling (press and hold
/// for the menu, dragging an icon) is untouched. For the frontmost app a plain
/// click does nothing visible, and the app is hidden just after it.
final class DockClicks: Feature {
    static let shared = DockClicks()
    let setting = Pref.dockClicks

    private var tap: EventTap?
    private var pressed: (app: NSRunningApplication, at: CGPoint, time: Date)?

    func start() {
        tap = EventTap([.leftMouseDown, .leftMouseUp], listenOnly: true, main: { [weak self] type, event in
            self?.handle(type, event)
            return event
        })
    }

    func stop() {
        tap = nil
        pressed = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        let point = event.location
        if type == .leftMouseDown {
            pressed = nil
            // A modified click means something else to the Dock.
            guard event.flags.isDisjoint(with: [.maskCommand, .maskAlternate, .maskControl, .maskShift]),
                  Dock.isNear(point), let app = Dock.tile(at: point)?.app,
                  app.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier, !app.isHidden,
                  // With no window showing, the click asks the app to open one.
                  WindowServer.windows(onScreenOnly: true).contains(where: { $0.pid == app.processIdentifier })
            else { return }
            pressed = (app, point, Date())
        } else if let press = pressed {
            pressed = nil
            // A long press opened the Dock menu; a drag moved the icon.
            guard Date().timeIntervalSince(press.time) < 0.4, hypot(point.x - press.at.x, point.y - press.at.y) < 6
            else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(80))
                press.app.hide()
            }
        }
    }
}
