import AppKit
import IOKit.hid
import Private

/// Turns off pointer acceleration for mice, so the pointer travels the same
/// distance for the same hand movement at any speed. Trackpads keep theirs.
final class MouseAcceleration: Feature {
    static let shared = MouseAcceleration()
    let setting = Pref.mouseAcceleration
    let needsAccessibility = false

    /// What each mouse was set to before, by registry id, to put it back.
    /// Saved to disk as well, in case Spotlight dies with acceleration off.
    private static let savedKey = "mouseAccelerationOriginals"
    private var originals: [String: [String: NSNumber]] = [:]

    private var manager: IOHIDManager?
    /// The connection the mice are reached through. Services are only valid
    /// while the client that listed them is alive, so it is kept.
    private let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
    private var observers: [NSObjectProtocol] = []

    func start() {
        // A mouse plugged in later needs the same treatment.
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse,
        ] as CFDictionary)
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, _ in
            Unmanaged<MouseAcceleration>.fromOpaque(context!).takeUnretainedValue().applySoon()
        }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        self.manager = manager

        // macOS restores its own setting when the Mac wakes.
        let center = NSWorkspace.shared.notificationCenter
        observers = [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification].map {
            center.addObserver(forName: $0, object: nil, queue: .main) { [weak self] _ in self?.applySoon() }
        }
        applySoon()
    }

    func stop() {
        if let manager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        }
        manager = nil
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        restore()
    }

    /// Puts back whatever a previous run left switched off.
    static func recover() {
        guard let saved = Pref.store.dictionary(forKey: savedKey) as? [String: [String: NSNumber]] else { return }
        shared.originals = saved
        shared.restore()
    }

    // MARK: Applying

    /// A newly connected mouse receives its settings a little after it
    /// appears, so the change is made more than once.
    private func applySoon() {
        for delay in [0, 0.5, 1.5, 3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.manager != nil else { return }
                self.apply()
            }
        }
    }

    private func apply() {
        var changed = false
        for (id, mouse) in mice() {
            let key = accelerationKey(for: mouse)
            guard let current = number(mouse, key), current.doubleValue != -1 else { continue }
            if originals[id]?[key] == nil {
                originals[id, default: [:]][key] = current
                changed = true
            }
            IOHIDServiceClientSetProperty(mouse, key as CFString, NSNumber(value: -1))
        }
        if changed { Pref.store.set(originals, forKey: Self.savedKey) }
    }

    private func restore() {
        let connected = mice()
        for (id, values) in originals {
            guard let mouse = connected[id] else { continue }
            for (key, value) in values {
                IOHIDServiceClientSetProperty(mouse, key as CFString, value)
            }
        }
        originals = [:]
        Pref.store.removeObject(forKey: Self.savedKey)
    }

    // MARK: Devices

    /// Every connected mouse, by registry id. A trackpad also reports itself
    /// as a mouse, and is told apart by its acceleration type.
    private func mice() -> [String: IOHIDServiceClient] {
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { return [:] }
        var mice: [String: IOHIDServiceClient] = [:]
        for service in services {
            guard IOHIDServiceClientConformsTo(service, UInt32(kHIDPage_GenericDesktop), UInt32(kHIDUsage_GD_Mouse)) != 0,
                  string(service, "HIDPointerAccelerationType") != "HIDTrackpadAcceleration",
                  let id = IOHIDServiceClientGetRegistryID(service) as? NSNumber
            else { continue }
            mice[id.stringValue] = service
        }
        return mice
    }

    /// The property that holds this mouse's acceleration. -1 switches it off.
    private func accelerationKey(for mouse: IOHIDServiceClient) -> String {
        if let type = string(mouse, "HIDPointerAccelerationType"),
           type == "HIDMouseAcceleration" || type == "HIDPointerAcceleration" {
            return type
        }
        return number(mouse, "HIDPointerAcceleration") != nil ? "HIDPointerAcceleration" : "HIDMouseAcceleration"
    }

    private func string(_ service: IOHIDServiceClient, _ key: String) -> String? {
        IOHIDServiceClientCopyProperty(service, key as CFString) as? String
    }

    private func number(_ service: IOHIDServiceClient, _ key: String) -> NSNumber? {
        IOHIDServiceClientCopyProperty(service, key as CFString) as? NSNumber
    }
}
