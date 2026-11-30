import AppKit
import Private
import Synchronization

/// Reverses the scroll direction of a mouse wheel and leaves the trackpad
/// alone, so each can scroll the way that suits it.
final class ScrollInverter: Feature {
    static let shared = ScrollInverter()
    let setting = Pref.scroll

    private var tap: EventTap?
    /// When a trackpad (or Magic Mouse) gesture was last seen. Input thread
    /// only.
    nonisolated(unsafe) private var lastTouch = Date.distantPast
    /// Which axes to reverse, set on the main thread and read on the input
    /// thread.
    private nonisolated let axes = Mutex((vertical: true, horizontal: true))

    func start() {
        refresh()
        devices.refresh()
        tap = EventTap([.scrollWheel], tail: true, thread: "scroll") { [weak self] _, event in
            self?.invert(event)
            return event
        }
    }

    func stop() { tap = nil }

    func refresh() {
        let wanted = (Pref.scrollVertical.value, Pref.scrollHorizontal.value)
        axes.withLock { $0 = wanted }
    }

    private nonisolated static let fields: [(line: CGEventField, fixed: CGEventField, point: CGEventField, hid: UInt32)] = [
        (.scrollWheelEventDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventPointDeltaAxis1,
         hidScroll | 1),
        (.scrollWheelEventDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventPointDeltaAxis2,
         hidScroll | 0),
    ]
    /// The scroll event's fields in a hardware event: its type, 6, then the
    /// axis (0 for x, 1 for y).
    private nonisolated static let hidScroll: UInt32 = 6 << 16

    private nonisolated func invert(_ event: CGEvent) {
        let hid = SPEventCopyHIDEvent(event).flatMap { SPHIDEventGetType($0) == 6 ? $0 : nil }
        guard isWheel(event, sender: hid.map(SPHIDEventGetSenderID)) else { return }
        let wanted = axes.withLock { $0 }
        for (axis, enabled) in zip(Self.fields, [wanted.vertical, wanted.horizontal]) where enabled {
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
            if let hid { SPHIDEventSetFloatValue(hid, axis.hid, -SPHIDEventGetFloatValue(hid, axis.hid)) }
        }
    }

    /// A wheel sends plain steps. A trackpad (or a Magic Mouse) sends a
    /// continuous gesture with a phase: began, changed, ended, then momentum.
    /// Which device sent it settles it; the event's shape is the fallback.
    private nonisolated func isWheel(_ event: CGEvent, sender: UInt64?) -> Bool {
        let phased = event.getIntegerValueField(.scrollWheelEventScrollPhase) != 0
            || event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0
        if phased { lastTouch = Date() }
        switch sender.flatMap(devices.kind) {
        case .wheel?: return !phased
        case .touch?: return false
        case nil: break
        }
        guard event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 else { return true }
        if phased { return false }
        // Continuous but phaseless: a smooth-scrolling mouse, unless it is
        // the stray event between a gesture ending and its momentum starting.
        return Date().timeIntervalSince(lastTouch) > 1
    }

    private nonisolated let devices = ScrollDevices()
}

/// Which connected devices scroll with a wheel and which with touch, by the
/// registry id scroll events carry.
nonisolated final class ScrollDevices: @unchecked Sendable {
    enum Kind { case wheel, touch }

    private let lock = NSLock()
    private var kinds: [UInt64: Kind] = [:]
    private var lastRefresh = Date.distantPast
    private let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)

    /// The kind of device `sender` is; a device not seen before has the list
    /// looked at again, at most once a second.
    func kind(_ sender: UInt64) -> Kind? {
        if let kind = lock.withLock({ kinds[sender] }) { return kind }
        guard lock.withLock({ Date().timeIntervalSince(lastRefresh) > 1 }) else { return nil }
        refresh()
        return lock.withLock { kinds[sender] }
    }

    func refresh() {
        var found: [UInt64: Kind] = [:]
        for service in (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient]) ?? [] {
            guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0,
                  let id = (IOHIDServiceClientGetRegistryID(service) as? NSNumber)?.uint64Value else { continue }
            let pointer = IOHIDServiceClientCopyProperty(service, "HIDPointerAccelerationType" as CFString) as? String
            let scroll = IOHIDServiceClientCopyProperty(service, "HIDScrollAccelerationType" as CFString) as? String
            found[id] = pointer == "HIDTrackpadAcceleration" || scroll == "HIDTrackpadScrollAcceleration" ? .touch : .wheel
        }
        lock.withLock {
            kinds = found
            lastRefresh = Date()
        }
    }
}
