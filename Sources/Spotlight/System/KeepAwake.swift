import AppKit
import IOKit.pwr_mgt

/// Keeps the Mac from going to sleep: until turned off, for a while, or
/// until a time. The menu bar icon shows a cup while it is on.
final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()

    @Published private(set) var isOn = false
    /// When it turns itself off; nil for "until turned off".
    @Published private(set) var until: Date?

    private var assertion: IOPMAssertionID = 0
    private var timer: Timer?

    static let commands: [Command] = [
        Command(id: "awake.toggle", title: "Keep Awake", group: "System", symbol: "cup.and.saucer",
                keywords: ["caffeinate", "awake", "sleep", "prevent sleep", "amphetamine", "coffee", "insomnia"],
                needsAccessibility: false, state: { shared.isOn },
                run: { shared.isOn ? shared.stop() : shared.start(until: nil) }),
    ]

    /// Starts keeping awake, replacing any earlier request.
    func start(until end: Date?) {
        stop(quietly: true)
        let type = (Pref.bool(Pref.keepAwakeDisplay) ? kIOPMAssertionTypePreventUserIdleDisplaySleep
                    : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
        guard IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                          "Spotlight Keep Awake" as CFString, &assertion) == kIOReturnSuccess
        else { return NSSound.beep() }
        isOn = true
        until = end
        if let end {
            let timer = Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in self?.stop() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        Toast.show(Self.describe(end), symbol: "cup.and.saucer.fill")
    }

    func stop(quietly: Bool = false) {
        timer?.invalidate()
        timer = nil
        guard isOn else { return }
        IOPMAssertionRelease(assertion)
        assertion = 0
        isOn = false
        until = nil
        if !quietly { Toast.show("Sleeping normally again", symbol: "moon.zzz") }
    }

    static func describe(_ end: Date?) -> String {
        guard let end else { return "Keeping awake until turned off" }
        let seconds = end.timeIntervalSinceNow
        if seconds > 12 * 3600 || !Calendar.current.isDateInToday(end) {
            return "Keeping awake until \(end.formatted(date: .abbreviated, time: .shortened))"
        }
        if seconds < 3 * 3600 {
            let formatter = DateComponentsFormatter()
            formatter.unitsStyle = .full
            formatter.allowedUnits = [.hour, .minute]
            return "Keeping awake for \(formatter.string(from: seconds.rounded()) ?? "a while")"
        }
        return "Keeping awake until \(end.formatted(date: .omitted, time: .shortened))"
    }

    var status: String {
        guard isOn else { return "Off" }
        guard let until else { return "On until turned off" }
        return "On until \(until.formatted(date: .omitted, time: .shortened))"
    }
}
