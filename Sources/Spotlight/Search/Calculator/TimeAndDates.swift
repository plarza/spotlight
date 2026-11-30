import Foundation

/// "time in tokyo", "3pm london in new york", "5pm pst to est".
enum TimeZones {
    /// Places the time zone database does not name, and countries.
    private static let places: [String: String] = [
        "sf": "America/Los_Angeles", "san francisco": "America/Los_Angeles", "la": "America/Los_Angeles",
        "seattle": "America/Los_Angeles", "portland": "America/Los_Angeles", "san diego": "America/Los_Angeles",
        "silicon valley": "America/Los_Angeles", "cupertino": "America/Los_Angeles", "pacific": "America/Los_Angeles",
        "las vegas": "America/Los_Angeles", "nyc": "America/New_York", "ny": "America/New_York", "boston": "America/New_York",
        "miami": "America/New_York", "washington": "America/New_York", "dc": "America/New_York", "atlanta": "America/New_York",
        "philadelphia": "America/New_York", "eastern": "America/New_York", "dallas": "America/Chicago",
        "houston": "America/Chicago", "austin": "America/Chicago", "central": "America/Chicago", "mountain": "America/Denver",
        "salt lake city": "America/Denver", "calgary": "America/Edmonton", "montreal": "America/Toronto", "ottawa": "America/Toronto",
        "hawaii": "Pacific/Honolulu", "alaska": "America/Anchorage", "beijing": "Asia/Shanghai", "shenzhen": "Asia/Shanghai",
        "guangzhou": "Asia/Shanghai", "china": "Asia/Shanghai", "mumbai": "Asia/Kolkata", "delhi": "Asia/Kolkata",
        "new delhi": "Asia/Kolkata", "bangalore": "Asia/Kolkata", "bengaluru": "Asia/Kolkata", "india": "Asia/Kolkata",
        "hyderabad": "Asia/Kolkata", "chennai": "Asia/Kolkata", "osaka": "Asia/Tokyo", "kyoto": "Asia/Tokyo", "japan": "Asia/Tokyo",
        "korea": "Asia/Seoul", "south korea": "Asia/Seoul", "uk": "Europe/London", "england": "Europe/London",
        "britain": "Europe/London", "scotland": "Europe/London", "edinburgh": "Europe/London", "manchester": "Europe/London",
        "ireland": "Europe/Dublin", "france": "Europe/Paris", "germany": "Europe/Berlin", "munich": "Europe/Berlin",
        "frankfurt": "Europe/Berlin", "hamburg": "Europe/Berlin", "spain": "Europe/Madrid", "barcelona": "Europe/Madrid",
        "italy": "Europe/Rome", "milan": "Europe/Rome", "netherlands": "Europe/Amsterdam", "holland": "Europe/Amsterdam",
        "switzerland": "Europe/Zurich", "geneva": "Europe/Zurich", "sweden": "Europe/Stockholm", "norway": "Europe/Oslo",
        "denmark": "Europe/Copenhagen", "finland": "Europe/Helsinki", "poland": "Europe/Warsaw", "portugal": "Europe/Lisbon",
        "greece": "Europe/Athens", "turkey": "Europe/Istanbul", "russia": "Europe/Moscow", "ukraine": "Europe/Kyiv",
        "kiev": "Europe/Kyiv", "austria": "Europe/Vienna", "belgium": "Europe/Brussels", "czechia": "Europe/Prague",
        "israel": "Asia/Jerusalem", "tel aviv": "Asia/Jerusalem", "uae": "Asia/Dubai", "abu dhabi": "Asia/Dubai",
        "saudi arabia": "Asia/Riyadh", "egypt": "Africa/Cairo", "south africa": "Africa/Johannesburg",
        "cape town": "Africa/Johannesburg", "kenya": "Africa/Nairobi", "nigeria": "Africa/Lagos", "thailand": "Asia/Bangkok",
        "vietnam": "Asia/Ho_Chi_Minh", "hanoi": "Asia/Ho_Chi_Minh", "saigon": "Asia/Ho_Chi_Minh", "indonesia": "Asia/Jakarta",
        "bali": "Asia/Makassar", "philippines": "Asia/Manila", "malaysia": "Asia/Kuala_Lumpur", "taiwan": "Asia/Taipei",
        "australia": "Australia/Sydney", "canberra": "Australia/Sydney", "new zealand": "Pacific/Auckland", "nz": "Pacific/Auckland",
        "wellington": "Pacific/Auckland", "brazil": "America/Sao_Paulo", "rio": "America/Sao_Paulo",
        "rio de janeiro": "America/Sao_Paulo", "argentina": "America/Argentina/Buenos_Aires",
        "buenos aires": "America/Argentina/Buenos_Aires", "mexico": "America/Mexico_City", "canada": "America/Toronto",
        "chile": "America/Santiago", "peru": "America/Lima", "colombia": "America/Bogota", "pakistan": "Asia/Karachi",
        "bangladesh": "Asia/Dhaka", "nepal": "Asia/Kathmandu", "iceland": "Atlantic/Reykjavik", "utc": "UTC", "gmt": "GMT",
        "zulu": "UTC", "pt": "America/Los_Angeles", "pst": "America/Los_Angeles", "pdt": "America/Los_Angeles",
        "et": "America/New_York", "est": "America/New_York", "edt": "America/New_York", "ct": "America/Chicago",
        "cst": "America/Chicago", "cdt": "America/Chicago", "mt": "America/Denver", "mst": "America/Denver",
        "mdt": "America/Denver", "bst": "Europe/London", "cet": "Europe/Paris", "cest": "Europe/Paris", "ist": "Asia/Kolkata",
        "jst": "Asia/Tokyo", "kst": "Asia/Seoul", "aest": "Australia/Sydney", "aedt": "Australia/Sydney", "here": "local",
        "local": "local", "my time": "local",
    ]

    /// Every city in the database by its name: "new york" for America/New_York.
    private static let cities: [String: String] = {
        var cities: [String: String] = [:]
        for id in TimeZone.knownTimeZoneIdentifiers {
            guard let city = id.split(separator: "/").last else { continue }
            cities[city.replacingOccurrences(of: "_", with: " ").lowercased()] = id
        }
        return cities
    }()

    static func zone(_ name: String) -> (TimeZone, String)? {
        let key = name.trimmed.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "?.!"))
        guard !key.isEmpty else { return nil }
        if let id = places[key] ?? cities[key] {
            if id == "local" { return (.current, "your time") }
            guard let zone = TimeZone(identifier: id) else { return nil }
            return (zone, key.count <= 4 ? key.uppercased() : key.capitalized)
        }
        if key.count <= 5, let zone = TimeZone(abbreviation: key.uppercased()) { return (zone, key.uppercased()) }
        return nil
    }

    static func answer(_ text: String) -> Calculator.Result? {
        let lower = text.lowercased()
        // "time in tokyo", "tokyo time", "what time is it in tokyo"
        for prefix in ["what time is it in ", "time in ", "time at ", "current time in ", "now in ", "clock in ", "time "] {
            if lower.hasPrefix(prefix), let (zone, name) = zone(String(lower.dropFirst(prefix.count))) {
                return now(in: zone, name: name)
            }
        }
        for suffix in [" time", " time now", " now"] where lower.hasSuffix(suffix) {
            if let (zone, name) = zone(String(lower.dropLast(suffix.count))) { return now(in: zone, name: name) }
        }
        // "3pm london in new york", "15:00 utc to pst", "9am in tokyo"
        guard let (hour, minute, rest) = time(lower) else { return nil }
        for word in [" in ", " to ", " as "] {
            guard let range = rest.range(of: word, options: .backwards) else { continue }
            let fromName = String(rest[..<range.lowerBound]).trimmed
            let toName = String(rest[range.upperBound...]).trimmed
            let from = fromName.isEmpty ? (TimeZone.current, "your time") : zone(fromName)
            guard let from, let to = zone(toName) else { continue }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = from.0
            var parts = calendar.dateComponents([.year, .month, .day], from: Date())
            parts.hour = hour
            parts.minute = minute
            guard let date = calendar.date(from: parts) else { return nil }
            let shown = clock(date, in: to.0, from: from.0)
            let question = "\(shown.source(hour: hour, minute: minute)) \(from.1 == "your time" ? "your time" : from.1) in \(to.1) ="
            return Calculator.Result(value: shown.text, question: question, plain: shown.text, label: "Time Zone")
        }
        return nil
    }

    private static func now(in zone: TimeZone, name: String) -> Calculator.Result {
        let shown = clock(Date(), in: zone)
        let hours = Double(zone.secondsFromGMT() - TimeZone.current.secondsFromGMT()) / 3600
        let offset = hours == 0 ? "same as you" : (hours > 0 ? "+" : "") + Calculator.format(hours) + "h from you"
        return Calculator.Result(value: shown.text, question: "Time in \(name) (\(offset))", plain: shown.text, label: "Time Zone")
    }

    private struct Clock {
        let text: String
        func source(hour: Int, minute: Int) -> String {
            String(format: "%d:%02d", hour, minute)
        }
    }

    private static func clock(_ date: Date, in zone: TimeZone, from source: TimeZone = .current) -> Clock {
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.locale = Locale.current
        var here = Calendar.current
        here.timeZone = source
        var there = Calendar.current
        there.timeZone = zone
        let sameDay = here.component(.day, from: date) == there.component(.day, from: date)
        formatter.setLocalizedDateFormatFromTemplate(sameDay ? "jmm" : "EEEjmm")
        return Clock(text: formatter.string(from: date))
    }

    /// A time at the start: "3pm", "3:30 pm", "15:00", "noon". Returns the
    /// hour, minute and the rest of the text.
    private static func time(_ text: String) -> (Int, Int, String)? {
        if text.hasPrefix("noon") { return (12, 0, String(text.dropFirst(4))) }
        if text.hasPrefix("midnight") { return (0, 0, String(text.dropFirst(8))) }
        guard let match = text.firstMatch(of: Patterns.clock) else { return nil }
        guard var hour = Int(match.1) else { return nil }
        let minute = match.2.flatMap { Int($0) } ?? 0
        let meridiem = match.3.map(String.init)
        // A bare number is not a time.
        guard match.2 != nil || meridiem != nil, hour < 24, minute < 60 else { return nil }
        if let meridiem {
            guard hour >= 1, hour <= 12 else { return nil }
            if meridiem.hasPrefix("p"), hour != 12 { hour += 12 }
            if meridiem.hasPrefix("a"), hour == 12 { hour = 0 }
        }
        return (hour, minute, " " + String(text[match.range.upperBound...]).trimmed)
    }
}

/// "days until christmas", "today + 3 weeks", "100 days ago", "unix time",
/// "1700000000".
enum DateMath {
    static func answer(_ text: String) -> Calculator.Result? {
        let lower = text.lowercased().trimmed
        if ["unix", "unix time", "timestamp", "epoch", "now in unix", "unix timestamp", "epoch time"].contains(lower) {
            let now = String(Int(Date().timeIntervalSince1970))
            return Calculator.Result(value: now, question: "Unix time now", plain: now, label: "Date")
        }
        // A timestamp: ten digits of seconds, or thirteen of milliseconds.
        if let match = lower.wholeMatch(of: Patterns.timestamp), let number = Double(match.1) {
            let date = Date(timeIntervalSince1970: match.1.count == 13 ? number / 1000 : number)
            return Calculator.Result(value: long(date, time: true), question: "\(match.1) =", plain: ISO8601DateFormatter().string(from: date), label: "Date")
        }
        // "days until christmas", "weeks since 1 jan 2020"
        if let match = lower.wholeMatch(of: Patterns.between) {
            guard let date = parseDate(String(match.3)) else { return nil }
            let unit = String(match.1)
            return between(Date(), date, unit: unit, question: text)
        }
        // "christmas", "what day is christmas", "dec 25"
        for prefix in ["what day is ", "what day was ", "which day is ", "day of "] where lower.hasPrefix(prefix) {
            guard let date = parseDate(String(lower.dropFirst(prefix.count))) else { return nil }
            return describe(date, question: text)
        }
        if let date = holiday(lower) { return describe(date, question: text) }
        // "today + 3 weeks", "in 3 days", "3 weeks from now", "90 days ago"
        if let match = lower.wholeMatch(of: Patterns.offset),
           let base = parseDate(String(match.1)), let span = duration(String(match.3)) {
            let date = Calendar.current.date(byAdding: span.scaled(match.2 == "-" ? -1 : 1), to: base) ?? base
            return describe(date, question: text)
        }
        if let match = lower.wholeMatch(of: Patterns.inSpan), let span = duration(String(match.1)) {
            return describe(Calendar.current.date(byAdding: span, to: Date()) ?? Date(), question: text, time: span.hour != nil || span.minute != nil)
        }
        if let match = lower.wholeMatch(of: Patterns.relative), let span = duration(String(match.1)) {
            let sign = ["ago", "before now", "earlier"].contains(String(match.2)) ? -1 : 1
            let date = Calendar.current.date(byAdding: span.scaled(sign), to: Date()) ?? Date()
            return describe(date, question: text, time: span.hour != nil || span.minute != nil)
        }
        return nil
    }

    // MARK: Reading

    static func parseDate(_ text: String) -> Date? {
        let t = text.trimmed.lowercased()
        let calendar = Calendar.current
        switch t {
        case "now": return Date()
        case "today": return calendar.startOfDay(for: Date())
        case "tomorrow": return calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: Date()))
        default: break
        }
        if let date = holiday(t) { return date }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        let range = NSRange(t.startIndex..., in: t)
        guard let match = detector?.firstMatch(in: t, range: range), match.range.length >= range.length - 1,
              let date = match.date else { return nil }
        return date
    }

    /// The next time a holiday comes round.
    private static func holiday(_ text: String) -> Date? {
        let name = text.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let year = calendar.component(.year, from: today)
        func next(_ make: (Int) -> DateComponents) -> Date? {
            for y in [year, year + 1] {
                if let date = calendar.date(from: make(y)), date >= today { return date }
            }
            return nil
        }
        func fixed(_ month: Int, _ day: Int) -> Date? { next { DateComponents(year: $0, month: month, day: day) } }
        switch name {
        case "christmas", "xmas", "christmas day": return fixed(12, 25)
        case "christmas eve": return fixed(12, 24)
        case "new year", "new years", "new years day", "new year day":
            let isNewYear = calendar.component(.month, from: today) == 1 && calendar.component(.day, from: today) == 1
            return calendar.date(from: DateComponents(year: isNewYear ? year : year + 1, month: 1, day: 1))
        case "new years eve": return fixed(12, 31)
        case "halloween": return fixed(10, 31)
        case "valentines", "valentines day": return fixed(2, 14)
        case "st patricks day", "st patricks": return fixed(3, 17)
        case "independence day", "4th of july", "fourth of july", "july 4th": return fixed(7, 4)
        case "thanksgiving":
            return next { DateComponents(year: $0, month: 11, weekday: 5, weekdayOrdinal: 4) }
        case "easter":
            return next { y in
                // The anonymous Gregorian computus.
                let a = y % 19, b = y / 100, c = y % 100, d = b / 4, e = b % 4, f = (b + 8) / 25, g = (b - f + 1) / 3
                let h = (19 * a + b - d - g + 15) % 30, i = c / 4, k = c % 4, l = (32 + 2 * e + 2 * i - h - k) % 7
                let m = (a + 11 * h + 22 * l) / 451
                return DateComponents(year: y, month: (h + l - 7 * m + 114) / 31, day: ((h + l - 7 * m + 114) % 31) + 1)
            }
        default: return nil
        }
    }

    /// "3 weeks", "1 week 2 days", "90 min", "2.5 hours".
    static func duration(_ text: String) -> DateComponents? {
        var components = DateComponents()
        var any = false
        for match in text.matches(of: Patterns.span) {
            let words = ["a": 1.0, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10]
            guard let amount = Double(match.1) ?? words[String(match.1)] else { continue }
            let unit = String(match.2)
            any = true
            switch unit.first {
            case "s": components.second = (components.second ?? 0) + Int(amount)
            case "m" where unit.hasPrefix("mo"): components.month = (components.month ?? 0) + Int(amount)
            case "m": components.minute = (components.minute ?? 0) + Int(amount * 60) / 60
                if amount != amount.rounded() { components.second = (components.second ?? 0) + Int(amount * 60) % 60 }
            case "h": components.minute = (components.minute ?? 0) + Int(amount * 60)
            case "d": components.day = (components.day ?? 0) + Int(amount)
            case "w": components.day = (components.day ?? 0) + Int(amount * 7)
            case "f": components.day = (components.day ?? 0) + Int(amount * 14)
            case "y": components.year = (components.year ?? 0) + Int(amount)
            default: break
            }
        }
        // Everything typed must have been understood.
        let leftover = text.replacing(Patterns.span, with: "")
            .replacingOccurrences(of: "and", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ,+"))
        return any && leftover.isEmpty ? components : nil
    }

    // MARK: Answers

    private static func between(_ from: Date, _ to: Date, unit: String, question: String) -> Calculator.Result {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: from), end = calendar.startOfDay(for: to)
        let value: String
        switch unit {
        case "weeks":
            let days = calendar.dateComponents([.day], from: start, to: end).day ?? 0
            value = Calculator.format(abs(Double(days)) / 7, significant: 3) + " weeks"
        case "months":
            let months = calendar.dateComponents([.month, .day], from: start, to: end)
            value = "\(abs(months.month ?? 0)) months, \(abs(months.day ?? 0)) days"
        case "years":
            let days = calendar.dateComponents([.day], from: start, to: end).day ?? 0
            value = Calculator.format(abs(Double(days)) / 365.2425, significant: 3) + " years"
        case "hours":
            value = Calculator.format(abs(to.timeIntervalSince(from)) / 3600, significant: 4) + " hours"
        case "minutes":
            value = Calculator.format((abs(to.timeIntervalSince(from)) / 60).rounded()) + " minutes"
        case "time", "how long":
            let formatter = DateComponentsFormatter()
            formatter.unitsStyle = .full
            formatter.allowedUnits = [.year, .month, .day, .hour, .minute]
            formatter.maximumUnitCount = 3
            value = formatter.string(from: from, to: to > from ? to : from) ?? ""
        default:
            let days = calendar.dateComponents([.day], from: start, to: end).day ?? 0
            value = "\(Calculator.format(Double(abs(days)))) \(abs(days) == 1 ? "day" : "days")"
        }
        return Calculator.Result(value: value, question: "\(question) (\(long(to, time: false)))", plain: value, label: "Date")
    }

    private static func describe(_ date: Date, question: String, time: Bool = false) -> Calculator.Result {
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()),
                                                   to: Calendar.current.startOfDay(for: date)).day ?? 0
        let relative = days == 0 ? "today" : days > 0 ? "in \(Calculator.format(Double(days))) days" : "\(Calculator.format(Double(-days))) days ago"
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = time ? [.withInternetDateTime] : [.withFullDate]
        return Calculator.Result(value: long(date, time: time), question: "\(question) (\(relative))", plain: formatter.string(from: date), label: "Date")
    }

    private static func long(_ date: Date, time: Bool) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour(time ? .defaultDigits(amPM: .abbreviated) : .omitted)
            .minute(time ? .twoDigits : .omitted))
    }
}

private extension DateComponents {
    func scaled(_ sign: Int) -> DateComponents {
        var c = self
        c.year = c.year.map { $0 * sign }
        c.month = c.month.map { $0 * sign }
        c.day = c.day.map { $0 * sign }
        c.hour = c.hour.map { $0 * sign }
        c.minute = c.minute.map { $0 * sign }
        c.second = c.second.map { $0 * sign }
        return c
    }
}

/// The patterns the date and time answers read, made once: a regex literal is parsed again
/// every time it is evaluated, and these run on every keystroke.
private enum Patterns {
    nonisolated(unsafe) static let clock = /^(\d{1,2})(?::(\d{2}))?\s*(am|pm|a\.m\.|p\.m\.|a|p)?(?=\s|$)/
    nonisolated(unsafe) static let timestamp = /(?:unix\s+)?(\d{10}|\d{13})(?:\s+(?:to|in|as)\s+date)?/
    nonisolated(unsafe) static let between = /(?:how many\s+)?(days|weeks|months|years|hours|minutes|time|how long)\s+(until|till|til|to|since|from|before)\s+(.+)/
    nonisolated(unsafe) static let offset = /(today|now|tomorrow|yesterday)\s*([+-])\s*(.+)/
    nonisolated(unsafe) static let inSpan = /in\s+(.+)/
    nonisolated(unsafe) static let relative = /(.+?)\s+(from now|from today|later|ago|before now|earlier)/
    nonisolated(unsafe) static let span = /(\d+(?:\.\d+)?|an?|one|two|three|four|five|six|seven|eight|nine|ten)\s*(seconds?|secs?|s|minutes?|mins?|m|hours?|hrs?|h|days?|d|weeks?|wks?|w|fortnights?|months?|mos?|years?|yrs?|y)\b/
}
