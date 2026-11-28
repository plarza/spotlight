import AppKit

/// Changes Spaces with no slide animation.
///
/// macOS has no setting for the animation, but the Dock skips it for a
/// trackpad swipe that is flung fast enough. Spotlight posts such a swipe
/// itself: three gesture events with next to no travel and a very high
/// velocity. With "trackpad swipes" on, real three- and four-finger swipes are
/// swallowed and replaced by the same instant one.
final class SpaceSwitcher: Feature {
    static let shared = SpaceSwitcher()
    let setting = Pref.spaces

    private enum Direction { case left, right }

    // Window-server event types and gesture fields, none of them public.
    private enum Event {
        static let type: UInt32 = 55
        static let gesture: Int64 = 29
        static let dockControl: Int64 = 30
        static let hidType: UInt32 = 110
        static let dockSwipe: Int64 = 23
        static let swipeMask: UInt32 = 115
        static let motion: UInt32 = 123
        static let horizontal: Int64 = 1
        static let progress: UInt32 = 124
        static let positionX: UInt32 = 125
        static let positionY: UInt32 = 126
        static let velocityX: UInt32 = 129
        static let velocityY: UInt32 = 130
        static let phase: UInt32 = 132
        static let phaseAlias: UInt32 = 134
        static let zoomDeltaY: UInt32 = 138
        static let timestampAlias: UInt32 = 169
        static let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4, cancelled: Int64 = 8
    }

    private var tap: EventTap?
    private var spaceObserver: NSObjectProtocol?
    /// Where each display will be once the swipes already posted have landed.
    /// The window server reports stale Spaces while they are in flight.
    private var predicted: [String: Int] = [:]
    /// The swipe bookkeeping below is shared between the main thread, which
    /// posts swipes, and the input thread, where the tap sees them come back.
    private let lock = NSLock()
    private var lastSwipe = Date.distantPast
    private var inFlight: Bool { lock.withLock { Date().timeIntervalSince(lastSwipe) < 1 } }
    /// Our own events come back through the tap; this many are still due.
    private var ownEventsDue = 0
    /// A real swipe in progress. Input thread only.
    private var tracking = false
    /// When the swipe being tracked was last heard from. Input thread only.
    private var lastSwipeEvent = Date.distantPast
    private var fired = false

    func start() {
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // The Dock reports every hop of our own swipes; only trust it
            // once they have settled.
            if self?.inFlight == false { self?.predicted.removeAll() }
        }
        refresh()
    }

    func stop() {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
        tap = nil
    }

    func refresh() {
        if Pref.bool(Pref.spacesSwipe) {
            if tap == nil {
                tracking = false
                // Every trackpad touch passes through here: off the main
                // thread, so a busy moment in Spotlight never holds it up.
                tap = EventTap([], rawTypes: [UInt32(Event.gesture), UInt32(Event.dockControl)], thread: "gestures") {
                    [weak self] _, event in
                    self?.intercept(event) ?? event
                }
            }
        } else {
            tap = nil
        }
    }

    // MARK: Commands

    static let commands: [Command] = {
        var commands = [
            Command(id: "spaces.previous", title: "Previous Space", group: "Space", symbol: "arrow.left.square",
                    keywords: ["desktop", "left"], defaultShortcut: Shortcut(key: 123, [.control]), setting: Pref.spaces,
                    run: { shared.step(.left) }),
            Command(id: "spaces.next", title: "Next Space", group: "Space", symbol: "arrow.right.square",
                    keywords: ["desktop", "right"], defaultShortcut: Shortcut(key: 124, [.control]), setting: Pref.spaces,
                    run: { shared.step(.right) }),
        ]
        // ⌃1 … ⌃9, the keys macOS itself offers for "Switch to Desktop N".
        let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (index, key) in digits.enumerated() {
            commands.append(Command(
                id: "spaces.\(index + 1)", title: "Space \(index + 1)", group: "Space", symbol: "\(index + 1).square",
                keywords: ["desktop", "switch", "go"], defaultShortcut: Shortcut(key: key, [.control]), setting: Pref.spaces,
                run: { shared.go(to: index) }))
        }
        return commands
    }()

    // MARK: Switching

    /// Travels to a Space by id, then runs `then`. Returns false if the Space
    /// cannot be reached with a swipe (it is on a display the pointer is not
    /// on), leaving the caller to let macOS travel there its own way.
    func travel(to space: UInt64, then: @escaping () -> Void) -> Bool {
        guard let display = WindowServer.pointerDisplay(), let index = display.spaces.firstIndex(of: space),
              go(to: index)
        else { return false }
        let deadline = Date().addingTimeInterval(0.7)
        func wait() {
            if WindowServer.visibleSpaces().contains(space) || Date() > deadline {
                // One more beat: the Space reports as current slightly before
                // its windows can take focus.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: then)
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02, execute: wait)
            }
        }
        wait()
        return true
    }

    @discardableResult
    private func step(_ direction: Direction) -> Bool {
        guard let display = WindowServer.pointerDisplay(), let current = position(on: display) else { return false }
        return go(to: current + (direction == .left ? -1 : 1), on: display)
    }

    @discardableResult
    private func go(to index: Int, on display: DisplaySpaces? = WindowServer.pointerDisplay()) -> Bool {
        guard let display, let current = position(on: display), display.spaces.indices.contains(index) else { return false }
        guard index != current else { return true }
        // Swiping past the last Space wedges the Dock, so the bounds above
        // have to hold even mid-burst: hence the predictions.
        let direction: Direction = index > current ? .right : .left
        for _ in 0..<abs(index - current) { swipe(direction) }
        predicted[display.display] = index
        return true
    }

    private func position(on display: DisplaySpaces) -> Int? {
        if inFlight, let index = predicted[display.display] { return index }
        return display.currentIndex
    }

    /// One instant swipe: began, changed, ended. Mission Control stops
    /// responding if the middle one is left out.
    private func swipe(_ direction: Direction) {
        lock.withLock { lastSwipe = Date() }
        // Right is negative, and the Dock reads the sign through the natural
        // scrolling setting, so it flips again when that is off. Read once
        // per swipe: it is a trip to the preferences daemon.
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        var valid: DarwinBoolean = false
        let natural = CFPreferencesGetAppBooleanValue(
            "com.apple.swipescrolldirection" as CFString, kCFPreferencesAnyApplication, &valid)
        var sign: Double = direction == .right ? -1 : 1
        if valid.boolValue, !natural { sign = -sign }
        for phase in [Event.began, Event.changed, Event.ended] { post(phase, sign: sign) }
    }

    private func post(_ phase: Int64, sign: Double) {
        guard let event = CGEvent(source: nil) else { return }
        event.set(Event.type, Event.dockControl)
        event.set(Event.hidType, Event.dockSwipe)
        event.set(Event.phase, phase)
        event.set(Event.phaseAlias, phase)
        event.set(Event.motion, Event.horizontal)
        // The smallest travel that still carries a direction: nothing to
        // animate. Full travel also switches, but the old Space flashes first.
        event.set(Event.progress, sign * 0.000016)
        // What a real trackpad swipe carries besides.
        event.set(Event.zoomDeltaY, 3.0)
        event.set(Event.timestampAlias, Double(mach_absolute_time()))
        event.set(Event.positionX, 0.1)
        // The fling that commits the switch.
        if phase == Event.ended { event.set(Event.velocityX, sign * 9999.0) }

        // The Dock ignores the swipe unless a plain gesture event follows it.
        guard let swipe = withHIDPayload(event), let companion = CGEvent(source: nil) else { return }
        companion.set(Event.type, Event.gesture)
        if tap != nil { lock.withLock { ownEventsDue += 2 } }
        swipe.post(tap: .cgSessionEventTap)
        companion.post(tap: .cgSessionEventTap)
    }

    /// macOS 27 only honours a swipe that carries the raw HID events a
    /// trackpad would have produced. They ride in the serialised event as one
    /// extra tagged field, which the public API cannot set: so serialise,
    /// append, and read the event back.
    private func withHIDPayload(_ event: CGEvent) -> CGEvent? {
        guard var data = event.data as Data?, data.count >= 4, data.prefix(4) == Data([0, 0, 0, 2]) else { return nil }
        let phase = event.integer(Event.phase)
        let velocityX = event.double(Event.velocityX), velocityY = event.double(Event.velocityY)
        let hasVelocity = velocityX != 0 || velocityY != 0 || phase == Event.ended

        var payload = Data()
        func add<T>(_ value: T) { withUnsafeBytes(of: value) { payload.append(contentsOf: $0) } }
        func fixed(_ value: Double) -> Int32 {
            let scaled = Int32(value * 65536)
            return scaled == 0 && value != 0 ? (value > 0 ? 1 : -1) : scaled
        }
        // Queue header.
        add(event.timestamp == 0 ? mach_absolute_time() : event.timestamp)
        add(UInt64(0))  // sender
        add(UInt32(0))  // options
        add(UInt32(0))  // attribute length
        add(UInt32(hasVelocity ? 2 : 1))  // event count
        // The swipe itself, as a "fluid touch gesture".
        add(UInt32(40))
        add(UInt32(23))
        add(UInt32(truncatingIfNeeded: (phase & 0xFF) << 24))
        add(UInt32(0))  // depth 0
        add(fixed(event.double(Event.positionX)))
        add(fixed(event.double(Event.positionY)))
        add(Int32(0))
        add(UInt32(truncatingIfNeeded: event.integer(Event.swipeMask)))
        add(UInt16(truncatingIfNeeded: event.integer(Event.motion)))
        add(UInt16(3))  // flavour: the Dock's primary swipe
        add(fixed(event.double(Event.progress)))
        if hasVelocity {
            add(UInt32(28))
            add(UInt32(9))
            add(UInt32(0))
            add(UInt32(1))  // depth 1: a child of the swipe
            add(fixed(velocityX))
            add(fixed(velocityY))
            add(Int32(0))
        }

        // Tag: payload length, then field 4205, both big-endian.
        data.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 0xFF), UInt8(4205 >> 8), UInt8(4205 & 0xFF)])
        data.append(payload)
        return CGEvent(withDataAllocator: nil, data: data as CFData)
    }

    // MARK: Trackpad swipes

    private func intercept(_ event: CGEvent) -> CGEvent? {
        let type = event.integer(Event.type)
        guard type == Event.dockControl || type == Event.gesture else { return event }

        let own = lock.withLock { () -> Bool in
            // A count left over after the burst would let real swipes through.
            if ownEventsDue > 0, Date().timeIntervalSince(lastSwipe) >= 1 { ownEventsDue = 0 }
            guard ownEventsDue > 0 else { return false }
            ownEventsDue -= 1
            return true
        }
        if own { return event }
        // Real trackpad events come from the kernel; anything else is another
        // app's synthetic gesture and none of our business.
        guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return event }

        // A swipe whose end never came (the tap was switched off by the
        // system for a moment, say) must not go on swallowing the trackpad.
        if tracking, Date().timeIntervalSince(lastSwipeEvent) > 1 { tracking = false }
        if type == Event.gesture { return tracking ? nil : event }
        guard event.integer(Event.hidType) == Event.dockSwipe, event.integer(Event.motion) == Event.horizontal
        else { return event }

        func fire(_ amount: Double) {
            guard !fired, amount != 0 else { return }
            fired = true
            DispatchQueue.main.async { self.step(amount > 0 ? .right : .left) }
        }
        lastSwipeEvent = Date()
        switch event.integer(Event.phase) {
        case Event.began:
            tracking = true
            fired = false
            return nil
        case Event.changed:
            guard tracking else { return event }
            fire(event.double(Event.progress))
            return nil
        case Event.ended:
            guard tracking else { return event }
            fire(event.double(Event.velocityX))
            tracking = false
            // The Dock needs the real "ended" to close its gesture; with the
            // motion zeroed it does not switch a second time.
            event.set(Event.progress, 0.0)
            event.set(Event.velocityX, 0.0)
            event.set(Event.velocityY, 0.0)
            return event
        case Event.cancelled:
            tracking = false
            return nil
        default:
            return tracking ? nil : event
        }
    }
}
