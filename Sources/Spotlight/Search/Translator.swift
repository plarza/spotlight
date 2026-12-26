import AVFoundation
import AzaSystem
import NaturalLanguage
import SwiftUI
import Synchronization
import Translation

/// Text put into another language by macOS's own translator, on this Mac.
nonisolated enum Translator {
    /// What was asked for: "good morning in spanish".
    struct Wish: Hashable, Sendable { let text: String, to: String }
    enum Answer: Sendable, Equatable {
        case text(String, from: String)
        /// macOS can, once the language is downloaded.
        case missing
        case failed
    }

    /// The languages by the names people type: in English, in the Mac's language and in their own.
    private struct Tongues: Sendable { var names: [String: String] = [:], codes: [String] = [] }
    private static let tongues = Mutex(Tongues())
    private static let answers = Mutex(Kept())
    private struct Kept { var all: [Wish: Answer] = [:], order: [Wish] = [] }

    /// What macOS can translate into, asked once.
    @concurrent static func learn() async {
        guard tongues.withLock(\.codes.isEmpty) else { return }
        let found = await LanguageAvailability().supportedLanguages
        var known = Tongues()
        for language in found {
            // One for each script, not for each country: "en", "zh-Hans", "zh-Hant".
            guard let code = language.languageCode?.identifier else { continue }
            let id = code == "zh" ? (language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans") : code
            guard !known.codes.contains(id) else { continue }
            known.codes.append(id)
            for place in ["en", Locale.current.identifier, id] {
                if let name = Locale(identifier: place).localizedString(forIdentifier: id)?.lowercased() { known.names[name] = id }
            }
        }
        for (name, id) in ["chinese": "zh-Hans", "mandarin": "zh-Hans", "simplified chinese": "zh-Hans", "traditional chinese": "zh-Hant", "norwegian": "nb", "brazilian": "pt", "brazilian portuguese": "pt"] where known.codes.contains(id) { known.names[name] = id }
        tongues.withLock { $0 = known }
    }

    /// "good morning in spanish", "translate good morning to spanish", "how do you say good morning in spanish", "spanish for good morning".
    static func wish(_ query: String) -> Wish? {
        let names = tongues.withLock(\.names), query = query.trimmed, lower = query.lowercased()
        guard !names.isEmpty, query.count >= 5 else { return nil }
        for (asks, words) in asking where lower.hasPrefix(asks) {
            let rest = query.dropFirst(asks.count)
            if let (text, to) = split(rest, at: words, names) { return Wish(text: clean(text), to: to) }
            // No language said: into this Mac's, or if it's in that already, into the one last asked for.
            // "translate good morning to sp" is about to say it.
            guard asks == "translate " else { continue }
            if ahead(query) != nil { return nil }
            let text = clean(rest)
            return text.count < 3 ? nil : isOwn(text) ? recent.first.map { Wish(text: text, to: $0) } : Wish(text: text, to: own)
        }
        if let (text, to) = split(query[...], at: [" in "], names) { return Wish(text: clean(text), to: to) }
        if let at = lower.range(of: " for "), let to = names[String(lower[..<at.lowerBound])] {
            let text = clean(query.dropFirst(lower.distance(from: lower.startIndex, to: at.upperBound)))
            if !text.isEmpty { return Wish(text: text, to: to) }
        }
        return nil
    }

    /// Something to translate that says no language, before any was ever asked for.
    static func lacksLanguage(_ query: String) -> Bool {
        let query = query.trimmed
        return query.lowercased().hasPrefix("translate ") && query.count >= 13 && isKnown && wish(query) == nil && ahead(query) == nil
    }
    private static var isKnown: Bool { tongues.withLock { !$0.names.isEmpty } }

    private static let asking: [(String, [String])] = [("translate ", [" to ", " into ", " in "]), ("how do you say ", [" in "]), ("how do i say ", [" in "]), ("how to say ", [" in "]), ("say ", [" in "]), ("what is ", [" in "]), ("what's ", [" in "]), ("what’s ", [" in "])]
    private static func clean(_ text: Substring) -> String { String(text).trimmingCharacters(in: CharacterSet(charactersIn: " \"“”«»„:")) }

    /// The languages asked for, the last first.
    static var recent: [String] { Pref.store.stringArray(forKey: "translate.recent") ?? [] }
    private static func used(_ to: String) {
        guard code(to) != code(own), recent.first != to else { return }
        Pref.store.set(Array(([to] + recent.filter { $0 != to }).prefix(8)), forKey: "translate.recent")
    }

    /// What will be asked for once the language's name is finished: "good morning in sp". By then it is translated.
    static func ahead(_ query: String) -> Wish? {
        let lower = query.lowercased()
        var words = [" in "], from = query.startIndex
        if let (asks, its) = asking.first(where: { lower.hasPrefix($0.0) }) { words = its; from = query.index(query.startIndex, offsetBy: asks.count) }
        guard let at = words.compactMap({ query.range(of: $0, options: [.caseInsensitive, .backwards], range: from..<query.endIndex) }).max(by: { $0.lowerBound < $1.lowerBound }) else { return nil }
        let text = clean(query[from..<at.lowerBound]), typed = query[at.upperBound...].lowercased(), recent = recent
        // Someone who never translates pays for this only once it's nearly certain.
        guard text.count >= 2, typed.count >= (recent.isEmpty ? 3 : 1) else { return nil }
        let found = Set(tongues.withLock { $0.names.filter { $0.key.hasPrefix(typed) }.values })
        guard let to = found.count == 1 ? found.first : (recent + common).first(where: found.contains) else { return nil }
        return Wish(text: text, to: to)
    }
    private static let common = ["es", "fr", "de", "it", "pt", "ja", "zh-Hans", "ko"]

    /// The text before the last of `words` that a language follows.
    private static func split(_ text: Substring, at words: [String], _ names: [String: String]) -> (Substring, String)? {
        for word in words {
            guard let at = text.range(of: word, options: [.caseInsensitive, .backwards]), let to = names[text[at.upperBound...].lowercased().trimmed], !text[..<at.lowerBound].allSatisfy(\.isWhitespace) else { continue }
            return (text[..<at.lowerBound], to)
        }
        return nil
    }

    /// Without the country: "English", but "Chinese, Traditional".
    static func name(_ id: String) -> String {
        let language = Locale.Language(identifier: id), short = [language.languageCode?.identifier, id.contains("Han") ? language.script?.identifier : nil].compactMap(\.self).joined(separator: "-")
        return Locale.current.localizedString(forIdentifier: short) ?? id
    }
    static var own: String { Locale.preferredLanguages.first ?? "en" }
    private static func code(_ id: String) -> String { Locale.Language(identifier: id).languageCode?.identifier ?? id }

    static func known(_ wish: Wish) -> Answer? { answers.withLock { $0.all[wish] } }

    @concurrent static func answer(_ wish: Wish) async -> Answer {
        used(wish.to)
        return await made(wish)
    }

    @concurrent private static func made(_ wish: Wish) async -> Answer {
        if let known = known(wish) { return known }
        guard let from = source(of: wish.text, to: wish.to) else { return .failed }
        return keep(await Interpreter.shared.translate(Wish(text: String(wish.text.prefix(4096)), to: wish.to), from), wish)
    }

    /// Translates what is about to be asked for, one guess at a time: the translator takes them one after another, and a queue of old guesses would hold up the answer.
    static func guess(_ query: String) {
        guard let wish = ahead(query), known(wish) == nil, guessing.withLock({ now in if now { return false }; now = true; return true }) else { return }
        Task(priority: .userInitiated) { _ = await made(wish); guessing.withLock { $0 = false } }
    }
    private static let guessing = Mutex(false)

    /// As the launcher opens, for someone who translates: the translator sleeps after a while and takes a second or more to wake.
    static func wake() {
        guard let to = recent.first else { return }
        Task(priority: .utility) { await Interpreter.shared.wake(to) }
    }

    /// Whether it is in this Mac's language, as far as a few words say.
    private static func isOwn(_ text: String) -> Bool {
        let guess = NLLanguageRecognizer(), own = code(own)
        guess.languageConstraints = tongues.withLock(\.codes).map { NLLanguage($0) }
        guess.processString(String(text.prefix(1024)))
        let found = guess.languageHypotheses(withMaximum: 8), mine = found.filter { code($0.key.rawValue) == own }.values.max() ?? 0
        return mine * 2 >= (found.filter { code($0.key.rawValue) != own }.values.max() ?? 0)
    }

    private static func keep(_ answer: Answer, _ wish: Wish) -> Answer {
        // Neither lasts: a language may be downloaded, a hiccup pass.
        guard case .text = answer else { return answer }
        answers.withLock { kept in
            if kept.all.updateValue(answer, forKey: wish) == nil { kept.order.append(wish) }
            if kept.order.count > 256 { kept.all[kept.order.removeFirst()] = nil }
        }
        return answer
    }

    /// Which language it is in. A few words are easily taken for another: into a foreign language it is this Mac's unless that's plainly wrong.
    static func source(of text: String, to: String) -> String? {
        let guess = NLLanguageRecognizer(), own = code(own), codes = tongues.withLock(\.codes)
        guess.languageConstraints = codes.map { NLLanguage($0) }
        guess.processString(String(text.prefix(1024)))
        let found = guess.languageHypotheses(withMaximum: 4).filter { code($0.key.rawValue) != code(to) }.max { $0.value < $1.value }
        if code(to) != own {
            guard let found, found.value > 0.9, text.split(separator: " ").count > 2 || !text.allSatisfy(\.isASCII) else { return Self.own }
            return code(found.key.rawValue) == own ? Self.own : found.key.rawValue
        }
        return found?.key.rawValue
    }
}

/// The sessions, one for each pair of languages, and what they are busy with.
private actor Interpreter {
    static let shared = Interpreter()
    private var sessions: [String: TranslationSession] = [:]
    /// Asked for twice, by a guess and then for real, it is translated once.
    private var running: [Translator.Wish: Task<Translator.Answer, Never>] = [:]

    func translate(_ wish: Translator.Wish, _ from: String) async -> Translator.Answer {
        if let task = running[wish] { return await task.value }
        let task = Task { await self.run(wish.text, from, wish.to) }
        running[wish] = task
        defer { running[wish] = nil }
        return await task.value
    }

    /// A word it hasn't kept the answer to.
    func wake(_ to: String) async { _ = await run("hello", Translator.own, to) }

    private func run(_ text: String, _ from: String, _ to: String) async -> Translator.Answer {
        let source = Locale.Language(identifier: from), target = Locale.Language(identifier: to), key = from + ">" + to
        if sessions[key] == nil {
            guard await LanguageAvailability(preferredStrategy: .highFidelity).status(from: source, to: target) == .installed else { return .missing }
            sessions[key] = TranslationSession(installedSource: source, target: target, preferredStrategy: .highFidelity)
        }
        guard let found = sessions[key] else { return .failed }
        // It takes requests from anywhere, one after another.
        nonisolated(unsafe) let session = found
        guard let made = try? await session.translate(text) else { sessions[key] = nil; return .failed }
        return .text(made.targetText, from: from)
    }
}

/// A translation in the results: what it says in the other language, and what was asked under it.
nonisolated struct TranslationRow: RichRow {
    let text: String?, asked: String, from: String?, to: String

    var spoken: String { text.map { "\($0), \(Translator.name(to))" } ?? "Translating" }
    private var pair: String { [from.map(Translator.name), Translator.name(to)].compactMap(\.self).joined(separator: " → ") }

    @MainActor var body: some View {
        HStack(alignment: .top, spacing: 12) {
            IconView(icon: .tile("character.bubble", .systemBlue), size: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(text ?? "Translating…").font(.system(size: (text ?? "").count > 64 ? 17 : 24, weight: .semibold))  // aza: an answer, set large while it's short
                    .foregroundStyle(.primary.opacity(text == nil ? 0.55 : 1)).lineLimit(8).fixedSize(horizontal: false, vertical: true)
                Text(asked).type(.detail).foregroundStyle(.primary.opacity(0.7)).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(pair).type(.note).foregroundStyle(.primary.opacity(0.7)).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: Corner.small, style: .continuous).fill(.primary.opacity(0.06)))
        }
        .padding(.vertical, 12)
    }
}

/// Reads a translation aloud, in a voice of its language.
enum Voice {
    private static let speaker = AVSpeechSynthesizer()
    static func say(_ text: String, in language: String) {
        speaker.stopSpeaking(at: .immediate)
        let words = AVSpeechUtterance(string: text), code = Locale.Language(identifier: language).languageCode?.identifier ?? language
        words.voice = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(code) }.max { $0.quality.rawValue < $1.quality.rawValue }
        speaker.speak(words)
    }
}
