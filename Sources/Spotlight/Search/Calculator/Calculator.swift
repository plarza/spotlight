import Foundation

/// Answers as you type: arithmetic, units, money, number bases, dates and
/// time zones. Each kind is tried in turn; the first that understands the
/// whole line answers.
enum Calculator {
    struct Result {
        /// The answer as shown: "8.05 km".
        var value: String
        /// What was understood: "5 mi =".
        var question: String
        /// The answer as plain text to copy: "8.04672".
        var plain: String
        var label = "Calculator"
        /// Waiting for exchange rates.
        var isPending = false
    }

    static func evaluate(_ raw: String) -> Result? {
        let text = clean(raw)
        guard !text.isEmpty, text.count < 300 else { return nil }
        if let result = TimeZones.answer(text) { return result }
        if let result = DateMath.answer(text) { return result }
        return arithmetic(text, original: raw.trimmed)
    }

    /// Drops the chatter around a calculation: "what is", "=", "?".
    private static func clean(_ text: String) -> String {
        var t = text.trimmed
        for prefix in ["what is ", "what's ", "whats ", "calculate ", "calc ", "compute ", "convert ", "how much is ", "how many "] {
            if t.lowercased().hasPrefix(prefix) { t = String(t.dropFirst(prefix.count)) }
        }
        while let last = t.last, "=?".contains(last) { t.removeLast() }
        return t.trimmed
    }

    // MARK: Arithmetic and conversions

    private enum Target {
        case unit(Unit)
        case base(Int, String)
        case percent
        case scientific
    }

    private static let conversionWords = [" in ", " to ", " as ", " into ", " => ", " -> ", " → ", " in to "]

    private static func arithmetic(_ text: String, original: String) -> Result? {
        // "x is what % of y"
        if let result = whatPercent(text) { return result }

        var expression = text
        var target: Target?
        // The last "in", "to" or "as" whose right side is a unit splits a
        // conversion: "5 ft 11 in in cm".
        let lower = text.lowercased()
        var best: Range<String.Index>?
        for word in conversionWords {
            if let range = lower.range(of: word, options: .backwards), range.lowerBound > (best?.lowerBound ?? lower.startIndex) {
                let right = String(text[range.upperBound...]).trimmed
                if (try? self.target(right)) != nil { best = range }
            }
        }
        var needsRates = false
        if let best {
            let right = String(text[best.upperBound...]).trimmed
            do {
                target = try self.target(right)
            } catch {
                needsRates = true
            }
            expression = String(text[..<best.lowerBound]).trimmed
        }
        expression = expandWords(expression)

        guard var parser = Expression(expression) else { return nil }
        let quantity: Quantity
        do {
            quantity = try parser.evaluate()
        } catch CalcError.needsRates {
            needsRates = true
            quantity = .number(0)
        } catch {
            return nil
        }
        if needsRates || (target == nil && best != nil) {
            guard Pref.bool(Pref.calculatorRates) else { return nil }
            Rates.shared.refreshIfNeeded()
            return Result(value: "…", question: original, plain: "", label: "Fetching exchange rates", isPending: true)
        }
        guard quantity.value.isFinite else { return nil }
        // "s" or "mile" alone is a word, not a question; "pi" or
        // "mile in km" is worth answering.
        guard parser.hasNumber || parser.didCalculate || target != nil else { return nil }

        // Something must have happened: a lone "5" is not worth an answer,
        // but "5 km" (shown in the other system) and "$5" (in yours) are.
        switch target {
        case .unit(let unit):
            guard let converted = quantity.unit == nil
                ? Quantity(value: quantity.value, unit: unit) : quantity.converted(to: unit) else { return nil }
            return result(converted, question: original)
        case .base(let radix, let name):
            guard quantity.unit == nil, abs(quantity.value) < 9e18 else { return nil }
            let integer = Int64(quantity.value.rounded())
            let digits = String(integer, radix: radix, uppercase: true)
            let prefix = radix == 16 ? "0x" : radix == 2 ? "0b" : radix == 8 ? "0o" : ""
            let shown = radix == 10 ? format(Double(integer)) : prefix + digits
            return Result(value: shown, question: "\(original) =", plain: radix == 10 ? String(integer) : prefix + digits, label: name)
        case .percent:
            let value = quantity.value * 100
            return Result(value: format(value) + "%", question: "\(original) =", plain: format(value, grouping: false) + "%")
        case .scientific:
            let shown = String(format: "%.6e", quantity.value)
            return Result(value: shown, question: "\(original) =", plain: shown)
        case nil:
            break
        }
        if let unit = quantity.unit {
            // Money on its own: in your currency. A measurement on its own:
            // in the other system.
            if unit.currency != nil {
                let local = Money.localCurrency
                if unit.currency != local, let mine = Money.unit(local), let converted = quantity.converted(to: mine) {
                    return result(converted, question: original)
                }
                guard parser.didCalculate else { return nil }
                return result(quantity, question: original)
            }
            if !parser.didCalculate, let other = Units.counterpart(of: unit, value: quantity.value),
               let converted = quantity.converted(to: other) {
                return result(converted, question: original)
            }
            guard parser.didCalculate else { return nil }
            return result(quantity, question: original)
        }
        guard parser.didCalculate else { return nil }
        if quantity.isPercent {
            let value = quantity.value * 100
            return Result(value: format(value) + "%", question: "\(original) =", plain: format(value, grouping: false) + "%")
        }
        return result(quantity, question: original)
    }

    private static func result(_ quantity: Quantity, question: String) -> Result {
        guard let unit = quantity.unit else {
            return Result(value: format(quantity.value), question: "\(question) =", plain: format(quantity.value, grouping: false))
        }
        if let code = unit.currency, code != "SAT" {
            let shown = Money.format(quantity.value, code: unit.symbol == "¢" ? "USD" : code)
            let plain = format(quantity.value, significant: 8, grouping: false)
            return Result(value: shown, question: "\(question) =", plain: plain, label: "Currency")
        }
        let number = format(quantity.value, significant: 6)
        let shown = unit.isTemperature || unit.symbol == "°" ? number + unit.symbol : number + " " + unit.symbol
        return Result(value: shown, question: "\(question) =", plain: format(quantity.value, significant: 6, grouping: false),
                      label: "Conversion")
    }

    private static func target(_ text: String) throws -> Target? {
        let word = text.lowercased()
        switch word {
        case "hex", "hexadecimal", "base 16", "base16": return .base(16, "Hexadecimal")
        case "binary", "bin", "base 2", "base2": return .base(2, "Binary")
        case "octal", "oct", "base 8", "base8": return .base(8, "Octal")
        case "decimal", "dec", "base 10", "base10": return .base(10, "Decimal")
        case "%", "percent", "percentage": return .percent
        case "sci", "scientific", "scientific notation": return .scientific
        default: break
        }
        let expanded = expandWords(text)
        if let unit = try Expression.unitOrMoney(expanded) { return .unit(unit) }
        // A compound unit: "km/h", "m/s", "ft²".
        guard var parser = Expression(expanded), let quantity = try? parser.evaluate(),
              quantity.value == 1, let unit = quantity.unit else { return nil }
        return .unit(unit)
    }

    /// "square feet" → "ft^2", "cubic meters" → "m^3", "fl oz" → "floz".
    private static func expandWords(_ text: String) -> String {
        var t = text
        let replacements: [(String, String)] = [
            ("fl oz", "floz"), ("fluid ounces", "floz"), ("fluid ounce", "floz"), ("light years", "ly"), ("light year", "ly"),
            ("nautical miles", "nmi"), ("nautical mile", "nmi"), ("metric tons", "t"), ("metric ton", "t"),
            ("miles per hour", "mph"), ("kilometers per hour", "km/h"), ("km per hour", "km/h"), ("per second", "/s"),
            ("per hour", "/h"), ("per minute", "/min"), ("kilowatt hours", "kWh"), ("kilowatt hour", "kWh"),
        ]
        for (from, to) in replacements { t = t.replacingOccurrences(of: from, with: to, options: .caseInsensitive) }
        for (word, power) in [("square ", "^2"), ("sq ", "^2"), ("cubic ", "^3"), ("cu ", "^3")] {
            while let range = t.range(of: word, options: .caseInsensitive) {
                let rest = t[range.upperBound...]
                let unit = rest.prefix { $0.isLetter }
                guard !unit.isEmpty else { break }
                t.replaceSubrange(range.lowerBound..<rest.index(rest.startIndex, offsetBy: unit.count), with: unit + power)
            }
        }
        return t
    }

    /// "20 is what % of 80", "what percent of 80 is 20".
    private static func whatPercent(_ text: String) -> Result? {
        let lower = text.lowercased()
        let patterns = [" is what % of ", " is what percent of ", " is what percentage of "]
        for pattern in patterns {
            guard let range = lower.range(of: pattern) else { continue }
            guard var a = Expression(String(text[..<range.lowerBound])), var b = Expression(String(text[range.upperBound...])),
                  let x = try? a.evaluate(), let y = try? b.evaluate(), y.base != 0 else { return nil }
            let value = x.base / y.base * 100
            return Result(value: format(value) + "%", question: "\(text) =", plain: format(value, grouping: false) + "%")
        }
        return nil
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
