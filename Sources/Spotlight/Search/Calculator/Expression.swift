import Foundation

enum CalcError: Error {
    case invalid
    /// Money was asked for before the rates have arrived.
    case needsRates
}

/// Reads a line as one expression and works it out. Every kind of answer
/// is a value (a quantity or a moment), and every operation, conversion
/// included, takes values and gives one back, so they chain:
/// "100 usd to yen * 10", "(christmas - today) in weeks",
/// "3pm london in new york + 1h", "0xff in binary * 2".
///
/// Precedence, loosest first: a conversion ("in", "to", "as", "→"), then
/// + − and "before", "after", "from", then × ÷ mod "of" "off", then a
/// leading −, then ^, then a unit or clock after a value, then % and !.
/// Whatever follows a conversion works on what it gave: "5 km + 3 mi in m
/// * 2" is ((5 km + 3 mi) in m) × 2. Writing two things next to each other
/// multiplies them ("2π", "3(4+5)"), except two measurements of the same
/// kind, which add up ("5 ft 11 in"), and a day and a time, which make a
/// moment ("friday 3pm").
struct Expression {
    enum Token: Equatable {
        /// A number, and how many digits it had before any point: ten
        /// digits alone is a timestamp.
        case number(Double, digits: Int)
        case word(String)
        case op(String)
        case open, close, comma
        case moment(Moment)
        case clock(Int, Int, Int)
    }

    struct Options {
        /// "m" means minutes, not metres: "awake 1h 30m".
        var minutesForM = false
    }

    private var tokens: [Token]
    private var index = 0
    private let options: Options
    /// Whether anything was worked out: a lone number is not a calculation.
    private(set) var didCalculate = false
    /// Whether something was converted: "mile in km" is worth answering.
    private(set) var converted = false
    /// Whether a day was named outright ("christmas", "dec 25", "today"),
    /// which is worth answering alone.
    private(set) var namedDay = false
    /// Whether any number was typed: a unit alone ("s", "mile") is a word,
    /// not a question.
    let hasNumber: Bool
    /// Whether days or times came into it: "days until christmas" is a
    /// date question, not a conversion.
    var usesTime: Bool {
        tokens.contains {
            switch $0 {
            case .moment, .clock: return true
            case .word(let w): return ["now", "time", "today", "tomorrow", "yesterday", "tonight", "unix", "timestamp", "epoch"].contains(w.lowercased())
            default: return false
            }
        }
    }

    /// The day or time a span was counted to or from: "days until easter".
    private(set) var counted: Moment?

    /// The units typed.
    var units: [Unit] { tokens.compactMap { if case .word(let word) = $0 { Units.named(word) } else { nil } } }

    /// The currencies typed, by code.
    var currencies: [String] {
        tokens.compactMap { if case .word(let word) = $0 { Money.code(word).map { $0 == "USD_CENT" ? "USD" : $0 } } else { nil } }
    }

    init?(_ text: String, options: Options = Options()) {
        guard let tokens = Self.lex(text), !tokens.isEmpty else { return nil }
        self.tokens = tokens
        self.options = options
        // The power of a unit ("m2", "ft^2") is not a number typed.
        hasNumber = tokens.indices.contains { i in
            switch tokens[i] {
            case .number:
                if i >= 2, tokens[i - 1] == .op("^"), case .word = tokens[i - 2] { return false }
                return true
            case .moment, .clock: return true
            default: return false
            }
        }
    }

    mutating func evaluate() throws -> Value {
        let value = try parse(0)
        guard index == tokens.count else { throw CalcError.invalid }
        return value
    }

    // MARK: Reading

    private static let opChars: Set<Character> = ["+", "-", "*", "/", "^", "%", "!", "×", "÷", "−", "·", "&", "|", "<", ">", "=", "~", "→"]

    static func lex(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        let chars = Array(text)
        var i = 0
        func peek(_ offset: Int = 0) -> Character? { i + offset < chars.count ? chars[i + offset] : nil }
        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace { i += 1; continue }
            // A day or a time, at the start of a word: "dec 25", "3pm".
            let boundary = i == 0 || !(chars[i - 1].isLetter || chars[i - 1].isDigit || chars[i - 1] == ".")
            if boundary, c.isLetter || c.isDigit, let (literal, length) = DateLiterals.match(Substring(String(chars[i...]))) {
                switch literal {
                case .moment(let moment): tokens.append(.moment(moment))
                case .clock(let h, let m, let s): tokens.append(.clock(h, m, s))
                }
                i += length
                continue
            }
            if c.isDigit || (c == "." && (peek(1)?.isDigit ?? false)) {
                // 0x1F, 0b101, 0o17
                if c == "0", let base = peek(1), "xbo".contains(base.lowercased()) {
                    let radix = base.lowercased() == "x" ? 16 : base.lowercased() == "b" ? 2 : 8
                    var j = i + 2, digits = ""
                    while j < chars.count, chars[j].isHexDigit || chars[j] == "_" {
                        if chars[j] != "_" { digits.append(chars[j]) }
                        j += 1
                    }
                    if let value = UInt64(digits, radix: radix), !digits.isEmpty {
                        tokens.append(.number(Double(value), digits: 0))
                        i = j
                        continue
                    }
                }
                var j = i, digits = ""
                while j < chars.count {
                    let d = chars[j]
                    if d.isDigit || d == "." { digits.append(d); j += 1 }
                    else if d == "_" { j += 1 }
                    // A comma between groups of three: 1,000,000.
                    else if d == ",", (1...3).allSatisfy({ j + $0 < chars.count && chars[j + $0].isDigit }),
                            !(j + 4 < chars.count && chars[j + 4].isDigit) { j += 1 }
                    else if (d == "e" || d == "E"), j + 1 < chars.count,
                            chars[j + 1].isDigit || ((chars[j + 1] == "-" || chars[j + 1] == "+") && j + 2 < chars.count && chars[j + 2].isDigit) {
                        digits.append("e")
                        j += 1
                        if chars[j] == "-" || chars[j] == "+" { digits.append(chars[j]); j += 1 }
                    } else { break }
                }
                guard var value = Double(digits) else { return nil }
                let whole = digits.contains(where: { $0 == "." || $0 == "e" }) ? 0 : digits.count
                // 5k, 2.5K: thousands, when the letter is not the start of a word.
                if j < chars.count, chars[j] == "k" || chars[j] == "K", !(j + 1 < chars.count && chars[j + 1].isLetter) {
                    value *= 1000
                    j += 1
                }
                tokens.append(.number(value, digits: whole))
                i = j
                continue
            }
            if c == "(" || c == "[" { tokens.append(.open); i += 1; continue }
            if c == ")" || c == "]" { tokens.append(.close); i += 1; continue }
            if c == "," || c == ";" { tokens.append(.comma); i += 1; continue }
            if c == "*" && peek(1) == "*" { tokens.append(.op("^")); i += 2; continue }
            if (c == "-" || c == "=") && peek(1) == ">" { tokens.append(.op("→")); i += 2; continue }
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
            if c == "²" || c == "³" {
                tokens.append(.op("^"))
                tokens.append(.number(c == "²" ? 2 : 3, digits: 1))
                i += 1
                continue
            }
            if opChars.contains(c) {
                let map: [Character: String] = ["×": "*", "·": "*", "÷": "/", "−": "-"]
                tokens.append(.op(map[c] ?? String(c)))
                i += 1
                continue
            }
            if c.isLetter || "$€£¥₹₩₽₺₪₫฿₱π¢µ".contains(c) {
                var j = i, word = ""
                if "$€£¥₹₩₽₺₪₫฿₱¢".contains(c) {
                    word = String(c)
                    j += 1
                } else {
                    while j < chars.count, chars[j].isLetter || chars[j] == "µ" {
                        word.append(chars[j])
                        j += 1
                    }
                }
                tokens.append(.word(word))
                // "m2", "cm3": a unit squared or cubed.
                if j < chars.count, chars[j] == "2" || chars[j] == "3", !(j + 1 < chars.count && (chars[j + 1].isLetter || chars[j + 1].isDigit)),
                   Units.named(word)?.dims == .length {
                    tokens.append(.op("^"))
                    tokens.append(.number(chars[j] == "2" ? 2 : 3, digits: 1))
                    j += 1
                }
                i = j
                continue
            }
            return nil
        }
        return tokens
    }

    // MARK: Parsing

    private func peek(_ offset: Int = 0) -> Token? { index + offset < tokens.count ? tokens[index + offset] : nil }

    private func peekWord(_ offset: Int = 0) -> String? {
        if case .word(let w) = peek(offset) { return w.lowercased() }
        return nil
    }

    private mutating func next() -> Token? {
        defer { index += 1 }
        return peek()
    }

    private static func precedence(_ op: String) -> Int? {
        switch op {
        case "|": return 2
        case "&", "xor": return 3
        case "<<", ">>": return 4
        case "+", "-", "before", "after", "from": return 10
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

    /// Words that are numbers but not a calculation by themselves.
    private static let numberWords: [String: Double] = [
        "half": 0.5, "quarter": 0.25, "double": 2, "twice": 2, "triple": 3, "thrice": 3,
    ]

    private static let conversionWords: Set<String> = ["in", "to", "as", "into"]

    /// The operator a word stands for, in the middle of an expression.
    private static func wordOperator(_ word: String) -> String? {
        switch word.lowercased() {
        case "plus", "and": return "+"
        case "minus", "less": return "-"
        case "times", "x", "by", "multiplied": return "*"
        case "over", "divided", "per": return "/"
        case "mod", "modulo": return "mod"
        case "of": return "of"
        case "off": return "off"
        case "xor": return "xor"
        case "before": return "before"
        case "after": return "after"
        case "from": return "from"
        default: return nil
        }
    }

    private func isConversion(_ token: Token) -> Bool {
        switch token {
        case .word(let w): return Self.conversionWords.contains(w.lowercased())
        case .op("→"), .op("="): return true
        default: return false
        }
    }

    private mutating func parse(_ minimum: Int) throws -> Value {
        let start = index
        var left = try prefix()
        // A unit with no number before it: "t" in "t3" is a name, not a tonne.
        let loneUnit: Bool = {
            guard case .word = tokens[start], left.quantity?.unit != nil else { return false }
            return index == start + 1 || (index == start + 3 && tokens[start + 1] == .op("^"))
        }()
        while let token = peek() {
            // A conversion, when what follows it is something to convert to
            // and the line goes on sensibly after it. Otherwise "in" may be
            // inches: "5 ft 11 in in cm".
            if minimum == 0, isConversion(token) {
                let saved = self
                index += 1
                if let target = try target(for: left), continues() {
                    left = try convert(left, to: target)
                    converted = true
                    continue
                }
                self = saved
            }

            // "3 days from now", "a week from today": later than now.
            if peekWord() == "from", let after = peekWord(1), after == "now" || after == "today" {
                guard 10 >= minimum, let span = left.quantity else { break }
                index += 2
                left = .moment(try Self.fromNow(span, sign: 1, today: after == "today"))
                didCalculate = true
                continue
            }

            var op: String?
            switch token {
            case .op(let symbol) where Self.precedence(symbol) != nil: op = symbol
            case .word(let word): op = Self.wordOperator(word)
            default: break
            }
            if let op, let precedence = Self.precedence(op) {
                guard precedence >= minimum else { break }
                index += 1
                // "divided by", "multiplied by"
                if peekWord() == "by", op == "/" || op == "*" { index += 1 }
                let right = try parse(op == "^" ? precedence : precedence + 1)
                left = try combine(left, op, right)
                didCalculate = true
                continue
            }

            // "3 days ago", "2 hours later": loose, so "1 week 2 days ago"
            // is all of it ago.
            if let word = peekWord(), ["ago", "later", "hence", "earlier"].contains(word) {
                guard 10 >= minimum, let span = left.quantity else { break }
                index += 1
                left = .moment(try Self.fromNow(span, sign: word == "ago" || word == "earlier" ? -1 : 1))
                didCalculate = true
                continue
            }

            // Postfix: % and !
            if case .op(let symbol) = token, symbol == "%" || symbol == "!", var q = left.quantity {
                guard 40 >= minimum else { break }
                index += 1
                if symbol == "%" {
                    // "10 % 3" with a number after it is remainder.
                    if case .number = peek(), minimum <= 20 {
                        guard let right = try parse(21).quantity else { throw CalcError.invalid }
                        q = Quantity.number(q.value.truncatingRemainder(dividingBy: right.value))
                    } else {
                        q = Quantity(value: q.value / 100, unit: q.unit, isPercent: true)
                    }
                } else {
                    guard q.value >= 0, q.value <= 170, q.value == q.value.rounded() else { throw CalcError.invalid }
                    q = .number(tgamma(q.value + 1))
                }
                left = .quantity(q)
                didCalculate = true
                continue
            }

            switch left {
            case .quantity(var q):
                guard case .word(let word) = token else { break }
                if word.count > 1 || word == "k", let scale = Units.scales[word.lowercased()] {
                    // "5 thousand", "2.5 million"
                    index += 1
                    q.value *= scale
                    left = .quantity(q)
                    continue
                }
                // A unit after a value: "5 km". "in" and "to" only when the
                // value has no unit yet, so "3 in in cm" is inches to cm.
                let conversion = Self.conversionWords.contains(word.lowercased())
                if conversion, q.unit != nil || conversionAhead(for: left) { return left }
                if let unit = try unitWord(word) {
                    guard 35 >= minimum else { return left }
                    index += 1
                    left = .quantity(try apply(poweredUnit(unit), to: q))
                    continue
                }
            case .moment(let m):
                // A day and a time: "tomorrow 3pm", "friday at noon", "3pm on friday".
                if peekWord() == "at", case .clock = peek(1) { index += 1 }
                if peekWord() == "on", case .moment = peek(1) { index += 1 }
                if case .clock(let h, let mi, let s) = peek() {
                    index += 1
                    left = .moment(m.at(.clock(h, mi, s)))
                    continue
                }
                if !m.dayGiven, let day = try dayAhead() {
                    left = .moment(day.at(m))
                    continue
                }
                // A place after a time is the clock it was on: "3pm london".
                if case .word = token, let (zone, _, count) = zoneAhead() {
                    index += count
                    left = .moment(m.reread(in: zone ?? .current))
                    if peekWord() == "time" { index += 1 }
                    didCalculate = true
                    continue
                }
            }

            // Side by side: multiply, or add two measurements of a kind.
            let startsValue: Bool
            switch token {
            case .number, .open: startsValue = true
            case .word(let w): startsValue = Self.functions.contains(w.lowercased()) || Self.constants[w] != nil
            default: startsValue = false
            }
            guard startsValue, !loneUnit, 20 >= minimum, let a = left.quantity else { break }
            guard var b = try parse(21).quantity else { throw CalcError.invalid }
            // "1h 30m": minutes, after a time.
            if a.isTime, b.unit?.symbol == "m", let minutes = Units.named("min") { b.unit = minutes }
            if let u = a.unit, let v = b.unit, u.dims == v.dims, !u.isTemperature {
                left = try combine(left, "+", .quantity(b))
            } else {
                left = try combine(left, "*", .quantity(b))
            }
            didCalculate = true
        }
        return left
    }

    private mutating func prefix() throws -> Value {
        guard let token = next() else { throw CalcError.invalid }
        switch token {
        case .number(let value, let digits):
            // Ten digits of seconds or thirteen of milliseconds, alone, is
            // a moment: "1700000000".
            if tokens.count == 1, digits == 10 || digits == 13 {
                namedDay = true
                return .moment(Self.timestamp(value))
            }
            return .quantity(.number(value))
        case .moment(let moment):
            namedDay = true
            return .moment(moment)
        case .clock(let h, let m, let s):
            return .moment(.clock(h, m, s))
        case .open:
            let value = try parse(0)
            if peek() == .close { index += 1 }
            return value
        case .op("-"):
            guard var q = try parse(25).quantity else { throw CalcError.invalid }
            q.value = -q.value
            return .quantity(q)
        case .op("+"):
            return try parse(25)
        case .op("~"):
            guard let q = try parse(25).quantity else { throw CalcError.invalid }
            didCalculate = true
            return .quantity(.number(Double(~Int64(q.value))))
        case .word(let word):
            return try prefixWord(word)
        default:
            throw CalcError.invalid
        }
    }

    private mutating func prefixWord(_ word: String) throws -> Value {
        let lower = word.lowercased()
        // A function, when an argument follows: "sqrt 16", "max(1, 2)";
        // "min in s" is minutes.
        if Self.functions.contains(lower), let after = peek() {
            switch after {
            case .open, .number: return try function(lower)
            case .word(let w) where Self.constants[w] != nil || Self.functions.contains(w.lowercased()): return try function(lower)
            default: break
            }
        }
        if let constant = Self.constants[word] ?? Self.constants[lower], word.count > 1 || word == "π" || word == "e" {
            didCalculate = true
            return .quantity(.number(constant))
        }
        if let number = Self.numberWords[lower], peek() != nil { return .quantity(.number(number)) }

        // "days until christmas", "time since 9am", "weeks between a and b"
        if lower == "time" || (lower.count > 2 && Units.named(lower)?.dims == .time),
           let joiner = peekWord(), ["until", "till", "til", "to", "since", "between", "before"].contains(joiner) {
            let saved = self
            if let span = try? spanPhrase(unit: lower, joiner: joiner) { return span }
            self = saved
        }

        switch lower {
        case "now", "time":
            return .moment(.now())
        case "today", "tomorrow", "yesterday", "tonight":
            namedDay = true
            index -= 1
            return .moment(try dayAhead()!)
        case "in":
            // "in 3 days", "in an hour"
            let saved = self
            if let span = try? parse(11).quantity, span.isTime {
                didCalculate = true
                return .moment(try Self.fromNow(span, sign: 1))
            }
            self = saved
        case "unix", "timestamp", "epoch":
            if case .number(let value, _) = peek() {
                index += 1
                namedDay = true
                return .moment(Self.timestamp(value))
            }
            if let w = peekWord(), ["time", "timestamp", "now"].contains(w) { index += 1 }
            didCalculate = true
            return .quantity(Quantity(value: Date().timeIntervalSince1970.rounded(.down), unit: nil, format: .plain))
        case "a", "an", "one":
            // "an hour ago", "a week from now"
            if let next = peekWord(), let unit = try unitWord(next) {
                index += 1
                return .quantity(Quantity(value: 1, unit: unit))
            }
        default:
            break
        }

        // A place and "time": "tokyo time", "new york time now".
        index -= 1
        if let (zone, name, count) = zoneAhead(), let after = peekWord(count), after == "time" || after == "now" {
            index += count + 1
            if peekWord() == "now" { index += 1 }
            var now = Moment.now()
            now.zone = zone
            now.place = name
            didCalculate = true
            return .moment(now)
        }
        index += 1

        // A currency sign before the amount: "$50", "€20".
        if Money.code(word) != nil, case .number = peek() {
            guard let unit = Money.unit(word) else { throw CalcError.needsRates }
            guard let value = try parse(35).quantity else { throw CalcError.invalid }
            return .quantity(try apply(unit, to: value))
        }
        // A unit alone means one of it: "mile in km".
        if let unit = try unitWord(word) {
            return .quantity(Quantity(value: 1, unit: poweredUnit(unit)))
        }
        throw CalcError.invalid
    }

    /// "days until christmas", "hours since 9am", "time until friday 5pm",
    /// "weeks between jan 1 and today": the span, in the unit asked for.
    private mutating func spanPhrase(unit: String, joiner: String) throws -> Value {
        index += 1
        var from: Moment, to: Moment
        if joiner == "between" {
            guard let a = try parse(11).moment, peekWord() == "and" else { throw CalcError.invalid }
            index += 1
            guard let b = try parse(11).moment else { throw CalcError.invalid }
            // Between two days of no particular year: this year's.
            (from, to) = (a.inThisYear(), b.inThisYear())
        } else {
            guard var target = try parse(10).moment else { throw CalcError.invalid }
            let since = joiner == "since"
            let now = Moment.now()
            let calendar = Calendar.current
            // A time with no day is the next one, or for "since" the last;
            // so is a day with no year.
            if !target.dayGiven, since ? target.date > now.date : target.date < now.date {
                target.date = calendar.date(byAdding: .day, value: since ? -1 : 1, to: target.date) ?? target.date
            }
            if since, target.dayGiven, !target.yearGiven, target.date > now.date {
                target.date = calendar.date(byAdding: .year, value: -1, to: target.date) ?? target.date
            }
            let reference = target.hasTime ? now : Moment.day(Date())
            (from, to) = since ? (target, reference) : (reference, target)
            counted = target
        }
        var span = from.span(to: to)
        span.value = abs(span.value)
        didCalculate = true
        if unit != "time", let wanted = Units.named(unit) {
            guard let converted = span.converted(to: wanted) else { throw CalcError.invalid }
            return .quantity(converted)
        }
        return .quantity(span)
    }

    /// "today", "tomorrow", "friday", "dec 25": a day coming up next.
    private mutating func dayAhead() throws -> Moment? {
        if case .moment(let day) = peek() {
            index += 1
            namedDay = true
            return day
        }
        guard let word = peekWord() else { return nil }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let offset: Int
        switch word {
        case "today": offset = 0
        case "tomorrow": offset = 1
        case "yesterday": offset = -1
        case "tonight":
            index += 1
            return Moment.day(today).at(.clock(21, 0))
        default: return nil
        }
        index += 1
        return Moment.day(calendar.date(byAdding: .day, value: offset, to: today) ?? today)
    }

    /// The place named by the next words, if any: "new york", "pst".
    private func zoneAhead() -> (TimeZone?, String, Int)? {
        var words: [String] = []
        var offset = 0
        while words.count < 4, let word = peekWord(offset) {
            words.append(word)
            offset += 1
        }
        guard !words.isEmpty, !Self.conversionWords.contains(words[0]), Self.wordOperator(words[0]) == nil else { return nil }
        return Zones.match(words).map { ($0.zone, $0.name, $0.count) }
    }

    /// A span from now: whole days count from today, so "3 days ago" is a
    /// day, and "2 hours ago" a time.
    private static func fromNow(_ span: Quantity, sign: Double, today: Bool = false) throws -> Moment {
        guard span.isTime else { throw CalcError.invalid }
        let wholeDays = span.base.truncatingRemainder(dividingBy: 86400) == 0 || ["month", "year", "decade", "century"].contains(span.unit?.symbol ?? "")
        let start = wholeDays || today ? Moment.day(Date()) : Moment.now()
        return try start.adding(span, sign: sign)
    }

    private static func timestamp(_ value: Double) -> Moment {
        let seconds = value >= 1e12 ? value / 1000 : value
        return Moment(date: Date(timeIntervalSince1970: seconds), hasTime: true, dayGiven: true)
    }

    // MARK: Conversions

    enum Target {
        case unit(Unit)
        case format(NumberFormat)
        case zone(TimeZone?, String)
        case date
    }

    /// What follows a conversion word: a unit ("km/h"), a way of writing a
    /// number ("hex"), a clock ("new york") or a timestamp ("unix").
    private mutating func target(for left: Value) throws -> Target? {
        guard let token = peek() else { return nil }
        if token == .op("%") { index += 1; return .format(.percent) }
        guard case .word = token, let word = peekWord() else { return nil }
        // Ways of writing a number, of one or two words.
        let two = peekWord(1).map { word + " " + $0 }
        let formats: [String: NumberFormat] = [
            "hex": .base(16, "Hexadecimal"), "hexadecimal": .base(16, "Hexadecimal"), "base 16": .base(16, "Hexadecimal"),
            "binary": .base(2, "Binary"), "bin": .base(2, "Binary"), "base 2": .base(2, "Binary"),
            "octal": .base(8, "Octal"), "oct": .base(8, "Octal"), "base 8": .base(8, "Octal"),
            "decimal": .base(10, "Decimal"), "dec": .base(10, "Decimal"), "base 10": .base(10, "Decimal"),
            "percent": .percent, "percentage": .percent, "a percentage": .percent,
            "sci": .scientific, "scientific": .scientific, "scientific notation": .scientific,
        ]
        if let two, let format = formats[two] { index += 2; return .format(format) }
        if word == "base", case .number(let radix, _) = peek(1), (2...36).contains(Int(radix)) {
            index += 2
            return .format(.base(Int(radix), "Base \(Int(radix))"))
        }
        if let format = formats[word], left.quantity != nil {
            index += 1
            if peekWord() == "notation" { index += 1 }
            return .format(format)
        }
        if ["unix", "timestamp", "epoch", "seconds since epoch"].contains(word) {
            index += 1
            if let w = peekWord(), ["time", "timestamp"].contains(w) { index += 1 }
            return .format(.plain)
        }
        if word == "date", left.quantity != nil { index += 1; return .date }

        switch left {
        case .moment:
            if let (zone, name, count) = zoneAhead() {
                index += count
                if peekWord() == "time" { index += 1 }
                return .zone(zone, name)
            }
            // "christmas in days": how far off it is.
            if let unit = Units.named(word), unit.dims == .time { index += 1; return .unit(unit) }
            return nil
        case .quantity(let q):
            if let unit = try unitTarget() { return .unit(unit) }
            // A timestamp, read on a clock: "1700000000 in tokyo".
            if q.unit == nil, q.value >= 1e8, let (zone, name, count) = zoneAhead() {
                index += count
                return .zone(zone, name)
            }
            return nil
        }
    }

    /// A unit to convert to, made of named units: "km", "km/h", "m/s²",
    /// "ft^2", "usd per month".
    private mutating func unitTarget() throws -> Unit? {
        func term() throws -> Unit? {
            guard case .word(let raw) = peek(), let unit = try unitWord(raw) else { return nil }
            index += 1
            if peek() == .op("^"), case .number(let power, _) = peek(1), power == power.rounded(), abs(power) <= 4 {
                index += 2
                return unit.power(Int(power))
            }
            return unit
        }
        guard var unit = try term() else { return nil }
        while let token = peek() {
            let divide = token == .op("/") || peekWord() == "per"
            let multiply = token == .op("*")
            guard divide || multiply else { break }
            let before = self
            index += 1
            guard let next = try term() else { self = before; break }
            unit = divide ? unit / next : unit * next
        }
        return unit
    }

    /// Whether a conversion starts here: "in eur" after "/ 3" converts
    /// the whole line, where "in" alone after "11" is inches.
    private func conversionAhead(for value: Value) -> Bool {
        var probe = self
        guard let token = probe.peek(), isConversion(token) else { return false }
        probe.index += 1
        guard (try? probe.target(for: value)) != nil else {
            // Money still waiting for rates is a conversion too.
            if case .word(let w) = probe.peek(), Money.isCurrency(w) { return true }
            return false
        }
        return probe.continues()
    }

    /// Whether the line can go on after a conversion's target: it ends, or
    /// an operator or another conversion follows.
    private func continues() -> Bool {
        guard let token = peek() else { return true }
        switch token {
        case .close, .comma, .op: return true
        case .word(let w):
            let lower = w.lowercased()
            return Self.conversionWords.contains(lower) || Self.wordOperator(lower) != nil
        default: return false
        }
    }

    private func convert(_ value: Value, to target: Target) throws -> Value {
        switch (value, target) {
        case (.quantity(let q), .unit(let unit)):
            // A number alone is taken to be in the unit: "100 in yen".
            guard q.unit != nil else { return .quantity(Quantity(value: q.isPercent ? q.value * 100 : q.value, unit: unit)) }
            guard let converted = q.converted(to: unit) else { throw CalcError.invalid }
            return .quantity(converted)
        case (.quantity(var q), .format(let format)):
            switch format {
            case .base:
                guard q.unit == nil, abs(q.value) < 9e18 else { throw CalcError.invalid }
            case .plain:
                throw CalcError.invalid
            default: break
            }
            q.format = format
            return .quantity(q)
        case (.quantity(let q), .zone(let zone, let name)):
            var moment = Self.timestamp(q.value)
            moment.zone = zone
            moment.place = name
            return .moment(moment)
        case (.quantity(let q), .date):
            guard q.unit == nil else { throw CalcError.invalid }
            return .moment(Self.timestamp(q.value))
        case (.moment(var m), .zone(let zone, let name)):
            m.zone = zone
            m.place = name
            if !m.hasTime { m.hasTime = true }
            return .moment(m)
        case (.moment(let m), .unit(let unit)):
            let from = m.hasTime ? Moment.now() : Moment.day(Date())
            guard var span = from.span(to: m).converted(to: unit) else { throw CalcError.invalid }
            span.value = abs(span.value)
            return .quantity(span)
        case (.moment(let m), .format(.plain)):
            return .quantity(Quantity(value: m.date.timeIntervalSince1970.rounded(.down), unit: nil, format: .plain))
        default:
            throw CalcError.invalid
        }
    }

    // MARK: Working out

    private mutating func function(_ name: String) throws -> Value {
        var arguments: [Quantity] = []
        func argument(_ minimum: Int) throws -> Quantity {
            guard let q = try parse(minimum).quantity else { throw CalcError.invalid }
            return q
        }
        if peek() == .open {
            index += 1
            if peek() != .close {
                arguments.append(try argument(0))
                while peek() == .comma {
                    index += 1
                    arguments.append(try argument(0))
                }
            }
            guard next() == .close else { throw CalcError.invalid }
        } else {
            arguments.append(try argument(30))
        }
        guard let first = arguments.first else { throw CalcError.invalid }
        didCalculate = true
        let values = arguments.map(\.value)
        // An angle argument in degrees works: "sin 30°".
        func radians(_ q: Quantity) -> Double { q.unit?.dims == .angle ? q.base : q.value }
        func keep(_ value: Double) -> Value { .quantity(Quantity(value: value, unit: first.unit, format: first.format)) }
        switch name {
        case "sqrt":
            guard let unit = first.unit else { return .quantity(.number(sqrt(first.value))) }
            // The root of an area is a length: "sqrt(100 m²)".
            if unit.dims.powers.allSatisfy({ $0 % 2 == 0 }) {
                let root = Unit(symbol: unit.symbol.replacingOccurrences(of: "²", with: ""), dims: Dimensions(powers: unit.dims.powers.map { $0 / 2 }), factor: sqrt(unit.factor))
                return .quantity(Quantity(value: sqrt(first.value), unit: root))
            }
            throw CalcError.invalid
        case "cbrt": return .quantity(.number(cbrt(first.value)))
        case "abs": return keep(abs(first.value))
        case "round":
            if arguments.count > 1 {
                let scale = pow(10, values[1].rounded())
                return keep((first.value * scale).rounded() / scale)
            }
            return keep(first.value.rounded())
        case "floor": return keep(first.value.rounded(.down))
        case "ceil": return keep(first.value.rounded(.up))
        case "ln": return .quantity(.number(Foundation.log(first.value)))
        case "log", "log10": return .quantity(.number(arguments.count > 1 ? Foundation.log(values[0]) / Foundation.log(values[1]) : log10(first.value)))
        case "log2": return .quantity(.number(Foundation.log2(first.value)))
        case "exp": return .quantity(.number(Foundation.exp(first.value)))
        case "sin": return .quantity(.number(Foundation.sin(radians(first))))
        case "cos": return .quantity(.number(Foundation.cos(radians(first))))
        case "tan": return .quantity(.number(Foundation.tan(radians(first))))
        case "asin": return .quantity(.number(Foundation.asin(first.value)))
        case "acos": return .quantity(.number(Foundation.acos(first.value)))
        case "atan": return .quantity(.number(Foundation.atan(first.value)))
        case "sinh": return .quantity(.number(Foundation.sinh(first.value)))
        case "cosh": return .quantity(.number(Foundation.cosh(first.value)))
        case "tanh": return .quantity(.number(Foundation.tanh(first.value)))
        case "min": return .quantity(arguments.min { $0.base < $1.base }!)
        case "max": return .quantity(arguments.max { $0.base < $1.base }!)
        case "sum": return try arguments.dropFirst().reduce(Value.quantity(first)) { try combine($0, "+", .quantity($1)) }
        case "avg", "average", "mean":
            guard var total = try arguments.dropFirst().reduce(Value.quantity(first), { try combine($0, "+", .quantity($1)) }).quantity
            else { throw CalcError.invalid }
            total.value /= Double(arguments.count)
            return .quantity(total)
        case "median":
            let sorted = values.sorted()
            let middle = sorted.count / 2
            return .quantity(.number(sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]))
        case "fact", "factorial":
            guard first.value >= 0, first.value <= 170 else { throw CalcError.invalid }
            return .quantity(.number(tgamma(first.value.rounded() + 1)))
        default: throw CalcError.invalid
        }
    }

    /// A word as a unit: "km", "usd", "ft²". Throws when it is money and
    /// the rates have not come yet.
    private func unitWord(_ word: String) throws -> Unit? {
        if options.minutesForM, word == "m" { return Units.named("min") }
        if let unit = try Self.unitOrMoney(word) { return unit }
        return nil
    }

    static func unitOrMoney(_ word: String) throws -> Unit? {
        if let unit = Units.named(word) { return unit }
        if Money.isCurrency(word) {
            guard let unit = Money.unit(word) else { throw CalcError.needsRates }
            return unit
        }
        return nil
    }

    /// The power written after a unit belongs to the unit alone: "5 m^2"
    /// is five square metres, not twenty-five.
    private mutating func poweredUnit(_ unit: Unit) -> Unit {
        guard peek() == .op("^"), case .number(let power, _) = peek(1), power == power.rounded(), abs(power) <= 4 else { return unit }
        index += 2
        return unit.power(Int(power))
    }

    private func apply(_ unit: Unit, to value: Quantity) throws -> Quantity {
        if let existing = value.unit {
            // "5 km h": km·h, rarely meant.
            return Quantity(value: value.value, unit: existing * unit)
        }
        if let scale = Units.scales[unit.symbol], unit.dims.isNone { return .number(value.value * scale) }
        return Quantity(value: value.value, unit: unit, isPercent: false, format: value.format)
    }

    private func combine(_ a: Value, _ op: String, _ b: Value) throws -> Value {
        switch (a, b) {
        case (.quantity(let x), .quantity(let y)):
            var result = try combine(x, op, y)
            // How the left was shown carries on, if it still fits.
            result.format = result.format ?? x.format ?? y.format
            switch result.format {
            case .duration?: if !result.isTime { result.format = nil }
            case .base?, .plain?: if result.unit != nil { result.format = nil }
            default: break
            }
            return .quantity(result)
        case (.moment(let m), .quantity(let q)) where op == "+" || op == "-":
            return .moment(try m.adding(q, sign: op == "+" ? 1 : -1))
        case (.quantity(let q), .moment(let m)) where op == "+" || op == "after" || op == "from":
            return .moment(try m.adding(q))
        case (.quantity(let q), .moment(let m)) where op == "before":
            return .moment(try m.adding(q, sign: -1))
        case (.moment(let x), .moment(let y)) where op == "-":
            // Two days of no particular year are in the same one: "dec 25 - nov 1".
            if !x.yearGiven, !y.yearGiven { return .quantity(y.inThisYear().span(to: x.inThisYear())) }
            return .quantity(y.span(to: x))
        default:
            throw CalcError.invalid
        }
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

    /// A unit that came out as nothing (m/m) becomes a plain number, and
    /// one made of several kinds becomes the unit it is: 300 kWh / 5 h is
    /// 60 kW, 5 kg × 9.8 m/s² is 49 N. Areas and volumes of one unit stay
    /// as written: cm², ft³.
    private func simplify(_ q: Quantity) -> Quantity {
        guard let unit = q.unit else { return q }
        if unit.dims.isNone { return .number(q.value * unit.factor) }
        let kinds = unit.dims.powers.filter { $0 != 0 }.count
        guard kinds >= 2 || unit.dims.powers.contains(where: { $0 < 0 }), unit.currency == nil, unit.dims.powers[6] == 0 else { return q }
        if let named = Units.named(like: unit) ?? Units.readable(q.value, unit), let converted = q.converted(to: named) {
            return Quantity(value: converted.value, unit: named, format: q.format)
        }
        return q
    }
}

private extension Character {
    /// 0 to 9: "²" and "½" count as numbers to Swift, but are not digits to type.
    var isDigit: Bool { isASCII && isNumber }
}
