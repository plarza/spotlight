import Foundation

/// The clocks of the world by the names people call them: cities,
/// countries, abbreviations.
enum Zones {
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
        "local": "local", "my time": "local", "local time": "local",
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

    /// The clock a name stands for and how to write the name; nil for yours.
    static func zone(_ name: String) -> (zone: TimeZone?, name: String)? {
        let key = name.trimmed.lowercased()
        guard !key.isEmpty else { return nil }
        if let id = places[key] ?? cities[key] {
            if id == "local" { return (nil, "your time") }
            guard let zone = TimeZone(identifier: id) else { return nil }
            return (zone, key.count <= 4 ? key.uppercased() : key.capitalized)
        }
        if (3...5).contains(key.count), key.allSatisfy(\.isLetter), let zone = TimeZone(abbreviation: key.uppercased()) {
            return (zone, key.uppercased())
        }
        return nil
    }

    /// The longest place named by the first few of `words`: "new york" out
    /// of ["new", "york", "+", …]. The count is how many words it took.
    static func match(_ words: [String]) -> (zone: TimeZone?, name: String, count: Int)? {
        for count in stride(from: min(4, words.count), through: 1, by: -1) {
            if let found = zone(words.prefix(count).joined(separator: " ")) { return (found.zone, found.name, count) }
        }
        return nil
    }
}

/// Days and times written out: "dec 25", "25 december 2026", "2026-12-25",
/// "next friday", "christmas", "3pm", "15:30", "noon". The lexer asks at
/// the start of each word.
enum DateLiterals {
    enum Literal {
        case moment(Moment)
        case clock(Int, Int, Int)
    }

    private static let months = "january|february|march|april|may|june|july|august|september|october|november|december|"
        + "jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec"
    private static let end = #"(?![\p{L}\d])"#

    private static func regex(_ pattern: String) -> Regex<AnyRegexOutput> {
        try! Regex("^(?:" + pattern + ")" + end).ignoresCase()
    }

    private static let iso = regex(#"(\d{4})-(\d{1,2})-(\d{1,2})(?:t(\d{1,2}):(\d{2})(?::(\d{2}))?(z)?)?"#)
    private static let slashed = regex(#"(\d{1,2})[/.](\d{1,2})[/.](\d{4})"#)
    private static let monthFirst = regex("(\(months))\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?:,?\\s+(\\d{4}))?")
    private static let dayFirst = regex("(\\d{1,2})(?:st|nd|rd|th)?\\s*(?:of\\s+)?(\(months))\\.?(?:,?\\s+(\\d{4}))?")
    private static let monthYear = regex("(\(months))\\.?\\s+(\\d{4})")
    private static let weekday = regex("(?:(next|last|this|coming)\\s+)?(monday|tuesday|wednesday|thursday|friday|saturday|sunday)"
        + "|(next|last|this)\\s+(mon|tues|tue|wed|thurs|thur|thu|fri|sat|sun)")
    private static let relative = regex(#"(next|last)\s+(week|month|year)"#)
    private static let holiday = regex(#"christmas eve|christmas day|christmas|xmas|new year['’]?s eve|new year['’]?s day|new year['’]?s|new year"#
        + #"|halloween|valentine['’]?s day|valentine['’]?s|st\.? patrick['’]?s day|st\.? patrick['’]?s|thanksgiving|easter"#
        + #"|independence day|(?:4th|fourth) of july"#)
    private static let clock = regex(#"(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\s*(am|pm|a\.m\.|p\.m\.))?|(\d{1,2})\s*(am|pm|a\.m\.|p\.m\.)|(noon|midday|midnight)"#)

    /// The first letters a written day can start with, so most words are
    /// passed over without a search.
    private static let starts: Set<String> = [
        "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec", "mon", "tue", "wed", "thu",
        "fri", "sat", "sun", "nex", "las", "thi", "com", "chr", "xma", "new", "hal", "val", "st.", "st ", "tha", "eas",
        "ind", "fou", "noo", "mid",
    ]

    /// A day or time at the start of `text`, and how many characters it took.
    static func match(_ text: Substring) -> (Literal, Int)? {
        guard let first = text.first else { return nil }
        if first.isNumber {
            // Only worth a search when the number is followed by what a date
            // or time has: a separator, "am"/"pm", "st"/"th", or a month.
            let rest = text.drop { $0.isNumber }
            guard let next = rest.first, ":-/. apAPsSnNrRtTojJfFmMaAsSdD".contains(next) else { return nil }
            for (pattern, read) in [(iso, readISO), (slashed, readSlashed), (clock, readClock), (dayFirst, readDayFirst)] as [(Regex<AnyRegexOutput>, (Regex<AnyRegexOutput>.Match) -> Literal?)] {
                if let found = text.prefixMatch(of: pattern), let literal = read(found) {
                    return (literal, text.distance(from: text.startIndex, to: found.range.upperBound))
                }
            }
            return nil
        }
        guard first.isLetter, starts.contains(String(text.prefix(3)).lowercased()) else { return nil }
        for (pattern, read) in [(holiday, readHoliday), (monthFirst, readMonthFirst), (monthYear, readMonthYear), (weekday, readWeekday),
                                (relative, readRelative), (clock, readClock)] as [(Regex<AnyRegexOutput>, (Regex<AnyRegexOutput>.Match) -> Literal?)] {
            if let found = text.prefixMatch(of: pattern), let literal = read(found) {
                return (literal, text.distance(from: text.startIndex, to: found.range.upperBound))
            }
        }
        return nil
    }

    // MARK: Reading each form

    private static func group(_ match: Regex<AnyRegexOutput>.Match, _ index: Int) -> String? {
        guard index < match.output.count, let text = match.output[index].substring else { return nil }
        return String(text).lowercased()
    }

    private static func int(_ match: Regex<AnyRegexOutput>.Match, _ index: Int) -> Int? { group(match, index).flatMap { Int($0) } }

    private static func month(_ name: String) -> Int? {
        ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"].firstIndex(of: String(name.prefix(3))).map { $0 + 1 }
    }

    /// A day of the year; with no year, the next time it comes round.
    static func day(year: Int?, month: Int, day: Int) -> Moment? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func make(_ year: Int) -> Date? {
            let parts = DateComponents(year: year, month: month, day: day)
            guard let date = calendar.date(from: parts), calendar.component(.day, from: date) == day,
                  calendar.component(.month, from: date) == month else { return nil }
            return date
        }
        if let year {
            return make(year).map { Moment.day($0) }
        }
        let this = calendar.component(.year, from: today)
        for year in [this, this + 1, this + 2, this + 3, this + 4] {
            if let date = make(year), date >= today { return .day(date, yearGiven: false) }
        }
        return nil
    }

    private static func readISO(_ m: Regex<AnyRegexOutput>.Match) -> Literal? {
        guard let year = int(m, 1), let month = int(m, 2), let day = int(m, 3), var moment = self.day(year: year, month: month, day: day)
        else { return nil }
        if let hour = int(m, 4), let minute = int(m, 5), hour < 24, minute < 60 {
            if group(m, 7) != nil { moment = moment.reread(in: TimeZone(identifier: "UTC")!) }
            moment = moment.at(.clock(hour, minute, int(m, 6) ?? 0))
        }
        return .moment(moment)
    }

    private static let monthFirstLocale: Bool = {
        let format = DateFormatter.dateFormat(fromTemplate: "Mdy", options: 0, locale: .current) ?? "d/M/y"
        return (format.firstIndex(of: "M") ?? format.endIndex) < (format.firstIndex(of: "d") ?? format.endIndex)
    }()

    private static func readSlashed(_ m: Regex<AnyRegexOutput>.Match) -> Literal? {
        guard let a = int(m, 1), let b = int(m, 2), let year = int(m, 3) else { return nil }
        // Written the way this Mac writes dates, unless only the other way
        // makes sense: 25/12/2026 is never the 12th of the 25th month.
        var (month, day) = monthFirstLocale ? (a, b) : (b, a)
        if month > 12, day <= 12 { (month, day) = (day, month) }
        return self.day(year: year, month: month, day: day).map(Literal.moment)
    }

    private static func readMonthFirst(_ m: Regex<AnyRegexOutput>.Match) -> Literal? {
        guard let name = group(m, 1), let month = month(name), let day = int(m, 2) else { return nil }
        return self.day(year: int(m, 3), month: month, day: day).map(Literal.moment)
    }

    private static func readDayFirst(_ m: Regex<AnyRegexOutput>.Match) -> Literal? {
        guard let day = int(m, 1), let name = group(m, 2), let month = month(name) else { return nil }
        return self.day(year: int(m, 3), month: month, day: day).map(Literal.moment)
    }

    private static func readMonthYear(_ m: Regex<AnyRegexOutput>.Match) -> Literal? {
        guard let name = group(m, 1), let month = month(name), let year = int(m, 2) else { return nil }
        return self.day(year: year, month: month, day: 1).map(Literal.moment)
    }

    private static func readWeekday(_ m: Regex<AnyRegexOutput>.Match) -> Literal? {
        let modifier = group(m, 1) ?? group(m, 3)
        guard let name = group(m, 2) ?? group(m, 4) else { return nil }
        let names = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        guard let index = names.firstIndex(of: String(name.prefix(3))) else { return nil }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let todayIndex = calendar.component(.weekday, from: today) - 1
        var ahead = (index - todayIndex + 7) % 7
        switch modifier {
        case "next": if ahead == 0 { ahead = 7 }
        case "last": ahead = ahead == 0 ? -7 : ahead - 7
        default: break
        }
        return calendar.date(byAdding: .day, value: ahead, to: today).map { .moment(.day($0)) }
    }

    private static func readRelative(_ m: Regex<AnyRegexOutput>.Match) -> Literal? {
        guard let which = group(m, 1), let unit = group(m, 2) else { return nil }
        let component: Calendar.Component = unit == "week" ? .weekOfYear : unit == "month" ? .month : .year
        let today = Calendar.current.startOfDay(for: Date())
        return Calendar.current.date(byAdding: component, value: which == "next" ? 1 : -1, to: today).map { .moment(.day($0)) }
    }

    private static func readHoliday(_ m: Regex<AnyRegexOutput>.Match) -> Literal? {
        guard let name = group(m, 0) else { return nil }
        return Holidays.next(name).map { .moment(.day($0, yearGiven: false)) }
    }

    private static func readClock(_ m: Regex<AnyRegexOutput>.Match) -> Literal? {
        if let word = group(m, 7) { return word == "midnight" ? .clock(0, 0, 0) : .clock(12, 0, 0) }
        let (hourText, meridiem) = group(m, 1) != nil ? (group(m, 1), group(m, 4)) : (group(m, 5), group(m, 6))
        guard var hour = hourText.flatMap({ Int($0) }) else { return nil }
        let minute = int(m, 2) ?? 0, second = int(m, 3) ?? 0
        guard hour < 24, minute < 60, second < 60 else { return nil }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            if meridiem.hasPrefix("p"), hour != 12 { hour += 12 }
            if meridiem.hasPrefix("a"), hour == 12 { hour = 0 }
        }
        return .clock(hour, minute, second)
    }
}

/// The next time a holiday comes round.
enum Holidays {
    static func next(_ text: String) -> Date? {
        let name = text.lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: ".", with: "")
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
        case "new year", "new years", "new years day": return fixed(1, 1)
        case "new years eve": return fixed(12, 31)
        case "halloween": return fixed(10, 31)
        case "valentines", "valentines day": return fixed(2, 14)
        case "st patricks day", "st patricks": return fixed(3, 17)
        case "independence day", "4th of july", "fourth of july": return fixed(7, 4)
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
}

/// How a moment and a span of time read.
enum TimeText {
    /// The moment on its clock: "15:00", "Fri 15:00", "Friday, 25 December 2026".
    static func value(_ moment: Moment) -> String {
        let zone = moment.zone ?? .current
        guard moment.hasTime else {
            return moment.date.formatted(Date.FormatStyle(date: .complete, time: .omitted, timeZone: zone))
        }
        var calendar = Calendar.current
        calendar.timeZone = zone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: moment.date)).day ?? 0
        let template = days == 0 ? "jmm"
            : abs(days) <= 6 ? "EEEEjmm"
            : calendar.component(.year, from: moment.date) == calendar.component(.year, from: Date()) ? "EEEdMMMjmm" : "EEEdMMMyjmm"
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.locale = .current
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: moment.date)
    }

    /// The moment as text to copy: the day as 2026-12-25, a time in ISO 8601.
    static func plain(_ moment: Moment) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = moment.zone ?? .current
        formatter.formatOptions = moment.hasTime ? [.withInternetDateTime] : [.withFullDate]
        return formatter.string(from: moment.date)
    }

    /// What helps read it: how far the clock is from yours, or how far off
    /// the day is.
    static func context(_ moment: Moment) -> String {
        if let zone = moment.zone {
            let hours = Double(zone.secondsFromGMT(for: moment.date) - TimeZone.current.secondsFromGMT(for: moment.date)) / 3600
            return hours == 0 ? "same as you" : (hours > 0 ? "+" : "−") + Calculator.format(abs(hours)) + "h from you"
        }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: moment.date)).day ?? 0
        if moment.hasTime, abs(moment.date.timeIntervalSinceNow) < 20 * 3600 {
            let seconds = (moment.date.timeIntervalSinceNow / 60).rounded() * 60
            if seconds == 0 { return "now" }
            let span = TimeText.span(.span(abs(seconds)))
            return seconds > 0 ? "in " + span : span + " ago"
        }
        switch days {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        case 2...: return "in \(Calculator.format(Double(days))) days"
        default: return "\(Calculator.format(Double(-days))) days ago"
        }
    }

    /// A span in the units that read best: "26 days", "3 hours, 20 minutes".
    static func span(_ quantity: Quantity) -> String {
        let sign = quantity.value < 0 ? "−" : ""
        if quantity.unit?.symbol == "day" {
            let days = abs(quantity.value)
            return sign + Calculator.format(days) + (days == 1 ? " day" : " days")
        }
        let seconds = abs(quantity.base)
        if seconds < 1 { return sign + Calculator.format(seconds * 1000, significant: 4) + " ms" }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 3
        formatter.allowedUnits = seconds < 3600 ? [.minute, .second] : seconds < 86400 * 2 ? [.day, .hour, .minute] : [.year, .month, .day, .hour, .minute]
        let anchor = Date()
        let text = formatter.string(from: anchor, to: anchor.addingTimeInterval(seconds.rounded())) ?? Calculator.format(seconds) + " s"
        return sign + text
    }
}
