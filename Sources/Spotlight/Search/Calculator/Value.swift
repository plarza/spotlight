import Foundation

/// What an expression works out to. Every kind of answer is a value, so
/// every operation takes any of them: "100 usd to yen * 10",
/// "(christmas - today) in weeks", "3pm london in new york + 1h".
enum Value {
    /// A number, with what it measures if anything: money, a length, a span
    /// of time.
    case quantity(Quantity)
    /// A day, or a day and a time, on some clock.
    case moment(Moment)

    var quantity: Quantity? { if case .quantity(let q) = self { return q } else { return nil } }
    var moment: Moment? { if case .moment(let m) = self { return m } else { return nil } }
}

/// How a number was asked to be shown.
enum NumberFormat: Equatable {
    /// "in hex": the radix and the name of the base.
    case base(Int, String)
    case scientific
    case percent
    /// A span of time in the units that read best: "3 hours, 20 minutes".
    case duration
    /// Digits only, no grouping: a timestamp.
    case plain
}

/// A number with what it measures, if anything.
struct Quantity: Equatable {
    var value: Double
    var unit: Unit?
    /// Written as a percentage ("20%"), which changes what + and − mean.
    var isPercent = false
    /// How it is shown; carried through what is done with it next, so
    /// "0xff in binary * 2" stays binary.
    var format: NumberFormat?

    static func number(_ value: Double) -> Quantity { Quantity(value: value, unit: nil) }

    /// The value in base units (metres, kilograms, kelvin, dollars).
    var base: Double {
        guard let unit else { return value }
        return value * unit.factor + unit.offset
    }

    var isTime: Bool { unit?.dims == .time }

    func converted(to target: Unit) -> Quantity? {
        guard let unit, unit.dims == target.dims else { return nil }
        return Quantity(value: (base - target.offset) / target.factor, unit: target)
    }

    /// A span of seconds, shown in whatever units read best.
    static func span(_ seconds: Double) -> Quantity {
        Quantity(value: seconds, unit: Units.named("s"), format: .duration)
    }
}

/// A point in time and the clock it is read on.
struct Moment: Equatable {
    var date: Date
    /// Whether a time of day was given or worked out; a day alone is its
    /// first moment.
    var hasTime: Bool
    /// Whether the day was given, or is just today: "3pm" is today wherever
    /// it is read, so "3pm london" is today in London.
    var dayGiven: Bool
    /// The clock it was read on: "3pm london" is London's.
    var readZone: TimeZone?
    /// The clock it is shown on, and that clock's name; nil for yours.
    var zone: TimeZone?
    var place: String?
    /// Written without a year: "dec 25" is the next one, but "days since
    /// dec 25" means the last one.
    var yearGiven = true

    static func now() -> Moment { Moment(date: Date(), hasTime: true, dayGiven: true) }

    static func day(_ date: Date, yearGiven: Bool = true) -> Moment {
        Moment(date: Calendar.current.startOfDay(for: date), hasTime: false, dayGiven: true, yearGiven: yearGiven)
    }

    /// Today at a time of day, on your clock.
    static func clock(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Moment {
        let calendar = Calendar.current
        let date = calendar.date(bySettingHour: hour, minute: minute, second: second, of: Date()) ?? Date()
        return Moment(date: date, hasTime: true, dayGiven: false)
    }

    /// The calendar its wall clock is read on, for adding days and months.
    var calendar: Calendar {
        var calendar = Calendar.current
        calendar.timeZone = readZone ?? zone ?? .current
        return calendar
    }

    /// The same wall-clock time, read on another clock: "3pm" in London.
    /// A time with no day given is today on that clock.
    func reread(in zone: TimeZone) -> Moment {
        var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        var there = Calendar.current
        there.timeZone = zone
        if !dayGiven {
            let today = there.dateComponents([.year, .month, .day], from: Date())
            (parts.year, parts.month, parts.day) = (today.year, today.month, today.day)
        }
        var moment = self
        moment.date = there.date(from: parts) ?? date
        moment.readZone = zone
        return moment
    }

    /// This day at another time of day: "tomorrow" then "3pm".
    func at(_ time: Moment) -> Moment {
        let clock = time.calendar.dateComponents([.hour, .minute, .second], from: time.date)
        var moment = self
        moment.date = calendar.date(bySettingHour: clock.hour ?? 0, minute: clock.minute ?? 0, second: clock.second ?? 0, of: date) ?? date
        moment.hasTime = true
        moment.dayGiven = true
        return moment
    }

    /// A span of time later. Whole days, weeks, months and years go by
    /// the calendar, so a month from Jan 31 is the end of February and a
    /// day across a change of clocks is still a day.
    func adding(_ span: Quantity, sign: Double = 1) throws -> Moment {
        guard let unit = span.unit, unit.dims == .time else { throw CalcError.invalid }
        let amount = span.value * sign
        var moment = self
        let calendar = self.calendar
        let whole = amount == amount.rounded() && abs(amount) < 1e7
        switch unit.symbol {
        case "month" where whole: moment.date = calendar.date(byAdding: .month, value: Int(amount), to: date) ?? date
        case "year" where whole: moment.date = calendar.date(byAdding: .year, value: Int(amount), to: date) ?? date
        case "decade" where whole: moment.date = calendar.date(byAdding: .year, value: Int(amount) * 10, to: date) ?? date
        case "century" where whole: moment.date = calendar.date(byAdding: .year, value: Int(amount) * 100, to: date) ?? date
        default:
            let seconds = span.base * sign
            if seconds.truncatingRemainder(dividingBy: 86400) == 0, abs(seconds) < 1e12 {
                moment.date = calendar.date(byAdding: .day, value: Int(seconds / 86400), to: date) ?? date
            } else {
                guard seconds.isFinite, abs(seconds) < 1e13 else { throw CalcError.invalid }
                moment.date = date.addingTimeInterval(seconds)
                moment.hasTime = true
            }
        }
        moment.dayGiven = true
        return moment
    }

    /// A day written without a year, taken in this one.
    func inThisYear() -> Moment {
        guard !yearGiven else { return self }
        let calendar = Calendar.current
        var parts = calendar.dateComponents([.month, .day, .hour, .minute, .second], from: date)
        parts.year = calendar.component(.year, from: Date())
        guard let date = calendar.date(from: parts) else { return self }
        var moment = self
        moment.date = date
        return moment
    }

    /// The span from this moment to another. Two days are whole days apart;
    /// anything with a time, to the second.
    func span(to other: Moment) -> Quantity {
        if !hasTime, !other.hasTime {
            let days = Calendar.current.dateComponents([.day], from: date, to: other.date).day ?? 0
            return Quantity(value: Double(days), unit: Units.named("day"), format: .duration)
        }
        return .span(other.date.timeIntervalSince(date))
    }
}
