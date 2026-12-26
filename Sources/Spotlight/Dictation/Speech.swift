import Accelerate
import Foundation
import Synchronization
import Transcribe

/// Speech to text on this Mac: the engine (transcribe.cpp) and the model chosen. It has a thread of its own, at the
/// front of the queue: he is waiting for it.
actor Speech {
    static let shared = Speech()
    static let rate = 16_000.0

    private let queue = DispatchSerialQueue(label: "speech", qos: .userInteractive)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var model: OpaquePointer?, session: OpaquePointer?
    private var loaded: SpeechModel?
    private var knowsWords = false, detects = false, languages: [String] = []
    private var leaving: Task<Void, Never>?
    /// What is being read isn't wanted any more.
    private nonisolated let dropped = Atomic(false)
    /// What is being read now is what he waits for: only `cancel` stops that.
    private nonisolated let isLast = Atomic(false), cancelled = Atomic(false)
    /// Whether reading can start at once.
    nonisolated let isLoaded = Atomic(false)

    @discardableResult func load() -> Bool {
        leaving?.cancel()
        guard let chosen = SpeechModel.chosen else { return false }
        if session != nil, loaded == chosen { return true }
        free()
        transcribe_log_set({ level, message, _ in
            guard level == TRANSCRIBE_LOG_LEVEL_ERROR, let message else { return }
            NSLog("speech: %@", String(cString: message))
        }, nil)
        var how = transcribe_model_load_params()
        transcribe_model_load_params_init(&how)
        guard transcribe_model_load_file(chosen.url.path, &how, &model) == TRANSCRIBE_OK, let model else { free(); return false }
        var with = transcribe_session_params()
        transcribe_session_params_init(&with)
        // The words are worked out in steps so small that more cores only wait for each other: four take 60 ms, all of them up to 1,000.
        with.n_threads = 4
        guard transcribe_session_init(model, &with, &session) == TRANSCRIBE_OK, let session else { free(); return false }
        transcribe_set_abort_callback(session, { me in me.map { Unmanaged<Speech>.fromOpaque($0).takeUnretainedValue().isUnwanted } ?? false }, Unmanaged.passUnretained(self).toOpaque())
        knowsWords = transcribe_model_supports(model, TRANSCRIBE_FEATURE_VOCABULARY)
        var can = transcribe_capabilities()
        transcribe_capabilities_init(&can)
        if transcribe_model_get_capabilities(model, &can) == TRANSCRIBE_OK {
            detects = can.supports_language_detect
            languages = (0..<Int(can.n_languages)).compactMap { can.languages?[$0].map { String(cString: $0) } }
        }
        loaded = chosen
        isLoaded.store(true, ordering: .relaxed)
        return true
    }

    /// The graphics chip's code is made once for each model and version of the app, several seconds of it: now, not at the first word.
    func warm(_ wanted: SpeechModel) -> Bool {
        guard load(), loaded == wanted else { return false }
        let key = "dictation.warmed", now = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") + " " + wanted.id
        guard Pref.store.string(forKey: key) != now else { rest(); return true }
        guard read([Float](repeating: 0, count: 32_000)[...], words: [], last: true) != nil else { return false }
        Pref.store.set(now, forKey: key)
        rest()
        return true
    }

    private nonisolated var isUnwanted: Bool { isLast.load(ordering: .relaxed) ? cancelled.load(ordering: .relaxed) : dropped.load(ordering: .relaxed) }

    /// Stops a look at what was said so far, for something that can't wait.
    nonisolated func hurry() { dropped.store(true, ordering: .relaxed) }
    /// Stops whatever is being read.
    nonisolated func cancel() { hurry(); cancelled.store(true, ordering: .relaxed) }

    /// What is said in `samples`; nil if it was stopped. `words`: names it would spell otherwise. `last`: this is the one waited for.
    func read(_ samples: ArraySlice<Float>, words: [String], last: Bool = false) -> String? {
        guard samples.count > 1600 else { return "" }
        guard load(), let session, let loaded else { return nil }
        if last { isLast.store(true, ordering: .relaxed) }
        defer { if last { isLast.store(false, ordering: .relaxed) } }
        guard !isUnwanted else { return nil }
        var how = transcribe_run_params()
        transcribe_run_params_init(&how)
        how.timestamps = TRANSCRIBE_TIMESTAMPS_NONE
        let kept = knowsWords ? words.map { strdup($0) } : []
        defer { kept.forEach { Darwin.free($0) } }
        let list = kept.map { UnsafePointer($0) }, language = loaded.hint(Pref.dictationLanguage.value, detects: detects, knows: languages).flatMap { strdup($0) }
        defer { Darwin.free(language) }
        how.language = UnsafePointer(language)
        let status = list.withUnsafeBufferPointer { list in
            if !list.isEmpty { how.vocabulary = list.baseAddress; how.n_vocabulary = Int32(list.count) }
            return samples.withUnsafeBufferPointer { transcribe_run(session, $0.baseAddress, Int32($0.count), &how) }
        }
        guard status == TRANSCRIBE_OK, let text = transcribe_full_text(session) else { return nil }
        return String(cString: text).trimmed
    }

    func begin() { dropped.store(false, ordering: .relaxed); cancelled.store(false, ordering: .relaxed) }

    /// A quarter of an hour without a word: its memory goes back.
    func rest() {
        leaving?.cancel()
        leaving = Task { guard (try? await Task.sleep(for: .seconds(1024))) != nil else { return }; self.free() }
    }

    func free() {
        if let session { transcribe_session_free(session) }
        if let model { transcribe_model_free(model) }
        (session, model, loaded) = (nil, nil, nil)
        isLoaded.store(false, ordering: .relaxed)
    }

    /// As the app quits: the engine ends the app if it is still loaded then.
    nonisolated func close() {
        cancel()
        let done = DispatchSemaphore(value: 0)
        Task.detached { await self.free(); done.signal() }
        _ = done.wait(timeout: .now() + 1)
    }
}

/// One dictation as it is read: what he said up to a pause is settled, and only what came after is read again as he goes on.
/// However long he talks, a look costs the same.
actor Reader {
    private let words: [String]
    private var settled = "", from = 0
    private var last: (end: Int, text: String)?
    private static let rate = Int(Speech.rate)

    init(words: [String]) { self.words = words }

    /// The text so far; nil if it was stopped halfway.
    func look(_ samples: [Float]) async -> String? {
        // Sixteen seconds is plenty to tell a word by; at a pause the part before it is done with.
        if samples.count - from > 16 * Self.rate, let cut = pause(samples, from + 6 * Self.rate, samples.count - 2 * Self.rate, sure: samples.count - from < 32 * Self.rate) {
            guard let part = await Speech.shared.read(samples[from..<cut], words: words) else { return nil }
            settled = Self.join(settled, part); from = cut
        }
        guard let text = await Speech.shared.read(samples[from...], words: words) else { return nil }
        let whole = Self.join(settled, text)
        last = (samples.count, whole)
        return whole
    }

    /// The text of all of it. He had stopped talking before the last look: that one has it already.
    func finish(_ samples: [Float]) async -> (text: String, wasReady: Bool) {
        if let last, last.end <= samples.count, isQuiet(samples[max(0, last.end - Self.rate / 5)...]) { return (last.text, true) }
        // Long since the last look: the part before a pause first, as ever.
        while samples.count - from > 24 * Self.rate, let cut = pause(samples, from + 8 * Self.rate, min(from + 24 * Self.rate, samples.count - Self.rate), sure: false) {
            settled = Self.join(settled, await Speech.shared.read(samples[from..<cut], words: words, last: true) ?? ""); from = cut
        }
        return (Self.join(settled, await Speech.shared.read(samples[from...], words: words, last: true) ?? last?.text ?? ""), false)
    }

    private func loudness(_ part: ArraySlice<Float>) -> Float { part.withUnsafeBufferPointer { vDSP.rootMeanSquare($0) } }

    private func isQuiet(_ part: ArraySlice<Float>) -> Bool {
        let step = Self.rate / 50
        return stride(from: part.startIndex, to: part.endIndex, by: step).allSatisfy { loudness(part[$0..<min($0 + step, part.endIndex)]) < 0.004 }
    }

    /// The middle of the quietest quarter second. `sure`: only if it is one, or he may be in the middle of a word.
    private func pause(_ samples: [Float], _ low: Int, _ high: Int, sure: Bool) -> Int? {
        let step = Self.rate / 50, wide = 12
        guard high - low > step * wide else { return nil }
        let levels = stride(from: low, to: high - step, by: step).map { loudness(samples[$0..<($0 + step)]) }
        guard levels.count > wide else { return nil }
        var best = (0, Float.infinity)
        for n in 0..<(levels.count - wide) { let most = levels[n..<(n + wide)].max()!; if most <= best.1 { best = (n, most) } }
        return sure && best.1 > 0.006 ? nil : low + (best.0 + wide / 2) * step
    }

    /// Two parts of one: the second starts with a capital only if the first ended.
    static func join(_ a: String, _ b: String) -> String {
        guard !a.isEmpty else { return b }
        guard !b.isEmpty else { return a }
        if a.last!.isUnspaced || b.first!.isUnspaced { return a + b }
        let word = b.prefix { $0.isLetter || $0 == "'" || $0 == "’" }, ended = ".?!".contains(a.last!)
        let keeps = ended || word.count < 2 || word.hasPrefix("I'") || word.hasPrefix("I’") || word.dropFirst().contains(where: \.isUppercase)
        return a + " " + (keeps ? b : b.prefix(1).lowercased() + b.dropFirst())
    }
}

nonisolated extension Character {
    /// Of a script that puts no spaces between words: Chinese, Japanese, Thai, Lao, Burmese, Khmer.
    var isUnspaced: Bool {
        switch unicodeScalars.first!.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3001...0x30FF, 0x3400...0x9FFF, 0xF900...0xFAFF, 0xFF01...0xFF60, 0x20000...0x3FFFF: true
        default: false
        }
    }
}
