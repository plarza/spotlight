import CoreGraphics
import Foundation
import Synchronization

/// Threads that run a run loop and nothing else, for event taps and
/// accessibility observers: on the main thread every event would wait for
/// whatever the app is drawing. Made once each and kept; an idle one costs
/// nothing.
nonisolated enum RunLoops {
    private static let loops = Mutex<[String: CFRunLoop]>([:])

    static func named(_ name: String, qos: QualityOfService = .userInteractive) -> CFRunLoop {
        loops.withLock { loops in
            if let loop = loops[name] { return loop }
            nonisolated(unsafe) var loop: CFRunLoop?
            let ready = DispatchSemaphore(value: 0)
            let thread = Thread {
                loop = CFRunLoopGetCurrent()
                // A run loop with nothing in it returns at once.
                RunLoop.current.add(Port(), forMode: .default)
                ready.signal()
                while true { RunLoop.current.run() }
            }
            thread.name = name
            thread.qualityOfService = qos
            thread.start()
            ready.wait()
            loops[name] = loop!
            return loop!
        }
    }
}

/// A session event tap. The handler returns the event to let it through
/// (possibly changed), or nil to swallow it. It runs on the tap's thread:
/// the main one, or an input thread of its own.
nonisolated final class EventTap: @unchecked Sendable {
    typealias Handler = @Sendable (CGEventType, CGEvent) -> CGEvent?

    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private let loop: CFRunLoop
    private let handler: Handler

    /// Whether events reach the handler. A tap switched off costs nothing:
    /// the window server stops sending to it.
    var isEnabled: Bool {
        get { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
        set { if let port { CGEvent.tapEnable(tap: port, enable: newValue) } }
    }

    /// - Parameters:
    ///   - listenOnly: a tap that only watches cannot hold up input.
    ///   - hardware: tap where events enter the system, ahead of macOS's own
    ///     shortcuts, rather than where they enter the login session.
    ///   - thread: run the handler on the input thread of that name, not
    ///     the main one.
    init?(
        _ types: [CGEventType], rawTypes: [UInt32] = [], listenOnly: Bool = false,
        tail: Bool = false, hardware: Bool = false, thread: String? = nil, handler: @escaping Handler
    ) {
        // Taps get the real keyboard and pointer: never in a test copy.
        guard Store.isInstalled else { return nil }
        self.handler = handler
        loop = thread.map { RunLoops.named("input: " + $0) } ?? CFRunLoopGetMain()
        var mask: CGEventMask = 0
        for type in types { mask |= 1 << CGEventMask(type.rawValue) }
        for type in rawTypes { mask |= 1 << CGEventMask(type) }
        let callback: CGEventTapCallBack = { _, type, event, context in
            let tap = Unmanaged<EventTap>.fromOpaque(context!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let port = tap.port { CGEvent.tapEnable(tap: port, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return tap.handler(type, event).map { Unmanaged.passUnretained($0) }
        }
        guard let port = CGEvent.tapCreate(
            tap: hardware ? .cghidEventTap : .cgSessionEventTap, place: tail ? .tailAppendEventTap : .headInsertEventTap,
            options: listenOnly ? .listenOnly : .defaultTap, eventsOfInterest: mask,
            callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return nil }
        self.port = port
        source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(loop, source, .commonModes)
        CFRunLoopWakeUp(loop)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    /// A tap on the main thread, its handler on the main actor.
    convenience init?(_ types: [CGEventType], listenOnly: Bool = false, hardware: Bool = false,
                      main handler: @escaping @MainActor (CGEventType, CGEvent) -> CGEvent?) {
        self.init(types, listenOnly: listenOnly, hardware: hardware) { type, event in
            nonisolated(unsafe) let event = event
            nonisolated(unsafe) var result: CGEvent?
            MainActor.assumeIsolated { result = handler(type, event) }
            return result
        }
    }

    deinit {
        guard let port, let source else { return }
        let loop = self.loop
        let teardown = {
            CGEvent.tapEnable(tap: port, enable: false)
            CFRunLoopRemoveSource(loop, source, .commonModes)
            CFMachPortInvalidate(port)
        }
        guard loop !== CFRunLoopGetCurrent() else { return teardown() }
        // Taken down on its own thread, where no event can be halfway
        // through the handler that is about to go.
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) {
            teardown()
            done.signal()
        }
        CFRunLoopWakeUp(loop)
        done.wait()
    }
}

nonisolated extension CGEvent {
    /// Fields the public headers do not name.
    func integer(_ field: UInt32) -> Int64 { getIntegerValueField(CGEventField(rawValue: field)!) }
    func double(_ field: UInt32) -> Double { getDoubleValueField(CGEventField(rawValue: field)!) }
    func set(_ field: UInt32, _ value: Int64) { setIntegerValueField(CGEventField(rawValue: field)!, value: value) }
    func set(_ field: UInt32, _ value: Double) { setDoubleValueField(CGEventField(rawValue: field)!, value: value) }
}
