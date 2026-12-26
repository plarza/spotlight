import Foundation

/// Lines and what they should be read as, on a Wednesday afternoon.
enum PlanCheck {
    static func run(_ file: String) -> Int32 {
        let now = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 6, hour: 14, minute: 20))!
        let day = DateFormatter(), clock = DateFormatter()
        (day.locale, clock.locale) = (Locale(identifier: "en_AU"), Locale(identifier: "en_AU"))
        day.dateFormat = "EEE d MMM"; clock.dateFormat = "HH:mm"
        var wrong = 0, all = 0
        for line in ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "").split(separator: "\n") where !line.hasPrefix("#") {
            let halves = line.split(separator: "\t").map(String.init)
            guard halves.count == 2 else { continue }
            all += 1
            var said = "-"
            if let plan = Appointment.read(halves[0], now: now) {
                let kind = plan.kind == .event ? "event" : "reminder", end = plan.end.map { clock.string(from: $0) } ?? ""
                var start = "-"
                if let from = plan.start { start = day.string(from: from) + (plan.isAllDay ? " all day" : " " + clock.string(from: from)) }
                var parts: [String] = [kind, plan.title, start, end, plan.place ?? "", every(plan.every)]
                while parts.last == "" { parts.removeLast() }
                said = parts.joined(separator: " | ")
            }
            let wanted = halves[1].split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " | ")
            if said != wanted { wrong += 1; print("FAIL  \(halves[0])\n      is     \(said)\n      wanted \(wanted)") }
        }
        print("\(all - wrong) of \(all) read right")
        return wrong == 0 ? 0 : 1
    }

    private static func every(_ every: Appointment.Every?) -> String {
        switch every {
        case nil: ""
        case .weekdays: "weekdays"
        case .day(let n): n == 1 ? "daily" : "every \(n) days"
        case .week(let n, _): n == 1 ? "weekly" : "every \(n) weeks"
        case .month: "monthly"
        case .year: "yearly"
        }
    }
}
