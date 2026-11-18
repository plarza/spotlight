import AppKit
import Private

/// Reverses the scroll direction of a mouse wheel and leaves the trackpad
/// alone, so each can scroll the way that suits it.
final class ScrollInverter: Feature {
    static let shared = ScrollInverter()
    let setting = Pref.scroll

    private var tap: EventTap?
    /// When a trackpad (or Magic Mouse) gesture was last seen. Input thread
    /// only.
    private var lastTouch = Date.distantPast
    /// Which axes to reverse, set on the main thread and read on the input
    /// thread.
    private let lock = NSLock()
    private var axes = (vertical: true, horizontal: true)

    func start() {
        refresh()
        tap = EventTap([.scrollWheel], tail: true, offMain: true) { [weak self] _, event in
            self?.invert(event)
            return event
        }
    }

    func stop() { tap = nil }

    func refresh() {
        let axes = (Pref.bool(Pref.scrollVertical), Pref.bool(Pref.scrollHorizontal))
        lock.withLock { self.axes = axes }
    }

    private static let axes: [(line: CGEventField, fixed: CGEventField, point: CGEventField, hid: UInt32)] = [
        (.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1,
         hidScroll | 1),
        (.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2,
         hidScroll | 0),
    ]
    /// The scroll event's fields in a hardware event: its type, 6, then the
    /// axis (0 for x, 1 for y).
    private static let hidScroll: UInt32 = 6 << 16

    private func invert(_ event: CGEvent) {
        guard isWheel(event) else { return }
        let hid = MUEventCopyHIDEvent(event).flatMap { MUHIDEventGetType($0) == 6 ? $0 : nil }
        let wanted = lock.withLock { axes }
        for (axis, enabled) in zip(Self.axes, [wanted.vertical, wanted.horizontal]) where enabled {
            // Read all three first: writing the line delta makes the system
            // recompute the other two from it, losing the acceleration.
            let line = event.getIntegerValueField(axis.line)
            let fixed = event.getDoubleValueField(axis.fixed)
            let point = event.getIntegerValueField(axis.point)
            guard line != 0 || fixed != 0 || point != 0 else { continue }
            event.setIntegerValueField(axis.line, value: -line)
            event.setDoubleValueField(axis.fixed, value: -fixed)
            event.setIntegerValueField(axis.point, value: -point)
            // The hardware event must agree, or apps that read it see the
            // wheel going both ways at once and scroll in fits and starts.
            if let hid { MUHIDEventSetFloatValue(hid, axis.hid, -MUHIDEventGetFloatValue(hid, axis.hid)) }
        }
    }

    /// A wheel sends plain steps. A trackpad sends a continuous gesture with a
    /// phase: began, changed, ended, then momentum.
    private func isWheel(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else { return true }
        if event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 {
            lastTouch = Date()
            return false
        }
        // Continuous but phaseless: a smooth-scrolling mouse, unless it is
        // the stray event between a gesture ending and its momentum starting.
        return Date().timeIntervalSince(lastTouch) > 1
    }
}
