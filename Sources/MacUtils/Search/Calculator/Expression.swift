import Foundation

/// A number with what it measures, if anything.
struct Quantity {
    var value: Double
    var unit: Unit?
    /// Written as a percentage ("20%"), which changes what + and − mean.
    var isPercent = false

    static func number(_ value: Double) -> Quantity { Quantity(value: value, unit: nil) }

    /// The value in base units (metres, kilograms, kelvin, dollars).
    var base: Double {
        guard let unit else { return value }
        return value * unit.factor + unit.offset
    }

    func converted(to target: Unit) -> Quantity? {
        guard let unit, unit.dims == target.dims else { return nil }
        return Quantity(value: (base - target.offset) / target.factor, unit: target)
    }
}

enum CalcError: Error {
    case invalid
    /// Money was asked for before the rates have arrived.
    case needsRates
}

/// Reads arithmetic with units and percentages and works it out.
///
/// Precedence, loosest first: + −, then × ÷ mod "of", then a leading −,
/// then ^, then a unit after a number, then % and !. Writing two things next
/// to each other multiplies them ("2π", "3(4+5)"), except two measurements
/// of the same kind, which add up ("5 ft 11 in").
struct Expression {
    enum Token: Equatable {
        case number(Double)
        case word(String)
        case op(String)
        case open, close, comma
    }

    private var tokens: [Token]
    private var index = 0
    /// Whether anything was worked out: a lone number is not a calculation.
    private(set) var didCalculate = false
    /// Whether a currency appeared.
    private(set) var usesMoney = false
    /// Whether any number was typed: a unit alone ("s", "mile") is a word,
    /// not a question.
    let hasNumber: Bool

    init?(_ text: String) {
        guard let tokens = Self.lex(text), !tokens.isEmpty else { return nil }
        self.tokens = tokens
        hasNumber = tokens.contains { if case .number = $0 { return true } else { return false } }
    }

    mutating func evaluate() throws -> Quantity {
        let value = try parse(0)
        guard index == tokens.count else { throw CalcError.invalid }
        return value
    }

    // MARK: Reading

    private static let opChars: Set<Character> = ["+", "-", "*", "/", "^", "%", "!", "×", "÷", "−", "·", "&", "|", "<", ">", "=", "~"]

    static func lex(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0
        func peek(_ offset: Int = 0) -> Character? { i + offset < chars.count ? chars[i + offset] : nil }
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            if c.isNumber || (c == "." && (peek(1)?.isNumber ?? false)) {
                // 0x1F, 0b101, 0o17
                if c == "0", let base = peek(1), "xbo".contains(base.lowercased()) {
                    let radix = base.lowercased() == "x" ? 16 : base.lowercased() == "b" ? 2 : 8
                    var j = i + 2, digits = ""
                    while j < chars.count, chars[j].isHexDigit || chars[j] == "_" {
                        if chars[j] != "_" { digits.append(chars[j]) }
                        j += 1
                    }
                    if let value = UInt64(digits, radix: radix), !digits.isEmpty {
                        tokens.append(.number(Double(value)))
                        i = j
                        continue
                    }
                }
                var j = i, digits = ""
                while j < chars.count {
                    let d = chars[j]
                    if d.isNumber || d == "." { digits.append(d); j += 1 }
                    else if d == "_" { j += 1 }
                    // A comma between groups of three: 1,000,000.
                    else if d == ",", j + 3 < chars.count + 1, (1...3).allSatisfy({ j + $0 < chars.count && chars[j + $0].isNumber }),
                            !(j + 4 < chars.count && chars[j + 4].isNumber) { j += 1 }
                    else if (d == "e" || d == "E"), j + 1 < chars.count,
                            chars[j + 1].isNumber || ((chars[j + 1] == "-" || chars[j + 1] == "+") && j + 2 < chars.count && chars[j + 2].isNumber) {
                        digits.append("e")
                        j += 1
                        if chars[j] == "-" || chars[j] == "+" { digits.append(chars[j]); j += 1 }
                    } else { break }
                }
                guard var value = Double(digits) else { return nil }
                // 5k, 2.5K: thousands, when the letter is not the start of a word.
                if j < chars.count, chars[j] == "k" || chars[j] == "K", !(j + 1 < chars.count && chars[j + 1].isLetter) {
                    value *= 1000
                    j += 1
                }
                tokens.append(.number(value))
                i = j
                continue
            }
            if c == "(" || c == "[" { tokens.append(.open); i += 1; continue }
            if c == ")" || c == "]" { tokens.append(.close); i += 1; continue }
            if c == "," || c == ";" { tokens.append(.comma); i += 1; continue }
            if c == "*" && peek(1) == "*" { tokens.append(.op("^")); i += 2; continue }
            if (c == "<" && peek(1) == "<") || (c == ">" && peek(1) == ">") { tokens.append(.op(String([c, c]))); i += 2; continue }
            if c == "'" || c == "\"" || c == "″" || c == "°" {
                // Feet and inches, degrees: "°C" and "°F" stay one word.
                if c == "°", let next = peek(1), next.isLetter {
                    tokens.append(.word("°" + String(next)))
                    i += 2
                    continue
                }
                tokens.append(.word(String(c)))
                i += 1
                continue
            }
            if opChars.contains(c) {
                let map: [Character: String] = ["×": "*", "·": "*", "÷": "/", "−": "-"]
                tokens.append(.op(map[c] ?? String(c)))
                i += 1
                continue
            }
            if c.isLetter || "$€£¥₹₩₽₺₪₫฿₱π¢µ²³".contains(c) {
                var j = i, word = ""
                if "$€£¥₹₩₽₺₪₫฿₱¢".contains(c) {
                    word = String(c)
                    j += 1
                } else {
                    while j < chars.count, chars[j].isLetter || chars[j] == "²" || chars[j] == "³" || chars[j] == "µ" { word.append(chars[j]); j += 1 }
                }
                tokens.append(.word(word))
                i = j
                continue
            }
            return nil
        }
        return tokens
    }

    // MARK: Parsing

    private func peek() -> Token? { index < tokens.count ? tokens[index] : nil }

    private mutating func next() -> Token? {
        defer { index += 1 }
        return peek()
    }

    private static func precedence(_ op: String) -> Int? {
        switch op {
        case "|": return 2
        case "&", "xor": return 3
        case "<<", ">>": return 4
        case "+", "-": return 10
        case "*", "/", "mod", "of", "off": return 20
        case "^": return 30
        default: return nil
        }
    }

    private static let functions: Set<String> = [
        "sqrt", "cbrt", "abs", "round", "floor", "ceil", "ln", "log", "log2", "log10", "exp",
        "sin", "cos", "tan", "asin", "acos", "atan", "sinh", "cosh", "tanh", "min", "max", "avg", "average", "mean",
        "sum", "median", "fact", "factorial",
    ]

    private static let constants: [String: Double] = [
        "pi": .pi, "π": .pi, "e": M_E, "tau": 2 * .pi, "τ": 2 * .pi, "phi": 1.618_033_988_749_895, "φ": 1.618_033_988_749_895,
    ]

    /// The operator a word stands for, in the middle of an expression.
    private static func wordOperator(_ word: String) -> String? {
        switch word.lowercased() {
        case "plus", "and": return "+"
        case "minus", "less": return "-"
        case "times", "x", "by", "multiplied": return "*"
        case "over", "divided": return "/"
        case "mod", "modulo": return "mod"
        case "of": return "of"
        case "off": return "off"
        case "xor": return "xor"
        default: return nil
        }
    }

    private mutating func parse(_ minimum: Int) throws -> Quantity {
        var left = try prefix()
        while let token = peek() {
            var op: String?
            switch token {
            case .op(let symbol) where Self.precedence(symbol) != nil: op = symbol
            case .word(let word):
                if let symbol = Self.wordOperator(word) {
                    op = symbol
                } else if word.count > 1 || word == "k", let scale = Units.scales[word.lowercased()] {
                    // "5 thousand", "2.5 million"
                    index += 1
                    left.value *= scale
                    continue
                } else if let unit = Self.unit(word, after: left) {
                    // A unit after a value: "5 km". Binds tighter than anything.
                    guard 35 >= minimum else { return left }
                    index += 1
                    left = try apply(unit, to: left)
                    continue
                }
            default: break
            }
            if let op, let precedence = Self.precedence(op) {
                guard precedence >= minimum else { break }
                index += 1
                // "divided by", "multiplied by"
                if case .word(let w) = peek(), w.lowercased() == "by", op == "/" || op == "*" { index += 1 }
                let right = try parse(op == "^" ? precedence : precedence + 1)
                left = try combine(left, op, right)
                didCalculate = true
                continue
            }
            // Postfix: % and !
            if case .op(let symbol) = token, symbol == "%" || symbol == "!" {
                guard 40 >= minimum else { break }
                index += 1
                if symbol == "%" {
                    // "10 % 3" with a number after it is remainder.
                    if let after = peek(), case .number = after, minimum <= 20 {
                        let right = try parse(21)
                        left = Quantity.number(left.value.truncatingRemainder(dividingBy: right.value))
                    } else {
                        left = Quantity(value: left.value / 100, unit: left.unit, isPercent: true)
                    }
                } else {
                    guard left.value >= 0, left.value <= 170, left.value == left.value.rounded() else { throw CalcError.invalid }
                    left = .number(tgamma(left.value + 1))
                }
                didCalculate = true
                continue
            }
            // Side by side: multiply, or add two measurements of a kind.
            let startsValue: Bool
            switch token {
            case .number, .open: startsValue = true
            case .word(let w): startsValue = Self.functions.contains(w.lowercased()) || Self.constants[w] != nil
            default: startsValue = false
            }
            guard startsValue, 20 >= minimum else { break }
            let right = try parse(21)
            if let a = left.unit, let b = right.unit, a.dims == b.dims, !a.isTemperature {
                left = try combine(left, "+", right)
            } else {
                left = try combine(left, "*", right)
            }
            didCalculate = true
        }
        return left
    }

    private mutating func prefix() throws -> Quantity {
        guard let token = next() else { throw CalcError.invalid }
        switch token {
        case .number(let value):
            return .number(value)
        case .open:
            let value = try parse(0)
            if peek() == .close { index += 1 }
            return value
        case .op("-"):
            var value = try parse(25)
            value.value = -value.value
            return value
        case .op("+"):
            return try parse(25)
        case .op("~"):
            let value = try parse(25)
            didCalculate = true
            return .number(Double(~Int64(value.value)))
        case .word(let word):
            let lower = word.lowercased()
            if Self.functions.contains(lower) { return try function(lower) }
            if let constant = Self.constants[word] ?? Self.constants[lower], word.count > 1 || word == "π" || word == "e" {
                didCalculate = true
                return .number(constant)
            }
            // A currency sign before the amount: "$50", "€20".
            if let unit = Money.unit(word), let after = peek(), after != .close {
                if case .number = after {
                    usesMoney = true
                    var value = try parse(35)
                    value = try apply(unit, to: value)
                    return value
                }
            }
            // A unit alone means one of it: "mile in km".
            if let unit = try Self.unitOrMoney(word) {
                if unit.currency != nil { usesMoney = true }
                return Quantity(value: 1, unit: unit)
            }
            throw CalcError.invalid
        default:
            throw CalcError.invalid
        }
    }

    private mutating func function(_ name: String) throws -> Quantity {
        var arguments: [Quantity] = []
        if peek() == .open {
            index += 1
            if peek() != .close {
                arguments.append(try parse(0))
                while peek() == .comma {
                    index += 1
                    arguments.append(try parse(0))
                }
            }
            guard next() == .close else { throw CalcError.invalid }
        } else {
            arguments.append(try parse(30))
        }
        guard let first = arguments.first else { throw CalcError.invalid }
        didCalculate = true
        let values = arguments.map(\.value)
        // An angle argument in degrees works: "sin 30°".
        func radians(_ q: Quantity) -> Double { q.unit?.dims == .angle ? q.base : q.value }
        switch name {
        case "sqrt": return Quantity(value: sqrt(first.value), unit: first.unit.map { u in Unit(symbol: u.symbol, dims: u.dims, factor: u.factor) })
        case "cbrt": return .number(cbrt(first.value))
        case "abs": return Quantity(value: abs(first.value), unit: first.unit)
        case "round":
            if arguments.count > 1 {
                let scale = pow(10, values[1].rounded())
                return Quantity(value: (first.value * scale).rounded() / scale, unit: first.unit)
            }
            return Quantity(value: first.value.rounded(), unit: first.unit)
        case "floor": return Quantity(value: first.value.rounded(.down), unit: first.unit)
        case "ceil": return Quantity(value: first.value.rounded(.up), unit: first.unit)
        case "ln": return .number(Foundation.log(first.value))
        case "log", "log10": return .number(arguments.count > 1 ? Foundation.log(values[0]) / Foundation.log(values[1]) : log10(first.value))
        case "log2": return .number(Foundation.log2(first.value))
        case "exp": return .number(Foundation.exp(first.value))
        case "sin": return .number(Foundation.sin(radians(first)))
        case "cos": return .number(Foundation.cos(radians(first)))
        case "tan": return .number(Foundation.tan(radians(first)))
        case "asin": return .number(Foundation.asin(first.value))
        case "acos": return .number(Foundation.acos(first.value))
        case "atan": return .number(Foundation.atan(first.value))
        case "sinh": return .number(Foundation.sinh(first.value))
        case "cosh": return .number(Foundation.cosh(first.value))
        case "tanh": return .number(Foundation.tanh(first.value))
        case "min": return arguments.min { $0.base < $1.base }!
        case "max": return arguments.max { $0.base < $1.base }!
        case "sum": return try arguments.dropFirst().reduce(first) { try combine($0, "+", $1) }
        case "avg", "average", "mean":
            let total = try arguments.dropFirst().reduce(first) { try combine($0, "+", $1) }
            return Quantity(value: total.value / Double(arguments.count), unit: total.unit)
        case "median":
            let sorted = values.sorted()
            let middle = sorted.count / 2
            return .number(sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle])
        case "fact", "factorial":
            guard first.value >= 0, first.value <= 170 else { throw CalcError.invalid }
            return .number(tgamma(first.value.rounded() + 1))
        default: throw CalcError.invalid
        }
    }

    /// A word after a value, read as its unit. "in" and "to" are left for
    /// conversions unless nothing else could follow.
    private static func unit(_ word: String, after value: Quantity) -> Unit? {
        guard value.unit == nil || !(value.unit?.dims.isNone ?? true) || true else { return nil }
        return try? unitOrMoney(word)
    }

    static func unitOrMoney(_ word: String) throws -> Unit? {
        if let unit = Units.named(word) { return unit }
        if Money.isCurrency(word) {
            guard let unit = Money.unit(word) else { throw CalcError.needsRates }
            return unit
        }
        return nil
    }

    private mutating func apply(_ unit: Unit, to value: Quantity) throws -> Quantity {
        if unit.currency != nil { usesMoney = true }
        if let existing = value.unit {
            // "5 km h": km·h, rarely meant; "5 m 2" handled elsewhere.
            return Quantity(value: value.value, unit: existing * unit)
        }
        if let scale = Units.scales[unit.symbol], unit.dims.isNone { return .number(value.value * scale) }
        return Quantity(value: value.value, unit: unit)
    }

    private func combine(_ a: Quantity, _ op: String, _ b: Quantity) throws -> Quantity {
        switch op {
        case "+", "-":
            let sign: Double = op == "+" ? 1 : -1
            // "80 + 20%" is 96: a percentage of the left side.
            if b.isPercent, !a.isPercent {
                return Quantity(value: a.value * (1 + sign * b.value), unit: a.unit)
            }
            switch (a.unit, b.unit) {
            case (nil, nil): return Quantity(value: a.value + sign * b.value, unit: nil, isPercent: a.isPercent && b.isPercent)
            case (let u?, nil): return Quantity(value: a.value + sign * b.value, unit: u)
            case (nil, let u?): return Quantity(value: a.value + sign * b.value, unit: u)
            case (let u?, let v?):
                guard u.dims == v.dims else { throw CalcError.invalid }
                // Temperatures add as differences.
                if u.isTemperature { return Quantity(value: a.value + sign * b.value * v.factor / u.factor, unit: u) }
                let total = a.base + sign * (b.value * v.factor)
                return Quantity(value: total / u.factor, unit: u)
            }
        case "*":
            switch (a.unit, b.unit) {
            case (nil, _): return Quantity(value: a.value * b.value, unit: b.unit)
            case (_, nil): return Quantity(value: a.value * b.value, unit: a.unit)
            case (let u?, let v?): return simplify(Quantity(value: a.value * b.value, unit: u * v))
            }
        case "/":
            guard b.value != 0 else { throw CalcError.invalid }
            switch (a.unit, b.unit) {
            case (_, nil): return Quantity(value: a.value / b.value, unit: a.unit)
            case (nil, let v?): return simplify(Quantity(value: a.value / b.value, unit: Unit(symbol: "1/" + v.symbol, dims: Dimensions.none / v.dims, factor: 1 / v.factor)))
            case (let u?, let v?):
                if u.dims == v.dims { return .number(a.base / b.base) }
                return simplify(Quantity(value: a.value / b.value, unit: u / v))
            }
        case "of":
            // "20% of 80"
            return Quantity(value: a.value * b.value, unit: b.unit ?? a.unit)
        case "off":
            // "20% off 80"
            return Quantity(value: b.value * (1 - a.value), unit: b.unit)
        case "^":
            if let u = a.unit {
                let n = Int(b.value)
                guard Double(n) == b.value else { throw CalcError.invalid }
                return Quantity(value: pow(a.value, b.value), unit: u.power(n))
            }
            return .number(pow(a.value, b.value))
        case "mod":
            return Quantity(value: a.value.truncatingRemainder(dividingBy: b.value), unit: a.unit)
        case "&": return .number(Double(Int64(a.value) & Int64(b.value)))
        case "|": return .number(Double(Int64(a.value) | Int64(b.value)))
        case "xor": return .number(Double(Int64(a.value) ^ Int64(b.value)))
        case "<<": return .number(Double(Int64(a.value) << Int64(b.value)))
        case ">>": return .number(Double(Int64(a.value) >> Int64(b.value)))
        default: throw CalcError.invalid
        }
    }

    /// A unit that came out as nothing (m/m) becomes a plain number; one
    /// that matches a named unit's kind keeps its composed name.
    private func simplify(_ q: Quantity) -> Quantity {
        guard let unit = q.unit else { return q }
        if unit.dims.isNone { return .number(q.value * unit.factor) }
        return q
    }
}
