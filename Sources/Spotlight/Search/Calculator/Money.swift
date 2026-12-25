import Foundation

/// Exchange rates for currencies and the main cryptocurrencies, fetched when
/// money is first asked about and kept for a few hours.
@Observable final class Rates {
    static let shared = Rates()

    nonisolated struct Table: Codable {
        /// Units of each currency per US dollar.
        var perDollar: [String: Double]
        var fetched: Date
    }

    private(set) var table: Table?
    @ObservationIgnored private var fetching = false
    /// Off the net, not asked for again with every key.
    @ObservationIgnored private var tried = Date.distantPast
    /// The last try didn't reach them, and there are none from before.
    private(set) var isUnreachable = false
    private init() {
        table = Store.load(Table.self, from: "rates.json")
    }

    var isStale: Bool { (table?.fetched.timeIntervalSinceNow ?? -.infinity) < -6 * 3600 }

    /// Fetches if what is held is old, as the launcher opens, so a question about money never waits. Only if allowed in
    /// Settings.
    func refreshIfNeeded() {
        guard isStale, !fetching, tried.timeIntervalSinceNow < -64, Pref.calculatorRates.value else { return }
        tried = Date()
        fetching = true
        Task.detached(priority: .utility) {
            let table = await Self.fetch()
            await MainActor.run {
                self.fetching = false
                if self.isUnreachable != (table == nil && self.table == nil) { self.isUnreachable.toggle() }
                guard let table else { return }
                self.table = table
                Store.save(table, to: "rates.json")
            }
        }
    }

    static let crypto: [String: String] = [
        "BTC": "bitcoin", "ETH": "ethereum", "SOL": "solana", "DOGE": "dogecoin", "LTC": "litecoin", "XRP": "ripple",
        "ADA": "cardano", "BNB": "binancecoin", "DOT": "polkadot", "AVAX": "avalanche-2", "USDT": "tether",
        "USDC": "usd-coin", "TRX": "tron", "TON": "the-open-network", "LINK": "chainlink", "XMR": "monero",
    ]

    private static func fetch() async -> Table? {
        let session = URLSession(configuration: .ephemeral)
        guard let url = URL(string: "https://open.er-api.com/v6/latest/USD"),
              let (data, _) = try? await session.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rates = json["rates"] as? [String: Double]
        else { return nil }
        var perDollar = rates
        let ids = crypto.values.joined(separator: ",")
        if let url = URL(string: "https://api.coingecko.com/api/v3/simple/price?ids=\(ids)&vs_currencies=usd"),
           let (data, _) = try? await session.data(from: url),
           let prices = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Double]] {
            for (code, id) in crypto {
                if let usd = prices[id]?["usd"], usd > 0 { perDollar[code] = 1 / usd }
            }
        }
        return Table(perDollar: perDollar, fetched: Date())
    }
}

enum Money {
    /// Signs and words for currencies, beyond their ISO codes.
    static let names: [String: String] = {
        var names: [String: String] = [
            "€": "EUR", "£": "GBP", "¥": "JPY", "₹": "INR", "₩": "KRW", "₽": "RUB", "₺": "TRY", "₪": "ILS",
            "₫": "VND", "฿": "THB", "₱": "PHP", "¢": "USD_CENT",
            "dollar": "USD", "dollars": "USD", "buck": "USD", "bucks": "USD", "usd": "USD",
            "euro": "EUR", "euros": "EUR", "quid": "GBP", "sterling": "GBP", "yen": "JPY", "yuan": "CNY", "rmb": "CNY",
            "renminbi": "CNY", "rupee": "INR", "rupees": "INR", "won": "KRW", "ruble": "RUB", "rubles": "RUB",
            "rouble": "RUB", "roubles": "RUB", "franc": "CHF", "francs": "CHF", "peso": "MXN", "pesos": "MXN",
            "real": "BRL", "reais": "BRL", "lira": "TRY", "baht": "THB", "rand": "ZAR", "shekel": "ILS", "shekels": "ILS",
            "dirham": "AED", "dirhams": "AED", "ringgit": "MYR", "dong": "VND", "zloty": "PLN", "forint": "HUF",
            "bitcoin": "BTC", "bitcoins": "BTC", "ether": "ETH", "ethereum": "ETH", "solana": "SOL", "dogecoin": "DOGE",
            "litecoin": "LTC", "ripple": "XRP", "cardano": "ADA", "monero": "XMR", "sats": "SAT", "satoshi": "SAT",
        ]
        // "$" is the local dollar where there is one, else the US dollar.
        let local = Locale.current.currency?.identifier ?? "USD"
        let symbol = Locale.current.currencySymbol ?? "$"
        names["$"] = symbol.hasSuffix("$") && symbol.count <= 3 ? local : "USD"
        return names
    }()

    static var localCurrency: String { Locale.current.currency?.identifier ?? "USD" }

    private static let isoCodes: Set<String> = Set(Locale.commonISOCurrencyCodes)

    /// The code a word stands for, without needing rates.
    static func code(_ word: String) -> String? {
        if let code = names[word] ?? names[word.lowercased()] { return code }
        let upper = word.uppercased()
        // A three-letter code only counts when it is a real currency, and
        // in capitals or a well-known one in lowercase.
        if word.count == 3, isoCodes.contains(upper) { return upper }
        if Rates.crypto[upper] != nil, word == upper || word.count > 3 { return upper }
        if Rates.crypto[upper] != nil, ["btc", "eth", "sol", "doge", "ltc", "xrp", "xmr"].contains(word) { return upper }
        return nil
    }

    static func isCurrency(_ word: String) -> Bool { code(word) != nil }

    /// The currency as a unit, or nil while there are no rates for it.
    static func unit(_ word: String) -> Unit? {
        guard let code = code(word) else { return nil }
        Rates.shared.refreshIfNeeded()
        let table = Rates.shared.table?.perDollar
        switch code {
        case "USD": return Unit(symbol: "USD", dims: .money, factor: 1, currency: "USD")
        case "USD_CENT": return Unit(symbol: "¢", dims: .money, factor: 0.01, currency: "USD")
        case "SAT":
            guard let btc = table?["BTC"] else { return nil }
            return Unit(symbol: "sat", dims: .money, factor: 1 / btc / 100_000_000, currency: "SAT")
        default:
            guard let rate = table?[code], rate > 0 else { return nil }
            return Unit(symbol: code, dims: .money, factor: 1 / rate, currency: code)
        }
    }

    /// "1 USD = 156.32 JPY · Rates of today, 10:32", for the first currency typed that isn't the answer's.
    static func rate(from typed: [String], to code: String) -> String {
        guard let from = typed.first(where: { $0 != code }), let a = unit(from), let b = unit(code), let fetched = Rates.shared.table?.fetched else { return "" }
        let when = Calendar.current.isDateInToday(fetched) ? "today, " + fetched.formatted(date: .omitted, time: .shortened)
            : fetched.formatted(date: .abbreviated, time: .shortened)
        return "1 \(from) = \(Calculator.format(a.factor / b.factor, significant: 5)) \(code) · Rates of \(when)"
    }

    static func format(_ value: Double, code: String) -> String {
        if Rates.crypto[code] != nil || code == "SAT" {
            return Calculator.format(value, significant: 8) + " " + code
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = code
        formatter.locale = Locale.current
        if code != localCurrency, let symbol = symbol(code) { formatter.currencySymbol = symbol }
        if abs(value) < 0.01, value != 0 { formatter.maximumFractionDigits = 6 }
        return formatter.string(from: NSNumber(value: value)) ?? "\(value) \(code)"
    }

    /// The sign a foreign currency is written with where it cannot be
    /// mistaken: "¥" for yen, "€", "£", but "US$" beside your own dollar
    /// and "CN¥" beside the yen. Nil leaves the code: "CHF 20".
    private static func symbol(_ code: String) -> String? {
        let dollars = ["USD": "US$", "CAD": "CA$", "AUD": "A$", "NZD": "NZ$", "HKD": "HK$", "SGD": "S$", "MXN": "MX$", "TWD": "NT$"]
        if let dollar = dollars[code] { return dollar }
        if code == "CNY" { return "CN¥" }
        let style = FloatingPointFormatStyle<Double>.Currency(code: code, locale: .current).presentation(.narrow)
        let written: String = style.format(0)
        let narrow = String(written.filter { (c: Character) in !c.isNumber && !c.isWhitespace && !".,-".contains(c) })
        guard !narrow.isEmpty, !narrow.contains(where: { (c: Character) in c.isLetter }), narrow != "$" else { return nil }
        return narrow
    }
}
