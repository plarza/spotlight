import Foundation

/// The seven things a quantity can be made of: length, mass, time,
/// temperature, data, angle and money. A unit is a power of each.
struct Dimensions: Hashable {
    var powers: [Int8]

    static let count = 7
    static let none = Dimensions(powers: [Int8](repeating: 0, count: count))
    static func base(_ index: Int, _ power: Int8 = 1) -> Dimensions {
        var dims = none
        dims.powers[index] = power
        return dims
    }

    static let length = base(0), mass = base(1), time = base(2), temperature = base(3), data = base(4), angle = base(5), money = base(6)

    var isNone: Bool { powers.allSatisfy { $0 == 0 } }

    static func * (a: Dimensions, b: Dimensions) -> Dimensions { Dimensions(powers: zip(a.powers, b.powers).map { $0 + $1 }) }
    static func / (a: Dimensions, b: Dimensions) -> Dimensions { Dimensions(powers: zip(a.powers, b.powers).map { $0 - $1 }) }
    func power(_ n: Int8) -> Dimensions { Dimensions(powers: powers.map { $0 * n }) }
}

/// A unit: how many base units one of it is, what it measures, and the name
/// it is written with.
struct Unit: Equatable {
    var symbol: String
    var dims: Dimensions
    /// Base units per one of this.
    var factor: Double
    /// For temperatures: base = value × factor + offset.
    var offset: Double = 0
    /// A currency code, when this is money.
    var currency: String?

    static func == (a: Unit, b: Unit) -> Bool { a.symbol == b.symbol && a.dims == b.dims && a.factor == b.factor }

    var isTemperature: Bool { dims == .temperature }

    static func * (a: Unit, b: Unit) -> Unit {
        let symbol = a.symbol == b.symbol ? a.symbol + "²" : a.symbol + "·" + b.symbol
        return Unit(symbol: symbol, dims: a.dims * b.dims, factor: a.factor * b.factor)
    }

    static func / (a: Unit, b: Unit) -> Unit {
        Unit(symbol: a.symbol + "/" + b.symbol, dims: a.dims / b.dims, factor: a.factor / b.factor)
    }

    func power(_ n: Int) -> Unit {
        let marks = [2: "²", 3: "³"]
        let symbol = marks[n].map { self.symbol + $0 } ?? "\(self.symbol)^\(n)"
        return Unit(symbol: symbol, dims: dims.power(Int8(n)), factor: pow(factor, Double(n)))
    }
}

enum Units {
    /// Every unit by each name it is written with. Matching is exact first,
    /// then without case: "GB" and "Gb" are different, "km" and "KM" are not.
    private static var exact: [String: Unit] = [:]
    private static var loose: [String: Unit] = [:]
    /// Every unit once, in the order added: the first of a kind is its usual name.
    private static var all: [Unit] = []

    private static func add(_ names: [String], _ dims: Dimensions, _ factor: Double, offset: Double = 0, caseSensitive: Bool = false) {
        let unit = Unit(symbol: names[0], dims: dims, factor: factor, offset: offset)
        all.append(unit)
        for name in names {
            exact[name] = unit
            if !caseSensitive, loose[name.lowercased()] == nil { loose[name.lowercased()] = unit }
        }
    }

    private static let built: Void = {
        let L = Dimensions.length, M = Dimensions.mass, T = Dimensions.time, D = Dimensions.data, A = Dimensions.angle
        // Length
        add(["m", "meter", "meters", "metre", "metres"], L, 1)
        add(["km", "kilometer", "kilometers", "kilometre", "kilometres", "kms"], L, 1000)
        add(["cm", "centimeter", "centimeters", "centimetre", "centimetres"], L, 0.01)
        add(["mm", "millimeter", "millimeters", "millimetre", "millimetres"], L, 0.001)
        add(["µm", "um", "micrometer", "micrometers", "micron", "microns"], L, 1e-6)
        add(["nm", "nanometer", "nanometers"], L, 1e-9)
        add(["mi", "mile", "miles"], L, 1609.344)
        add(["yd", "yard", "yards", "yds"], L, 0.9144)
        add(["ft", "foot", "feet", "'"], L, 0.3048)
        add(["in", "inch", "inches", "\"", "″"], L, 0.0254)
        add(["nmi", "nautical mile", "nautical miles"], L, 1852)
        add(["ly", "light year", "light years", "lightyear", "lightyears"], L, 9.4607304725808e15)
        add(["au", "astronomical unit"], L, 1.495978707e11)
        // Mass
        add(["kg", "kilogram", "kilograms", "kilo", "kilos", "kgs"], M, 1)
        add(["g", "gram", "grams", "gramme", "grammes", "gr"], M, 0.001)
        add(["mg", "milligram", "milligrams"], M, 1e-6)
        add(["µg", "ug", "mcg", "microgram", "micrograms"], M, 1e-9)
        add(["t", "tonne", "tonnes", "metric ton", "metric tons"], M, 1000)
        add(["lb", "lbs", "pound", "pounds"], M, 0.45359237)
        add(["oz", "ounce", "ounces"], M, 0.028349523125)
        add(["st", "stone", "stones"], M, 6.35029318)
        add(["ton", "tons", "short ton"], M, 907.18474)
        // Time
        add(["s", "sec", "secs", "second", "seconds"], T, 1)
        add(["ms", "millisecond", "milliseconds", "msec"], T, 0.001)
        add(["µs", "us", "microsecond", "microseconds"], T, 1e-6)
        add(["ns", "nanosecond", "nanoseconds"], T, 1e-9)
        add(["min", "mins", "minute", "minutes"], T, 60)
        add(["h", "hr", "hrs", "hour", "hours"], T, 3600)
        add(["day", "days", "d"], T, 86400)
        add(["week", "weeks", "wk", "wks"], T, 604_800)
        add(["fortnight", "fortnights"], T, 1_209_600)
        add(["month", "months", "mo"], T, 2_629_746)
        add(["year", "years", "yr", "yrs", "y"], T, 31_556_952)
        add(["decade", "decades"], T, 315_569_520)
        add(["century", "centuries"], T, 3_155_695_200)
        // Temperature, in kelvin.
        add(["°C", "c", "celsius", "degc", "°c", "centigrade"], .temperature, 1, offset: 273.15)
        add(["°F", "f", "fahrenheit", "degf", "°f"], .temperature, 5.0 / 9, offset: 459.67 * 5 / 9)
        add(["K", "kelvin", "kelvins", "°K"], .temperature, 1, caseSensitive: true)
        // Area
        add(["ha", "hectare", "hectares"], L.power(2), 10_000)
        add(["acre", "acres", "ac"], L.power(2), 4046.8564224)
        // Volume
        add(["L", "l", "liter", "liters", "litre", "litres", "ltr"], L.power(3), 0.001)
        add(["mL", "ml", "milliliter", "milliliters", "millilitre", "millilitres"], L.power(3), 1e-6)
        add(["cL", "cl", "centiliter", "centiliters"], L.power(3), 1e-5)
        add(["dL", "dl", "deciliter", "deciliters"], L.power(3), 1e-4)
        add(["gal", "gallon", "gallons"], L.power(3), 0.003785411784)
        add(["qt", "quart", "quarts"], L.power(3), 0.000946352946)
        add(["pint", "pints"], L.power(3), 0.000473176473)
        add(["cup", "cups"], L.power(3), 0.0002365882365)
        add(["fl oz", "floz", "fluid ounce", "fluid ounces"], L.power(3), 2.95735295625e-5)
        add(["tbsp", "tablespoon", "tablespoons", "tbs"], L.power(3), 1.478676478125e-5)
        add(["tsp", "teaspoon", "teaspoons"], L.power(3), 4.92892159375e-6)
        // Speed
        add(["mph", "miles per hour"], L / T, 0.44704)
        add(["km/h", "kph", "kmh", "kmph", "kilometers per hour"], L / T, 1000.0 / 3600)
        add(["kn", "knot", "knots", "kt", "kts"], L / T, 1852.0 / 3600)
        add(["mach"], L / T, 343)
        // Data: B bytes, b bits; plain lowercase "kb", "mb", "gb" are bytes.
        add(["B", "byte", "bytes"], D, 1, caseSensitive: true)
        add(["b", "bit", "bits"], D, 0.125, caseSensitive: true)
        for (index, prefix) in ["k", "M", "G", "T", "P"].enumerated() {
            let power = pow(1000.0, Double(index + 1)), binary = pow(1024.0, Double(index + 1))
            let lower = prefix.lowercased()
            let word = ["kilo", "mega", "giga", "tera", "peta"][index]
            add(["\(prefix)B", "\(lower)b", "\(prefix)b".uppercased(), "\(word)byte", "\(word)bytes"], D, power, caseSensitive: true)
            // "kb" stays kilobytes: only "Kb" and "kbit" are kilobits.
            let bitNames = index == 0 ? ["Kb", "kbit", "Kbit"] : ["\(prefix)b", "\(prefix)bit"]
            add(bitNames + ["\(word)bit", "\(word)bits"], D, power / 8, caseSensitive: true)
            add(["\(prefix)iB", "\(lower)ib", "\(prefix)ib", "\(word.prefix(2))bibyte", "\(word.prefix(2))bibytes"], D, binary, caseSensitive: true)
            add(["\(prefix)bps", "\(lower)bps"], D / T, power / 8, caseSensitive: true)
            add(["\(prefix)B/s", "\(prefix)Bps"], D / T, power, caseSensitive: true)
        }
        add(["kB", "KB"], D, 1000, caseSensitive: true)
        // Energy and power
        let energy = M * L.power(2) / T.power(2)
        add(["J", "joule", "joules"], energy, 1)
        add(["kJ", "kilojoule", "kilojoules"], energy, 1000)
        add(["cal", "calorie", "calories"], energy, 4.184, caseSensitive: true)
        add(["kcal", "Cal", "kilocalorie", "kilocalories"], energy, 4184, caseSensitive: true)
        add(["Wh", "wh", "watt hour", "watt hours"], energy, 3600)
        add(["kWh", "kwh", "kilowatt hour", "kilowatt hours"], energy, 3_600_000)
        add(["BTU", "btu"], energy, 1055.06)
        add(["eV", "ev", "electronvolt"], energy, 1.602176634e-19)
        let power = energy / T
        add(["W", "w", "watt", "watts"], power, 1)
        add(["kW", "kw", "kilowatt", "kilowatts"], power, 1000)
        add(["MW", "megawatt", "megawatts"], power, 1e6, caseSensitive: true)
        add(["hp", "horsepower"], power, 745.69987158227)
        // Pressure
        let pressure = M / L / T.power(2)
        add(["Pa", "pa", "pascal", "pascals"], pressure, 1)
        add(["kPa", "kpa", "kilopascal"], pressure, 1000)
        add(["bar", "bars"], pressure, 100_000)
        add(["psi"], pressure, 6894.757293168)
        add(["atm", "atmosphere", "atmospheres"], pressure, 101_325)
        add(["mmHg", "mmhg"], pressure, 133.322387415)
        // Force
        add(["N", "newton", "newtons"], M * L / T.power(2), 1, caseSensitive: true)
        // Angle
        add(["rad", "radian", "radians"], A, 1)
        add(["°", "deg", "degree", "degrees"], A, .pi / 180)
        add(["grad", "gradian", "gradians"], A, .pi / 200)
        add(["turn", "turns", "revolution", "revolutions", "rev"], A, 2 * .pi)
        // Frequency
        add(["Hz", "hz", "hertz"], Dimensions.none / T, 1)
        add(["kHz", "khz", "kilohertz"], Dimensions.none / T, 1000)
        add(["MHz", "mhz", "megahertz"], Dimensions.none / T, 1e6)
        add(["GHz", "ghz", "gigahertz"], Dimensions.none / T, 1e9)
        add(["rpm"], A / T, 2 * .pi / 60)
        // Typography: 16 px to the rem, 96 px to the inch.
        add(["px", "pixel", "pixels"], L, 0.0254 / 96)
        add(["pt", "point", "points"], L, 0.0254 / 72)
        add(["rem", "em"], L, 0.0254 / 96 * 16)
    }()

    static func named(_ name: String) -> Unit? {
        _ = built
        if let unit = exact[name] { return unit }
        // An unknown capitalisation: only names that are not case-sensitive.
        return loose[name.lowercased()]
    }

    /// The named unit a made-up one is: kWh/h is kW, kW·h is kWh,
    /// kg·m/s² is N, GB/s is GB/s. Nil when none is exactly it.
    static func named(like unit: Unit) -> Unit? {
        _ = built
        return all.first { $0.dims == unit.dims && $0.offset == 0 && abs($0.factor / unit.factor - 1) < 1e-9 }
    }

    /// When no unit is exactly it, the one of its kind whose number falls
    /// between 1 and 1000: 2 kW·min is 120 kJ.
    static func readable(_ value: Double, _ unit: Unit) -> Unit? {
        let families: [[String]] = [["W", "kW", "MW"], ["J", "kJ", "Wh", "kWh"], ["N"], ["Pa", "kPa", "bar"], ["Hz", "kHz", "MHz", "GHz"]]
        for family in families {
            let units = family.compactMap { named($0) }
            guard units.first?.dims == unit.dims else { continue }
            let base = value * unit.factor
            return units.first { (1..<1000).contains(abs(base / $0.factor)) } ?? units.first
        }
        return nil
    }

    /// The unit in the other system, for showing a lone measurement both
    /// ways: "5 mi" is also "8.05 km".
    static func counterpart(of unit: Unit, value: Double) -> Unit? {
        let pairs: [String: String] = [
            "km": "mi", "mi": "km", "m": "ft", "ft": "m", "cm": "in", "in": "cm", "mm": "in", "yd": "m",
            "kg": "lb", "lb": "kg", "g": "oz", "oz": "g", "st": "kg", "t": "ton", "ton": "t",
            "°C": "°F", "°F": "°C", "K": "°C",
            "L": "gal", "gal": "L", "mL": "fl oz", "fl oz": "mL", "cup": "mL", "tbsp": "mL", "tsp": "mL", "qt": "L", "pint": "mL",
            "mph": "km/h", "km/h": "mph", "kn": "km/h",
            "ha": "acre", "acre": "ha", "J": "cal", "cal": "J", "kcal": "kJ", "kJ": "kcal", "kW": "hp", "hp": "kW",
            "psi": "bar", "bar": "psi", "°": "rad", "rad": "°", "px": "rem", "rem": "px", "pt": "px",
            "B": "b", "kB": "KiB", "MB": "MiB", "GB": "GiB", "TB": "TiB", "KiB": "kB", "MiB": "MB", "GiB": "GB", "TiB": "TB",
            "Mb": "MB", "Gb": "GB", "Mbps": "MB/s", "Gbps": "MB/s",
            "min": "s", "h": "min", "s": "ms", "day": "h", "week": "day", "month": "day", "year": "day",
        ]
        // An area or volume of lengths: m² is ft², km² is mi².
        if let mark = unit.symbol.last, let power = ["²": 2, "³": 3][mark],
           let length = named(String(unit.symbol.dropLast())), length.dims == .length,
           let name = pairs[length.symbol], let other = named(name) {
            return other.power(power)
        }
        guard let name = pairs[unit.symbol] else { return nil }
        return named(name)
    }

    /// How a quantity is written with its unit: "3.71 weeks", "1 day",
    /// "5 km", "20°C".
    static func written(_ number: String, _ value: Double, _ unit: Unit) -> String {
        if unit.isTemperature || unit.symbol == "°" { return number + unit.symbol }
        let plurals = ["day": "days", "week": "weeks", "fortnight": "fortnights", "month": "months", "year": "years",
                       "decade": "decades", "century": "centuries", "acre": "acres", "cup": "cups", "pint": "pints",
                       "turn": "turns", "mach": "mach"]
        if let plural = plurals[unit.symbol], abs(value) != 1 { return number + " " + plural }
        return number + " " + unit.symbol
    }

    /// Words that mean multiplying: "5 thousand", "2.5 million".
    static let scales: [String: Double] = [
        "thousand": 1e3, "million": 1e6, "mil": 1e6, "billion": 1e9, "bn": 1e9, "trillion": 1e12,
        "hundred": 100, "dozen": 12, "k": 1e3, "K": 1e3,
    ]
}
