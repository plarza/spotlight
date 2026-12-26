import Accelerate
import Foundation
import Synchronization
import Transcribe

/// Speech to text on this Mac: the engine (transcribe.cpp) and the model it reads, Parakeet. It has a thread of its own, at the
/// front of the queue: he is waiting for it.
actor Speech {
    static let shared = Speech()
    static let rate = 16_000.0

    private let queue = DispatchSerialQueue(label: "speech", qos: .userInteractive)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var model: OpaquePointer?, session: OpaquePointer?
    private var knowsWords = false
    private var leaving: Task<Void, Never>?
    /// What is being read isn't wanted any more.
    private nonisolated let dropped = Atomic(false)

    nonisolated static let name = "parakeet-unified-en-0.6b-Q8_0.gguf"
    nonisolated static var file: URL { Store.folder("Models").appendingPathComponent(name) }
    nonisolated static var isThere: Bool { ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) > 1 << 29 }

    @discardableResult func load() -> Bool {
        leaving?.cancel()
        if session != nil { return true }
        transcribe_log_set({ level, message, _ in
            guard level == TRANSCRIBE_LOG_LEVEL_ERROR, let message else { return }
            NSLog("speech: %@", String(cString: message))
        }, nil)
        var how = transcribe_model_load_params()
        transcribe_model_load_params_init(&how)
        guard transcribe_model_load_file(Self.file.path, &how, &model) == TRANSCRIBE_OK, let model else { free(); return false }
        var with = transcribe_session_params()
        transcribe_session_params_init(&with)
        // The words are worked out in steps so small that more cores only wait for each other: four take 60 ms, all of them up to 1,000.
        with.n_threads = 4
        guard transcribe_session_init(model, &with, &session) == TRANSCRIBE_OK, let session else { free(); return false }
        transcribe_set_abort_callback(session, { me in me.map { Unmanaged<Speech>.fromOpaque($0).takeUnretainedValue().dropped.load(ordering: .relaxed) } ?? false }, Unmanaged.passUnretained(self).toOpaque())
        knowsWords = transcribe_model_supports(model, TRANSCRIBE_FEATURE_VOCABULARY)
        return true
    }

    /// Stops what is being read, for something that can't wait.
    nonisolated func hurry() { dropped.store(true, ordering: .relaxed) }

    /// What is said in `samples`; nil if it was stopped. `words`: names it would spell otherwise. `last`: this is the one waited for.
    func read(_ samples: ArraySlice<Float>, words: [String], last: Bool = false) -> String? {
        if last { dropped.store(false, ordering: .relaxed) }
        guard samples.count > 1600 else { return "" }
        guard load(), let session else { return nil }
        var how = transcribe_run_params()
        transcribe_run_params_init(&how)
        how.timestamps = TRANSCRIBE_TIMESTAMPS_NONE
        let kept = knowsWords ? words.map { strdup($0) } : []
        defer { kept.forEach { Darwin.free($0) } }
        let list = kept.map { UnsafePointer($0) }
        let status = list.withUnsafeBufferPointer { list in
            if !list.isEmpty { how.vocabulary = list.baseAddress; how.n_vocabulary = Int32(list.count) }
            return samples.withUnsafeBufferPointer { transcribe_run(session, $0.baseAddress, Int32($0.count), &how) }
        }
        guard status == TRANSCRIBE_OK, let text = transcribe_full_text(session) else { return nil }
        return String(cString: text).trimmed
    }

    func begin() { dropped.store(false, ordering: .relaxed) }

    /// A quarter of an hour without a word: its memory goes back.
    func rest() {
        leaving?.cancel()
        leaving = Task { guard (try? await Task.sleep(for: .seconds(1024))) != nil else { return }; self.free() }
    }

    func free() {
        if let session { transcribe_session_free(session) }
        if let model { transcribe_model_free(model) }
        (session, model) = (nil, nil)
    }

    /// As the app quits: the engine ends the app if it is still loaded then.
    nonisolated func close() {
        hurry()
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
        let word = b.prefix { $0.isLetter || $0 == "'" || $0 == "’" }, ended = ".?!".contains(a.last!)
        let keeps = ended || word.count < 2 || word.hasPrefix("I'") || word.hasPrefix("I’") || word.dropFirst().contains(where: \.isUppercase)
        return a + " " + (keeps ? b : b.prefix(1).lowercased() + b.dropFirst())
    }
}

/// The model's file: found on this Mac, or fetched once.
@Observable final class SpeechModel {
    static let shared = SpeechModel()
    enum State: Equatable { case missing, coming(Double), there, failed(String) }
    private(set) var state: State = Speech.isThere ? .there : .missing
    @ObservationIgnored private var download: Task<Void, Never>?

    private nonisolated static let source = URL(string: "https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf/resolve/main/" + Speech.name)!

    var words: String {
        switch state {
        case .missing: "Download"
        case .coming(let done): done.formatted(.percent.precision(.fractionLength(0)))
        case .there: "Ready"
        case .failed(let why): why
        }
    }

    /// Another app may have brought it: that one is used, in no more room, since the disk keeps one copy.
    func look() async {
        guard state == .missing, await Self.adopt() else { return }
        state = .there
    }

    @concurrent private nonisolated static func adopt() async -> Bool {
        let files = FileManager.default, cache = URL(fileURLWithPath: "~/.cache/huggingface/hub/models--handy-computer--parakeet-unified-en-0.6b-gguf/snapshots".expandingTilde)
        for folder in (try? files.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil)) ?? [] {
            let found = folder.appendingPathComponent(Speech.name).resolvingSymlinksInPath()
            if files.fileExists(atPath: found.path), (try? files.copyItem(at: found, to: Speech.file)) != nil { return Speech.isThere }
        }
        return Speech.isThere
    }

    func fetch() {
        guard download == nil, state != .there else { return }
        state = .coming(0)
        download = Task {
            defer { download = nil }
            do {
                let watch = Watch { [weak self] done in Task { @MainActor in if case .coming(let now) = self?.state, done > now + 0.0078125 { self?.state = .coming(done) } } }
                let (file, answer) = try await URLSession.shared.download(from: Self.source, delegate: watch)
                guard (answer as? HTTPURLResponse)?.statusCode == 200 else { state = .failed("Download failed"); return }
                try? FileManager.default.removeItem(at: Speech.file)
                try FileManager.default.moveItem(at: file, to: Speech.file)
                state = Speech.isThere ? .there : .failed("Download failed")
                if Pref.dictation.value { Dictation.shared.start() }
            } catch { state = .failed("Download failed") }
        }
    }

    private nonisolated final class Watch: NSObject, URLSessionTaskDelegate, Sendable {
        let told: @Sendable (Double) -> Void
        private nonisolated(unsafe) var watching: NSKeyValueObservation?
        init(told: @escaping @Sendable (Double) -> Void) { self.told = told }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { watching = task.progress.observe(\.fractionCompleted) { [told] progress, _ in told(progress.fractionCompleted) } }
    }
}
