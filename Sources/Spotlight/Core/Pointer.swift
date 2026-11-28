import AppKit

/// The pointer's movements, for the features that follow it (focus follows
/// mouse, Dock preview), at most thirty times a second.
///
/// A gaming mouse reports a thousand to eight thousand times a second, and
/// being told of every movement keeps a core busy for nothing. So at rest one
/// listening tap waits for the first movement; then the tap is switched off
/// and the pointer is read on a timer until it has stopped, and the tap goes
/// back to waiting. Still, it costs nothing.
final class PointerWatch {
    static let shared = PointerWatch()

    /// Told where the pointer is now (screen coordinates, bottom left), on
    /// the main thread, each time it has moved.
    typealias Listener = (NSPoint) -> Void

    private var listeners: [Int: Listener] = [:]
    private var next = 0
    private var tap: EventTap?
    private var timer: Timer?
    private var last = NSPoint.zero
    /// Reads in a row that found the pointer where it was.
    private var still = 0

    /// Starts telling `listener` of movements. Returns a token for `remove`.
    func add(_ listener: @escaping Listener) -> Int {
        let token = next
        next += 1
        listeners[token] = listener
        if listeners.count == 1 { begin() }
        return token
    }

    func remove(_ token: Int) {
        guard listeners.removeValue(forKey: token) != nil, listeners.isEmpty else { return }
        timer?.invalidate()
        timer = nil
        tap = nil
    }

    private func begin() {
        last = NSEvent.mouseLocation
        tap = EventTap([.mouseMoved], listenOnly: true) { [weak self] _, event in
            self?.woke()
            return event
        }
        // Without permission to watch input there is no tap: the pointer is
        // read on the timer all along (only while something listens).
        if tap == nil { woke() }
    }

    /// The first movement after a rest. Reports already on their way when
    /// the tap was switched off still arrive; they change nothing.
    private func woke() {
        guard timer == nil else { return }
        tap?.isEnabled = false
        still = 0
        read()
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.read() }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func read() {
        let location = NSEvent.mouseLocation
        if location != last {
            last = location
            still = 0
            listeners.values.forEach { $0(location) }
            return
        }
        // Stopped for a tenth of a second: back to waiting for movement.
        still += 1
        guard still >= 3, tap != nil else { return }
        timer?.invalidate()
        timer = nil
        tap?.isEnabled = true
    }
}
