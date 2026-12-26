import Foundation
import Synchronization

/// Something to do or to be at, read from a line as people write it: "lunch with sam friday 1pm", "remind me to call the bank at 3".
nonisolated struct Appointment: Hashable, Sendable {
    enum Kind: Sendable { case event, reminder }
    enum Every: Hashable, Sendable { case day(Int), weekdays, week(Int, on: Int?), month(Int), year }
    var kind = Kind.event
    var title = ""
    var start: Date?
    var end: Date?
    /// A day without a time.
    var isAllDay = false
    var every: Every?
    var place: String?
    /// It was asked for in so many words, or has a time: not merely a title with a day in it.
    var isPlain = false

    // MARK: Reading

    static func read(_ text: String, now: Date = .now) -> Appointment? { var reading = Reading(text, now); return reading.plan() }

    private struct Reading {
        /// What hasn't been read yet, and the same in lower case: a piece read becomes a bar, so what stood around it doesn't run together.
        private var rest: String, plan_ = Appointment()
        private let now: Date, calendar = Calendar.current
        private var day: Date?, hour: Int?, minute = 0, until: (hour: Int, minute: Int)?, span: TimeInterval?, exact: Date?
        /// Only "at 9", which could be either half of the day.
        private var isEither = false

        init(_ text: String, _ now: Date) { rest = text.trimmed; self.now = now }

        mutating func plan() -> Appointment? {
            var asked = false
            if let said = take(#"^(?:please\s+)?(?:remind me(?: to| about| that)?|reminder(?: to)?:?|remember to|don['’]?t forget to|to-?do:?)\s+"#) { _ = said; plan_.kind = .reminder; asked = true }
            else if take(#"^(?:add|create|make|new|schedule|book|put)\s+(?:an?\s+|in\s+an?\s+)?(?:new\s+)?(?:calendar\s+)?(?:event|appointment)(?:\s+for|\s+called|:)?\s+"#) != nil || take(#"^schedule\s+(?:an?\s+)?"#) != nil || take(#"^event:?\s+"#) != nil { asked = true }
            rest = rest.trimmed
            guard rest.count >= 2 else { return nil }
            // Its dashes would be read as hours.
            if let m = take(#"\b(?:on )?(\d{4})-(\d{1,2})-(\d{1,2})\b"#) { day = date(Int(m[1]), Int(m[2]), Int(m[3])) }
            repeats(); lengths(); times(); days()
            if plan_.kind == .event { asked ? _ = take(#"^(?:to|about)\s+"#) : () }
            // "remind me tomorrow to call": the "to" is left where the day was.
            if plan_.kind == .reminder { _ = take(#"^[|\s]*(?:to|about|that)\s+"#) }
            title()
            guard plan_.title.contains(where: \.isLetter) else { return nil }
            settle()
            guard asked || plan_.start != nil else { return nil }
            plan_.isPlain = asked || hour != nil || exact != nil
            return plan_
        }

        /// Reads a piece and takes it out. Groups as they matched, "" for one that didn't.
        private mutating func take(_ pattern: String) -> [String]? {
            guard let regex = Reading.regex(pattern), let match = regex.firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest)), let whole = Range(match.range, in: rest) else { return nil }
            let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: rest).map { rest[$0].lowercased() } ?? "" }
            rest.replaceSubrange(whole, with: whole.lowerBound == rest.startIndex ? "" : " | ")
            return groups
        }

        private static func regex(_ pattern: String) -> NSRegularExpression? { kept.withLock { kept in if let known = kept[pattern] { return known }; let made = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive); kept[pattern] = made; return made } }
        private static let kept = Mutex([String: NSRegularExpression]())

        private static let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        private static let weekday = "(sun(?:day)?|mon(?:day)?|tue(?:s|sday)?|wed(?:nesday|s)?|thu(?:r|rs|rsday)?|fri(?:day)?|sat(?:urday)?)"
        private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        private static let month = "(jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?)"
        private static func weekday(_ said: String) -> Int { (names.firstIndex { $0.hasPrefix(said.prefix(3)) } ?? 0) + 1 }
        private static func count(_ said: String) -> Double { ["a": 1, "an": 1, "one": 1, "half": 0.5, "half an": 0.5, "half a": 0.5, "two": 2, "a couple of": 2, "couple of": 2, "three": 3, "four": 4, "five": 5, "six": 6, "ten": 10, "fifteen": 15, "twenty": 20, "thirty": 30][said] ?? Double(said) ?? 0 }
        private static let counts = #"(\d+(?:\.\d+)?|half an?|half|an?|one|two|(?:a )?couple of|three|four|five|six|ten|fifteen|twenty|thirty)"#
        private static func seconds(_ unit: String) -> Double { unit.hasPrefix("m") ? 60 : unit.hasPrefix("h") ? 3600 : unit.hasPrefix("d") ? 86400 : 604_800 }

        private mutating func repeats() {
            if take(#"\b(?:every|each) (?:weekday|work ?day)s?\b"#) != nil { plan_.every = .weekdays }
            else if let m = take(#"\b(?:every|each) (other |second )?"# + Reading.weekday + #"s?\b"#) { let on = Reading.weekday(m[2]); plan_.every = .week(m[1].isEmpty ? 1 : 2, on: on); day = next(on) }
            else if let m = take(#"\b(?:every|each) (other |second |\d+ )?(day|week|month|year)s?\b"#) {
                let n = m[1].isEmpty ? 1 : max(1, Int(m[1].trimmed) ?? 2)
                plan_.every = switch m[2] { case "day": .day(n); case "week": .week(n, on: nil); case "month": .month(n); default: .year }
            } else if let m = take(#"\b(daily|weekly|monthly|yearly|annually)\b"#) { plan_.every = switch m[1] { case "daily": .day(1); case "weekly": .week(1, on: nil); case "monthly": .month(1); default: .year } }
        }

        private mutating func lengths() {
            if let m = take(#"\bfor "# + Reading.counts + #" ?(and a half )?(minutes?|mins?|hours?|hrs?|h|m)\b"#) { span = (Reading.count(m[1]) + (m[2].isEmpty ? 0 : 0.5)) * Reading.seconds(m[3]) }
            if let m = take(#"\bin "# + Reading.counts + #" ?(and a half )?(minutes?|mins?|hours?|hrs?|h)\b"#) { exact = now.addingTimeInterval((Reading.count(m[1]) + (m[2].isEmpty ? 0 : 0.5)) * Reading.seconds(m[3])) }
            else if let m = take(#"\bin "# + Reading.counts + #" ?(days?|weeks?)\b"#) { day = calendar.date(byAdding: .day, value: Int(Reading.count(m[1]) * (m[2].hasPrefix("w") ? 7 : 1)), to: now) }
            else if let m = take(#"\bin "# + Reading.counts + #" ?months?\b"#) { day = calendar.date(byAdding: .month, value: Int(Reading.count(m[1])), to: now) }
        }

        private mutating func times() {
            let half = #"(\d{1,2})(?:[:.](\d{2}))? ?(am|pm|a\.m\.|p\.m\.)?"#
            // "3-4pm", "from 3 to 4:30", "9am until 5pm"
            if let m = take(#"\b(?:from |between |at )?"# + half + #" ?(?:-|–|to|until|till|and) ?"# + half + #"(?![\w/])"#), let a = Int(m[1]), let b = Int(m[4]), a < 25, b < 25, !(m[2].isEmpty && m[3].isEmpty && m[5].isEmpty && m[6].isEmpty && !m[0].hasPrefix("from") && !m[0].hasPrefix("between") && !m[0].hasPrefix("at")) {
                let late = m[6].isEmpty ? m[3] : m[6]
                // "11-1pm" starts in the morning.
                let first = !m[3].isEmpty ? clock(a, m[3]) : m[6].isEmpty ? guess(a) : (a % 12) > (b % 12) && m[6].hasPrefix("p") ? a : clock(a, m[6])
                hour = first; minute = Int(m[2]) ?? 0
                var last = late.isEmpty ? guess(b) : clock(b, m[6].isEmpty ? m[3] : m[6])
                if last < first, last + 12 < 24 { last += 12 }
                until = (last, Int(m[5]) ?? 0)
            } else if let m = take(#"\b(?:at |by |from |@ ?)?(\d{1,2}):(\d{2}) ?(am|pm|a\.m\.|p\.m\.)?(?![\w/.])"#) ?? take(#"\bat (\d{1,2})\.(\d{2}) ?(am|pm)?(?![\w/.])"#) ?? take(#"\b(\d{1,2})\.(\d{2}) ?(am|pm)\b"#), let h = Int(m[1]), h < 25, let min = Int(m[2]), min < 60 { hour = m[3].isEmpty ? (h < 7 && !m[1].hasPrefix("0") ? h + 12 : h) : clock(h, m[3]); minute = min }
            else if let m = take(#"\b(?:at |by |from |@ ?)?(\d{1,2}) ?(am|pm|a\.m\.|p\.m\.)(?!\w)"#), let h = Int(m[1]), h < 13 { hour = clock(h, m[2]) }
            else if let m = take(#"(?:\bat |\bby |@ ?)(?:half past )(\d{1,2})\b"#), let h = Int(m[1]), h < 13 { hour = guess(h); minute = 30; isEither = true }
            else if let m = take(#"(?:\bat |\bby |@ ?)(\d{1,2})(?: ?o['’]?clock)?(?![\w/:.-]| ?(?:%|people|percent))"#), let h = Int(m[1]), h < 24 { hour = guess(h); isEither = h < 12 }
            else if let m = take(#"\b(?:at |by )?(noon|midday|midnight|lunchtime)\b"#) { hour = m[1] == "midnight" ? 0 : 12; if m[1] == "midnight" { day = calendar.date(byAdding: .day, value: 1, to: day ?? now) } }
            if let m = take(#"\b(?:in the |at |on )?(?:(this|tomorrow) )?(morning|afternoon|evening|night)\b(?!['’])"#) {
                if m[1] == "tomorrow" { day = calendar.date(byAdding: .day, value: 1, to: now) } else if m[1] == "this" { day = now }
                if let h = hour { if m[2] == "morning" { if h == 12 { hour = 0 } else if h > 12, !m[0].contains("pm") { hour = h - 12 } } else if h < 12 { hour = h + 12 } } else { hour = ["morning": 9, "afternoon": 14, "evening": 18, "night": 20][m[2]] }
            }
        }

        private mutating func days() {
            if take(#"\b(?:the )?day after tomorrow\b"#) != nil { day = calendar.date(byAdding: .day, value: 2, to: now) }
            else if take(#"\b(?:tomorrow|tmrw?|tomoz)\b"#) != nil { day = calendar.date(byAdding: .day, value: 1, to: now) }
            else if take(#"\btonight\b"#) != nil { day = now; if let h = hour { if h < 12 { hour = h + 12 } } else { hour = 19 } }
            else if take(#"\btoday\b"#) != nil { day = now }
            else if let m = take(#"\b(?:on )?(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?(?![\w/])"#), let a = Int(m[1]), let b = Int(m[2]) {
                let monthFirst = (DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: .current) ?? "d/M").hasPrefix("M"), year = Int(m[3]).map { $0 < 100 ? $0 + 2000 : $0 }
                day = date(year, monthFirst ? a : b, monthFirst ? b : a)
            }
            else if let m = take(#"\b(?:on )?(?:"# + Reading.weekday + #",? )?(?:the )?(\d{1,2})(?:st|nd|rd|th)? (?:of )?"# + Reading.month + #"(?:,? (\d{4}))?\b"#), let d = Int(m[2]) { day = date(Int(m[4]), month(m[3]), d) }
            else if let m = take(#"\b(?:on )?(?:"# + Reading.weekday + #",? )?"# + Reading.month + #" (?:the )?(\d{1,2})(?:st|nd|rd|th)?(?:,? (\d{4}))?\b(?!:)"#), let d = Int(m[3]) { day = date(Int(m[4]), month(m[2]), d) }
            else if let m = take(#"\b(?:on )?the (\d{1,2})(?:st|nd|rd|th)\b"#), let d = Int(m[1]) { day = calendar.nextDate(after: calendar.startOfDay(for: now).addingTimeInterval(-1), matching: DateComponents(day: d), matchingPolicy: .strict) }
            // The full name anywhere; the short one only where a day would stand: "sat" and "sun" are words.
            else if let m = take(#"\b(next |this |on |coming )?("# + Reading.names.joined(separator: "|") + #")\b(?!['’])"#) { weekday(m[2], m[1]) }
            else if let m = take(#"\b(next |this |on )"# + Reading.weekday + #"\b(?!['’])"#) { weekday(m[2], m[1]) }
            else if hour != nil || exact != nil, let m = take(#"\|? ?\b"# + Reading.weekday + #"\b(?=\s*(?:\||$))"#) { weekday(m[1], "") }
            else if let m = take(#"\bnext (week|month|year)\b"#) { day = m[1] == "week" ? next(2) : calendar.date(byAdding: m[1] == "month" ? .month : .year, value: 1, to: now) }
            else if take(#"\b(?:this |on the |at the )weekend\b"#) != nil { day = next(7) }
        }

        private mutating func weekday(_ said: String, _ which: String) {
            let on = Reading.weekday(said), soon = next(on)
            // "Next Friday" on a Wednesday is the one of next week; on a Saturday the coming one is that already.
            let sameWeek = calendar.isDate(soon, equalTo: now, toGranularity: .weekOfYear)
            day = which.hasPrefix("next") && sameWeek ? calendar.date(byAdding: .day, value: 7, to: soon) : soon
        }

        /// The next such day: today only if its time is still to come.
        private func next(_ on: Int) -> Date {
            if calendar.component(.weekday, from: now) == on, let hour, let then = calendar.date(bySettingHour: min(hour, 23), minute: minute, second: 0, of: now), then > now { return now }
            return calendar.nextDate(after: now, matching: DateComponents(weekday: on), matchingPolicy: .nextTime) ?? now
        }

        private func month(_ said: String) -> Int { (Reading.months.firstIndex(of: String(said.prefix(3))) ?? 0) + 1 }

        /// Without a year, the next one to come.
        private func date(_ year: Int?, _ month: Int?, _ day: Int?) -> Date? {
            guard let month, let day, (1...12).contains(month), (1...31).contains(day) else { return nil }
            let this = calendar.component(.year, from: now)
            guard let made = calendar.date(from: DateComponents(year: year ?? this, month: month, day: day)), calendar.component(.day, from: made) == day else { return nil }
            return year == nil && made < calendar.startOfDay(for: now) ? calendar.date(byAdding: .year, value: 1, to: made) : made
        }

        private func clock(_ h: Int, _ half: String) -> Int { half.hasPrefix("p") ? (h % 12) + 12 : half.hasPrefix("a") ? h % 12 : h }
        /// "At 3" is in the afternoon, "at 9" in the morning.
        private func guess(_ h: Int) -> Int { h > 0 && (h < 7 || h < 12 && isLate) ? h + 12 : h }
        private var isLate: Bool { rest.range(of: #"\b(dinner|supper|tea|drinks|pub|party|movie|film|cinema|theatre|concert|gig|show|date)\b"#, options: [.regularExpression, .caseInsensitive]) != nil }

        private mutating func title() {
            var said = rest
            // "lunch at luigi's": where, once the times are gone. Short, and not "at least".
            if plan_.kind == .event, let regex = Reading.regex(#"\b(?:at|in|@) ((?:the )?(?!least|all|once|home\b|first)[^|]{2,48}?)\s*(?:\||$)"#), let m = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said)), let whole = Range(m.range, in: said), let name = Range(m.range(at: 1), in: said), whole.lowerBound > said.startIndex {
                plan_.place = String(said[name]).trimmed
                said.replaceSubrange(whole, with: " | ")
            }
            var parts = said.split(separator: "|").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–")) }.filter { !$0.isEmpty }
            // Words that led to what was taken out.
            for n in parts.indices { parts[n] = parts[n].replacingOccurrences(of: #"\s+(?:on|at|by|from|in|for|starting|and)$"#, with: "", options: [.regularExpression, .caseInsensitive]).replacingOccurrences(of: #"^(?:on|at|by|from)$"#, with: "", options: [.regularExpression, .caseInsensitive]) }
            let whole = parts.filter { !$0.isEmpty }.joined(separator: " ")
            plan_.title = whole.prefix(1).uppercased() + whole.dropFirst()
            if let place = plan_.place { plan_.place = place.prefix(1).uppercased() + place.dropFirst() }
        }

        private mutating func settle() {
            if let exact { plan_.start = calendar.date(bySetting: .second, value: 0, of: exact).map { $0 > exact ? $0.addingTimeInterval(-60) : $0 } }
            else if let hour {
                var start = calendar.date(bySettingHour: min(hour, 23), minute: minute, second: 0, of: day ?? now) ?? now
                // Without a day, the next time it is that late: "at 9" in the afternoon is this evening, "9am" is tomorrow.
                if day == nil, start <= now {
                    if hour < 12, let evening = calendar.date(byAdding: .hour, value: 12, to: start), evening > now, isEither, plan_.kind == .reminder || hour < 10 { start = evening } else { start = calendar.date(byAdding: .day, value: 1, to: start) ?? start }
                }
                if plan_.every == .weekdays { while calendar.isDateInWeekend(start) { start = calendar.date(byAdding: .day, value: 1, to: start) ?? start } }
                plan_.start = start
            } else if let day { plan_.start = calendar.startOfDay(for: day); plan_.isAllDay = true }
            else if plan_.every != nil { plan_.start = calendar.startOfDay(for: now); plan_.isAllDay = true }
            guard plan_.kind == .event, let start = plan_.start, !plan_.isAllDay else { return }
            if let until, let end = calendar.date(bySettingHour: min(until.hour, 23), minute: until.minute, second: 0, of: start) { plan_.end = end > start ? end : calendar.date(byAdding: .day, value: 1, to: end) } else { plan_.end = start.addingTimeInterval(span ?? 3600) }
        }

    }
}
