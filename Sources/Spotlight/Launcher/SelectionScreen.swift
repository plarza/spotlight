import AppKit
import Carbon.HIToolbox
import NaturalLanguage
import Translation

/// What can be said of, and done with, the text selected in the app in front. Typing makes it an ordinary search.
final class SelectionScreen: Screen {
    let title = "Selection"
    let symbol = "text.cursor"
    let text: String
    var placeholder: String { let line = text.split(whereSeparator: \.isNewline).joined(separator: " "); return "“" + (line.count > 40 ? line.prefix(40) + "…" : line) + "”" }
    private var translated: (text: String, language: String)?
    private var defined = false

    init(_ text: String) { self.text = text }

    /// Asks the app in front what is selected and opens on that; with nothing selected it is the plain launcher.
    static func open() {
        if Launcher.shared.isVisible { return Launcher.shared.close() }
        Task {
            guard let text = await Typing.selection() else { return Launcher.shared.toggle() }
            Launcher.shared.open(SelectionScreen(String(text.prefix(16_384))))
        }
    }

    func results(for query: String, filter: String?) -> [ResultSection] {
        guard query.trimmed.isEmpty else { return RootScreen.shared.results(for: query, filter: nil) }
        var answers: [Item] = [], doing: [Item] = []
        let short = text.count < 200
        // The whole of it, or each amount, time and size in it.
        if Pref.calculator.value {
            for piece in short ? [text] + Self.parts(text) : Self.parts(text) {
                guard let result = Calculator.evaluate(piece), !answers.contains(where: { $0.title == result.value }), result.value != piece else { continue }
                var item = Items.calculation(result)
                item.actions.insert(LauncherAction("Replace the selection", symbol: "arrow.left.arrow.right", key: .command(kVK_ANSI_R)) {
                    Launcher.shared.close(); Task { try? await Task.sleep(for: .milliseconds(64)); Typing.insert(piece == self.text ? result.value : self.text.replacingOccurrences(of: piece, with: result.value)) }; return .stay
                }, at: min(1, item.actions.count))
                answers.append(item)
                if answers.count == 4 { break }
            }
        }
        if short, let color = ColorValue.parse(text) { answers.append(Items.color(color)) }
        if let translated {
            var item = Item(id: "selection:translated", title: translated.text, subtitle: "From \(translated.language)", icon: .tile("character.bubble", .systemBlue), actions: [
                LauncherAction("Copy", symbol: "doc.on.doc") { Paste.copy(translated.text); return .close },
                replace(with: translated.text),
            ], learns: false)
            item.isProse = true; item.drag = .text(translated.text)
            answers.append(item)
        }
        if Pref.dictionary.value, text.count < 40, text.split(separator: " ").count <= 3, case let page?? = Definitions.known(text) { answers.append(Items.definition(page)) }

        if short, let url = Intents.url(text) { doing.append(url) }
        doing += found()
        let engine = SearchEngine.current, words = String(text.prefix(256))
        doing.append(Item(id: "selection:web", title: "Search \(engine.site.name)", subtitle: "Web", icon: .file(Items.Apps.browser),
                          actions: [LauncherAction("Search", symbol: "globe") { NSWorkspace.shared.open(engine.url(words)); return .close }], learns: false))
        if short, Pref.files.value {
            doing.append(Item(id: "selection:files", title: "Find in files", subtitle: "Files", icon: .file(Items.Apps.finder), actions: [LauncherAction("Search files", symbol: "doc.text.magnifyingglass") { .push(FilesScreen(query: words)) }], learns: false))
        }
        if Pref.snippets.value {
            doing.append(Item(id: "selection:snippet", title: "Make it a snippet…", icon: .tile("text.quote", .systemPink), actions: [LauncherAction("New snippet…", symbol: "plus") { .push(SnippetScreen(Snippet(text: self.text))) }], learns: false))
        }
        let count = text.split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.count
        if count > 8 {
            doing.append(Items.note("\(count.formatted()) words, \(text.count.formatted()) characters", symbol: "textformat.123"))
        }
        return [ResultSection(title: nil, items: answers), ResultSection(title: answers.isEmpty ? nil : "Do", items: doing)]
    }

    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
        guard query.trimmed.isEmpty else { return await RootScreen.shared.later(for: query, filter: nil, partly: partly) }
        if Pref.dictionary.value, !defined, text.count < 40, text.split(separator: " ").count <= 3 {
            defined = true
            await Definitions.look(up: [text], suggesting: nil)
            guard !Task.isCancelled else { return nil }
            partly(results(for: query, filter: filter))
        }
        if translated == nil, let (made, language) = await Self.translate(text) { translated = (made, language) }
        return Task.isCancelled ? nil : results(for: query, filter: filter)
    }

    func isSettled(for query: String, _ results: [ResultSection]) -> Bool { !query.trimmed.isEmpty && RootScreen.shared.isSettled(for: query, results) }

    private func replace(with new: String) -> LauncherAction {
        LauncherAction("Replace the selection", symbol: "arrow.left.arrow.right", key: .command(kVK_ANSI_R)) {
            Launcher.shared.close()
            Task { try? await Task.sleep(for: .milliseconds(64)); Typing.insert(new) }
            return .stay
        }
    }

    /// Amounts, sizes and times inside a longer text.
    private static func parts(_ text: String) -> [String] {
        let text = String(text.prefix(4096))
        let patterns = [#"(?:[$€£¥]|US\$|A\$|AU\$)\s?\d[\d,.]*\d?(?:\s?[kKmM]\b)?"#, #"\d[\d,.]*\s?(?:usd|aud|eur|gbp|jpy|nzd|cad|chf|sgd|btc|eth)\b"#,
                        #"(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day\s+)?(?:at\s+)?\d{1,2}(?::\d{2})?\s?(?:am|pm)\s?(?:[pmce][sd]?t|gmt|utc|bst|cest|cet|jst|ist|ae[sd]t|nz[sd]t)\b"#,
                        #"\d[\d,.]*\s?(?:miles?|mi|feet|ft|inch(?:es)?|lbs?|pounds|oz|mph|gallons?|°?f|yards?|yd|km|kg|cm|mm)\b"#]
        return patterns.flatMap { pattern in
            (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive))?.matches(in: text, range: NSRange(text.startIndex..., in: text))
                .compactMap { Range($0.range, in: text).map { String(text[$0]).trimmed } } ?? []
        }
    }

    /// Dates, places, numbers to call and parcels, as macOS knows them.
    private func found() -> [Item] {
        let types: NSTextCheckingResult.CheckingType = [.date, .address, .phoneNumber, .link, .transitInformation]
        guard let detector = try? NSDataDetector(types: types.rawValue) else { return [] }
        let text = String(self.text.prefix(8192))
        var items: [Item] = []
        func add(_ id: String, _ title: String, _ subtitle: String, _ icon: ItemIcon, _ symbol: String, _ run: @escaping () -> Void) {
            guard !items.contains(where: { $0.id == id }), items.count < 6 else { return }
            items.append(Item(id: id, title: title, subtitle: subtitle, icon: icon, actions: [LauncherAction(title, symbol: symbol) { run(); return .close }], learns: false))
        }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            let words = Range(match.range, in: text).map { String(text[$0]) } ?? ""
            switch match.resultType {
            case .date:
                guard let date = match.date else { continue }
                let length = match.duration > 0 ? match.duration : 3600
                add("selection:date:\(words)", "Add to calendar", date.formatted(date: .complete, time: .shortened), .file(Items.Apps.calendar), "calendar.badge.plus") { Self.addToCalendar(date, length, self.text) }
            case .address:
                let place = words.split(whereSeparator: \.isNewline).joined(separator: ", ")
                guard let asked = place.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed), let url = URL(string: "maps://?q=" + asked) else { continue }
                add("selection:place:\(place)", "Show on the map", place, .file("/System/Applications/Maps.app"), "map") { NSWorkspace.shared.open(url) }
            case .phoneNumber:
                guard let number = match.phoneNumber, let url = URL(string: "tel:" + number.filter { !$0.isWhitespace }) else { continue }
                add("selection:call:\(number)", "Call \(number)", "Phone", .file("/System/Applications/FaceTime.app"), "phone") { NSWorkspace.shared.open(url) }
            case .link:
                guard let url = match.url, words != self.text else { continue }
                let isMail = url.scheme == "mailto"
                add("selection:link:\(url.absoluteString)", isMail ? "Write to \(words)" : "Open \(words)", isMail ? "Mail" : "Website", isMail ? .tile("envelope", .systemBlue) : .file(Items.Apps.browser), "arrow.up.forward") { NSWorkspace.shared.open(url) }
            default: continue
            }
        }
        return items
    }

    /// As a file Calendar opens and asks about: no permission, and he sees it before it is kept.
    private static func addToCalendar(_ date: Date, _ length: TimeInterval, _ text: String) {
        let form = DateFormatter()
        form.dateFormat = "yyyyMMdd'T'HHmmss'Z'"; form.timeZone = TimeZone(identifier: "UTC"); form.locale = Locale(identifier: "en_US_POSIX")
        let title = text.split(whereSeparator: \.isNewline).first.map { String($0.prefix(64)) } ?? "Event"
        let safe = title.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: ",", with: "\\,").replacingOccurrences(of: ";", with: "\\;")
        let event = ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//aza//Spotlight//EN", "BEGIN:VEVENT", "UID:" + UUID().uuidString, "DTSTAMP:" + form.string(from: .now), "DTSTART:" + form.string(from: date),
                     "DTEND:" + form.string(from: date.addingTimeInterval(length)), "SUMMARY:" + safe, "END:VEVENT", "END:VCALENDAR", ""].joined(separator: "\r\n")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Event \(UUID().uuidString.prefix(8)).ics")
        try? event.write(to: file, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: Items.Apps.calendar), configuration: NSWorkspace.OpenConfiguration())
    }

    /// Into his language, on this Mac, if it is in another and macOS has both.
    private nonisolated static func translate(_ text: String) async -> (String, String)? {
        guard text.count >= 3 else { return nil }
        let guess = NLLanguageRecognizer()
        guess.processString(String(text.prefix(1024)))
        guard let (from, sure) = guess.languageHypotheses(withMaximum: 1).first, sure > 0.75, let own = Locale.preferredLanguages.first.map({ Locale.Language(identifier: $0) }),
              from.rawValue.prefix(2) != (own.languageCode?.identifier ?? "en").prefix(2) else { return nil }
        let source = Locale.Language(identifier: from.rawValue)
        guard await LanguageAvailability().status(from: source, to: own) == .installed else { return nil }
        let session = TranslationSession(installedSource: source, target: own)
        guard let made = try? await session.translate(String(text.prefix(2048))) else { return nil }
        return (made.targetText, Locale.current.localizedString(forLanguageCode: from.rawValue) ?? from.rawValue)
    }
}
