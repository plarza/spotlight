import AVFoundation
import AzaSystem
import NaturalLanguage
import SwiftUI
import Synchronization
import Translation

/// Text put into another language by macOS's own translator, on this Mac.
nonisolated enum Translator {
    /// What was asked for: "this is a dog in finnish".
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

    /// "hello in finnish", "translate hello to finnish", "how do you say hello in finnish", "finnish for hello".
    static func wish(_ query: String) -> Wish? {
        let names = tongues.withLock(\.names), query = query.trimmed, lower = query.lowercased()
        guard !names.isEmpty, query.count >= 5 else { return nil }
        func clean(_ text: Substring) -> String { String(text).trimmingCharacters(in: CharacterSet(charactersIn: " \"“”«»„:")) }
        for asks in ["translate ", "how do you say ", "how do i say ", "how to say ", "say "] where lower.hasPrefix(asks) {
            let rest = query.dropFirst(asks.count), isPlain = asks == "translate "
            if let (text, to) = split(rest, at: isPlain ? [" to ", " into ", " in "] : [" in "], names) { return Wish(text: clean(text), to: to) }
            // No language said: into this Mac's.
            let text = clean(rest)
            return isPlain && text.count >= 3 ? Wish(text: text, to: own) : nil
        }
        if let (text, to) = split(query[...], at: [" in "], names) { return Wish(text: clean(text), to: to) }
        // "finnish for dog"
        if let at = lower.range(of: " for "), let to = names[String(lower[..<at.lowerBound])] {
            let text = clean(query.dropFirst(lower.distance(from: lower.startIndex, to: at.upperBound)))
            if !text.isEmpty { return Wish(text: text, to: to) }
        }
        return nil
    }

    /// The text before the last of `words` that a language follows.
    private static func split(_ text: Substring, at words: [String], _ names: [String: String]) -> (Substring, String)? {
        for word in words {
            guard let at = text.range(of: word, options: [.caseInsensitive, .backwards]), let to = names[text[at.upperBound...].lowercased().trimmed], !text[..<at.lowerBound].allSatisfy(\.isWhitespace) else { continue }
            return (text[..<at.lowerBound], to)
        }
        return nil
    }

    /// The language being typed after "in" or "to", once no other begins that way: time to wake the translator.
    static func coming(_ query: String) -> String? {
        let lower = query.lowercased()
        guard let at = [" in ", " to ", " into "].compactMap({ lower.range(of: $0, options: .backwards)?.upperBound }).max() else { return nil }
        let typed = String(lower[at...])
        guard typed.count >= 3 else { return nil }
        let found = Set(tongues.withLock { $0.names.filter { $0.key.hasPrefix(typed) }.values })
        return found.count == 1 ? found.first : nil
    }

    /// Without the country: "English", but "Chinese, Traditional".
    static func name(_ id: String) -> String {
        let language = Locale.Language(identifier: id), short = [language.languageCode?.identifier, id.contains("Han") ? language.script?.identifier : nil].compactMap(\.self).joined(separator: "-")
        return Locale.current.localizedString(forIdentifier: short) ?? id
    }
    static var own: String { Locale.preferredLanguages.first ?? "en" }
    private static func code(_ id: String) -> String { Locale.Language(identifier: id).languageCode?.identifier ?? id }

    static func known(_ wish: Wish) -> Answer? { answers.withLock { $0.all[wish] } }

    @concurrent static func answer(_ wish: Wish) async -> Answer? {
        if let known = known(wish) { return known }
        guard let from = source(of: wish.text, to: wish.to) else { return keep(.failed, wish) }
        let made = await Interpreter.shared.translate(String(wish.text.prefix(4096)), from, wish.to)
        // Something else is being typed: asked again if it comes back to this.
        return Task.isCancelled && made == .failed ? nil : keep(made, wish)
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

/// The sessions, one for each pair: the first takes seconds to wake, the next answers at once.
private actor Interpreter {
    static let shared = Interpreter()
    private var sessions: [String: TranslationSession] = [:]
    private var woken: Set<String> = []

    func translate(_ text: String, _ from: String, _ to: String) async -> Translator.Answer {
        let source = Locale.Language(identifier: from), target = Locale.Language(identifier: to)
        guard let found = await session(source, target) else { return .missing }
        // Asked one thing after another: its own requests wait for each other.
        nonisolated(unsafe) let session = found
        guard let made = try? await session.translate(text) else { sessions[source.minimalIdentifier + ">" + target.minimalIdentifier] = nil; return .failed }
        woken.insert(from + ">" + to)
        return .text(made.targetText, from: from)
    }

    func wake(_ from: String, _ to: String) async {
        guard woken.insert(from + ">" + to).inserted, let found = await session(.init(identifier: from), .init(identifier: to)) else { return }
        nonisolated(unsafe) let session = found
        _ = try? await session.translate("Hello")
    }

    private func session(_ from: Locale.Language, _ to: Locale.Language) async -> TranslationSession? {
        let key = from.minimalIdentifier + ">" + to.minimalIdentifier
        if let session = sessions[key] { return session }
        guard await LanguageAvailability(preferredStrategy: .highFidelity).status(from: from, to: to) == .installed else { return nil }
        let session = TranslationSession(installedSource: from, target: to, preferredStrategy: .highFidelity)
        sessions[key] = session
        return session
    }
}

nonisolated extension Translator {
    /// Readies the translator for the language being typed.
    static func wake(for query: String) {
        guard let to = coming(query) else { return }
        Task(priority: .userInitiated) { await Interpreter.shared.wake(Locale.Language(identifier: to).languageCode?.identifier == Locale.Language(identifier: own).languageCode?.identifier ? "es" : own, to) }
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
