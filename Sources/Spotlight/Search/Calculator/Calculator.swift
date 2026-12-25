import Foundation

/// Answers as you type: arithmetic, units, money, number bases, dates, time
/// zones and timestamps, in any combination. The line is read as one
/// expression (see `Expression`), so "100 usd to yen * 10",
/// "days until christmas in weeks" and "3pm london in tokyo + 2h" all work.
enum Calculator {
    struct Result {
        /// The answer as shown: "8.05 km".
        var value: String
        /// What was understood: "5 mi =".
        var question: String
        /// The answer as plain text to copy: "8.04672".
        var plain: String
        var label = "Calculator"
        /// The unit at the end of `value`, which reads better set apart from the number.
        var unit = ""
        /// What helps to read the answer: the rate it was worked out at, whose clock it is.
        var note = ""
        fileprivate var currency = ""
        /// Waiting for exchange rates.
        var isPending = false
    }

    static func evaluate(_ raw: String) -> Result? {
        let original = raw.trimmed
        let text = expandWords(rewrite(clean(raw)))
        guard !text.isEmpty, text.count < 300, var parser = Expression(text) else { return nil }
        let value: Value
        do {
            value = try parser.evaluate()
        } catch CalcError.needsRates {
            guard Pref.calculatorRates.value else { return nil }
            Rates.shared.refreshIfNeeded()
            if Rates.shared.isUnreachable {
                return Result(value: "No exchange rates yet", question: "They come by themselves when this Mac is online", plain: "", label: "Currency", isPending: true)
            }
            return Result(value: "…", question: original, plain: "", label: "Fetching exchange rates", isPending: true)
        } catch {
            return nil
        }
        switch value {
        case .moment(let moment):
            // A day named outright is worth answering ("christmas"); a time
            // alone ("3pm", "now") only once something is done with it.
            guard parser.didCalculate || parser.converted || parser.namedDay else { return nil }
            return result(moment, question: original)
        case .quantity(let quantity):
            guard var result = answer(quantity, parser: parser, question: original) else { return nil }
            if parser.usesTime, quantity.isTime || quantity.format == .plain { result.label = "Date" }
            if let day = parser.counted { result.note = TimeText.value(day) }
            // What one of the unit typed is: "1 mi = 1.609 km".
            if result.label == "Conversion", let to = Units.named(result.unit.trimmed) ?? quantity.unit, !to.isTemperature,
               let from = parser.units.first(where: { $0.dims == to.dims && $0.symbol != to.symbol }), !from.isTemperature {
                let one = from.factor / to.factor, shown = result.unit.trimmed
                // The larger of the two as one: "1 km = 1,000 m", not "1 m = 0.001 km".
                result.note = one >= 1 ? "1 \(from.symbol) = \(format(one, significant: 4)) \(shown)" : "1 \(shown) = \(format(1 / one, significant: 4)) \(from.symbol)"
            }
            if result.label == "Currency", let code = Money.code(result.currency) { result.note = Money.rate(from: parser.currencies, to: code) }
            return result
        }
    }

    /// A moment written any way the launcher reads one: "5pm",
    /// "tomorrow 9am", "3pm tokyo", "christmas", "in 2 hours".
    static func moment(_ text: String) -> Date? {
        guard var parser = Expression(expandWords(rewrite(clean(text)))), let moment = try? parser.evaluate().moment else { return nil }
        return moment.date
    }

    /// A span of time written any way: "2h", "1h 30m", "90 min", "an hour".
    static func span(_ text: String) -> TimeInterval? {
        guard var parser = Expression(expandWords(clean(text)), options: .init(minutesForM: true)),
              let span = try? parser.evaluate().quantity, span.isTime else { return nil }
        return span.base
    }

    // MARK: Reading the question

    /// Drops the chatter around a calculation: "what is", "=", "?".
    private static func clean(_ text: String) -> String {
        var t = text.trimmed
        while let last = t.last, "=?".contains(last) { t.removeLast() }
        t = t.trimmed
        let prefixes = ["what is ", "what's ", "whats ", "calculate ", "calc ", "compute ", "convert ", "how much is ",
                        "what day is ", "what day was ", "what day will ", "which day is ", "what date is ", "when is ",
                        "what was ", "what will "]
        var changed = true
        while changed {
            changed = false
            for prefix in prefixes where t.lowercased().hasPrefix(prefix) && t.count > prefix.count {
                t = String(t.dropFirst(prefix.count)).trimmed
                changed = true
            }
        }
        // "christmas be", left from "what day will christmas be".
        if t.lowercased().hasSuffix(" be") { t = String(t.dropLast(3)) }
        return t
    }

    /// Questions asked in words, turned into the expression they mean.
    private static func rewrite(_ text: String) -> String {
        guard mightRewrite(text) else { return text }
        for (pattern, make) in rules {
            if let match = text.wholeMatch(of: pattern) { return make(match) }
        }
        return text
    }

    private static let rules: [(Regex<AnyRegexOutput>, (Regex<AnyRegexOutput>.Match) -> String)] = [
        // "what time is it in tokyo", "what time is it"
        (rx(#"(?:what(?:'s| is)? )?the time(?: in (.+))?|what time is it(?: in (.+))?|current time(?: in (.+))?"#), { m in
            "now in " + (part(m, 1) ?? part(m, 2) ?? part(m, 3) ?? "here")
        }),
        // "how long until friday", "how long ago was christmas"
        (rx(#"how long (until|till|til|since|before) (.+)"#), { m in "time \(part(m, 1)!) \(part(m, 2)!)" }),
        (rx(#"how long ago (?:was|is) (.+)"#), { m in "time since \(part(m, 1)!)" }),
        // "how many days until christmas", "how many cm in an inch"
        (rx(#"how many (\S+) (until|till|til|since|between|before|to) (.+)"#), { m in "\(part(m, 1)!) \(part(m, 2)!) \(part(m, 3)!)" }),
        (rx(#"how many (\S+(?: \S+)?) (?:are )?(?:there )?in (.+)"#), { m in "\(part(m, 2)!) in \(part(m, 1)!)" }),
        // "20 is what % of 80", "what % of 80 is 20", "20 as a % of 80"
        (rx(#"(.+?) is what (?:%|percent|percentage) of (.+)"#), { m in "(\(part(m, 1)!)) / (\(part(m, 2)!)) in %" }),
        (rx(#"what (?:%|percent|percentage) of (.+?) is (.+)"#), { m in "(\(part(m, 2)!)) / (\(part(m, 1)!)) in %" }),
        (rx(#"(.+?) as (?:a )?(?:%|percent|percentage) of (.+)"#), { m in "(\(part(m, 1)!)) / (\(part(m, 2)!)) in %" }),
        // "20% of what is 30": the whole.
        (rx(#"(.+?)% of what is (.+)"#), { m in "(\(part(m, 2)!)) / ((\(part(m, 1)!)) / 100)" }),
    ]

    /// Whether any phrase `rewrite` knows could be in the text: most
    /// searches are names, and skip the patterns.
    private static func mightRewrite(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["time", "how ", "what", "%", "percent"].contains { lower.contains($0) }
    }

    private static func rx(_ pattern: String) -> Regex<AnyRegexOutput> { try! Regex(pattern).ignoresCase() }

    private static func part(_ match: Regex<AnyRegexOutput>.Match, _ index: Int) -> String? {
        guard index < match.output.count, let text = match.output[index].substring else { return nil }
        return String(text)
    }

    /// Units and operators in words: "square feet" → "ft^2", "fl oz" →
    /// "floz", "to the power of" → "^", "percent" → "%".
    private static func expandWords(_ text: String) -> String {
        var t = text
        let replacements: [(String, String)] = [
            ("to the power of", "^"), ("raised to the power of", "^"), ("raised to", "^"), ("square root of", "sqrt "),
            ("cube root of", "cbrt "), ("squared", "^2"), ("cubed", "^3"), ("percentage", "%"), ("percent", "%"),
            ("fl oz", "floz"), ("fluid ounces", "floz"), ("fluid ounce", "floz"), ("light years", "ly"), ("light year", "ly"),
            ("nautical miles", "nmi"), ("nautical mile", "nmi"), ("metric tons", "t"), ("metric ton", "t"),
            ("miles per hour", "mph"), ("kilometers per hour", "km/h"), ("kilometres per hour", "km/h"), ("km per hour", "km/h"),
            ("per second", "/s"), ("per hour", "/h"), ("per minute", "/min"), ("kilowatt hours", "kWh"), ("kilowatt hour", "kWh"),
        ]
        for (from, to) in replacements where t.range(of: from, options: .caseInsensitive) != nil {
            t = t.replacing(try! Regex("\\b" + NSRegularExpression.escapedPattern(for: from) + "\\b").ignoresCase(), with: to)
        }
        for (word, power) in [("square ", "^2"), ("sq ", "^2"), ("cubic ", "^3"), ("cu ", "^3")] {
            while let range = t.range(of: word, options: .caseInsensitive),
                  range.lowerBound == t.startIndex || !t[t.index(before: range.lowerBound)].isLetter {
                let rest = t[range.upperBound...]
                let unit = rest.prefix { $0.isLetter }
                guard !unit.isEmpty else { break }
                t.replaceSubrange(range.lowerBound..<rest.index(rest.startIndex, offsetBy: unit.count), with: unit + power)
            }
        }
        return t
    }

    // MARK: Showing the answer

    private static func answer(_ quantity: Quantity, parser: Expression, question: String) -> Result? {
        guard quantity.value.isFinite else { return nil }
        // "s" or "mile" alone is a word, not a question; "pi" or "mile in
        // km" is worth answering.
        guard parser.hasNumber || parser.didCalculate || parser.converted else { return nil }
        if parser.converted || quantity.format != nil { return result(quantity, question: question) }
        if let unit = quantity.unit {
            // Money on its own: in your currency. A measurement on its own:
            // in the other system.
            if unit.currency != nil {
                let local = Money.localCurrency
                if unit.currency != local, let mine = Money.unit(local), let converted = quantity.converted(to: mine) {
                    return result(converted, question: question)
                }
                guard parser.didCalculate else { return nil }
                return result(quantity, question: question)
            }
            if !parser.didCalculate, let other = Units.counterpart(of: unit, value: quantity.value),
               let converted = quantity.converted(to: other) {
                return result(converted, question: question)
            }
        }
        // A lone "5" is not worth an answer.
        guard parser.didCalculate else { return nil }
        return result(quantity, question: question)
    }

    private static func result(_ quantity: Quantity, question: String) -> Result {
        let asked = "\(question) ="
        switch quantity.format {
        case .base(let radix, let name)?:
            let integer = Int64(quantity.value.rounded())
            let digits = String(integer, radix: radix, uppercase: true)
            let prefix = radix == 16 ? "0x" : radix == 2 ? "0b" : radix == 8 ? "0o" : ""
            let shown = radix == 10 ? format(Double(integer)) : prefix + digits
            return Result(value: shown, question: asked, plain: radix == 10 ? String(integer) : prefix + digits, label: name)
        case .scientific?:
            let shown = String(format: "%.6e", quantity.value)
            return Result(value: shown, question: asked, plain: shown)
        case .percent?:
            let value = quantity.value * 100
            return Result(value: format(value) + "%", question: asked, plain: format(value, grouping: false) + "%")
        case .plain?:
            let shown = quantity.value == quantity.value.rounded() && abs(quantity.value) < 9e18
                ? String(Int64(quantity.value)) : format(quantity.value, grouping: false)
            return Result(value: shown, question: asked, plain: shown, label: "Date")
        case .duration?:
            let shown = TimeText.span(quantity)
            return Result(value: shown, question: asked, plain: format(quantity.value, grouping: false), label: "Date")
        case nil:
            break
        }
        guard let unit = quantity.unit else {
            if quantity.isPercent {
                let value = quantity.value * 100
                return Result(value: format(value) + "%", question: asked, plain: format(value, grouping: false) + "%")
            }
            return Result(value: format(quantity.value), question: asked, plain: format(quantity.value, grouping: false))
        }
        if let code = unit.currency, code != "SAT" {
            let shown = Money.format(quantity.value, code: unit.symbol == "¢" ? "USD" : code)
            let plain = format(quantity.value, significant: 8, grouping: false)
            return Result(value: shown, question: asked, plain: plain, label: "Currency", currency: code)
        }
        let number = format(quantity.value, significant: 6)
        let written = Units.written(number, quantity.value, unit)
        return Result(value: written, question: asked, plain: format(quantity.value, significant: 6, grouping: false), label: "Conversion",
                      unit: String(written.dropFirst(number.count)))
    }

    private static func result(_ moment: Moment, question: String) -> Result {
        // No need to say "in 3 days" of "in 3 days", or "today" of "today".
        let lower = question.lowercased()
        let relative = ["today", "tomorrow", "yesterday", "now"].contains(lower) || lower.hasPrefix("in ")
            || ["ago", "later", "earlier", "hence", "from now", "from today"].contains { lower.hasSuffix($0) }
        let context = relative && moment.zone == nil ? "" : TimeText.context(moment)
        let shown = TimeText.value(moment)
        return Result(value: shown, question: context.isEmpty ? "\(question) =" : "\(question) (\(context))",
                      plain: TimeText.plain(moment),
                      label: moment.zone != nil || moment.readZone != nil ? "Time Zone" : "Date",
                      note: [moment.place ?? "", context].filter { !$0.isEmpty }.joined(separator: " · "))
    }

    // MARK: Numbers

    /// Up to `significant` digits, grouped, without trailing zeros. Very
    /// large and very small numbers in scientific notation.
    static func format(_ value: Double, significant: Int = 12, grouping: Bool = true) -> String {
        if value == 0 { return "0" }
        let magnitude = abs(value)
        if magnitude >= 1e15 || magnitude < 1e-9 {
            return String(format: "%.\(min(significant, 10) - 1)e", value)
                .replacingOccurrences(of: #"\.?0+e"#, with: "e", options: .regularExpression)
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = grouping
        formatter.usesSignificantDigits = false
        let integerDigits = max(1, Int(floor(log10(magnitude))) + 1)
        formatter.maximumFractionDigits = max(0, min(10, significant - integerDigits))
        if magnitude < 1 {
            // Keep `significant` digits after the leading zeros.
            let zeros = Int(-floor(log10(magnitude))) - 1
            formatter.maximumFractionDigits = min(15, zeros + significant)
        }
        formatter.locale = grouping ? Locale.current : Locale(identifier: "en_US_POSIX")
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}
