import Foundation
import Transcribe

/// Speech to text on this Mac: the engine (transcribe.cpp) and the model it reads, Parakeet. Loaded while the key is held for
/// the first time, let go a while after the last.
actor Speech {
    static let shared = Speech()
    static let rate = 16_000.0

    private var model: OpaquePointer?, session: OpaquePointer?
    private var knowsWords = false
    private var leaving: Task<Void, Never>?

    /// Its file, wherever it was found first.
    nonisolated static let name = "parakeet-unified-en-0.6b-Q8_0.gguf"
    nonisolated static var file: URL { Store.folder("Models").appendingPathComponent(name) }
    nonisolated static var isThere: Bool { ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0) > 1 << 29 }

    /// Ready to read: a tenth of a second, and nothing if it is already.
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
        guard transcribe_session_init(model, &with, &session) == TRANSCRIBE_OK else { free(); return false }
        knowsWords = transcribe_model_supports(model, TRANSCRIBE_FEATURE_VOCABULARY)
        return true
    }

    /// What is said in `samples`, 16,000 a second. `words`: names it would spell otherwise.
    func read(_ samples: [Float], words: [String]) -> String? {
        guard samples.count > 1600, load(), let session else { return nil }
        var how = transcribe_run_params()
        transcribe_run_params_init(&how)
        how.timestamps = TRANSCRIBE_TIMESTAMPS_NONE
        let kept = knowsWords ? words.map { strdup($0) } : []
        defer { kept.forEach { Darwin.free($0) } }
        let list = kept.map { UnsafePointer($0) }
        let status = list.withUnsafeBufferPointer { list in
            if !list.isEmpty { how.vocabulary = list.baseAddress; how.n_vocabulary = Int32(list.count) }
            return transcribe_run(session, samples, Int32(samples.count), &how)
        }
        guard status == TRANSCRIBE_OK, let text = transcribe_full_text(session) else { return nil }
        return String(cString: text).trimmed
    }

    /// Four minutes without a word: its memory goes back.
    func rest() {
        leaving?.cancel()
        leaving = Task { guard (try? await Task.sleep(for: .seconds(256))) != nil else { return }; self.free() }
    }

    func free() {
        if let session { transcribe_session_free(session) }
        if let model { transcribe_model_free(model) }
        (session, model) = (nil, nil)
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
        case .missing: "Not here yet"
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
                guard (answer as? HTTPURLResponse)?.statusCode == 200 else { state = .failed("Couldn’t be fetched"); return }
                try? FileManager.default.removeItem(at: Speech.file)
                try FileManager.default.moveItem(at: file, to: Speech.file)
                state = Speech.isThere ? .there : .failed("Couldn’t be fetched")
                if Pref.dictation.value { Dictation.shared.start() }
            } catch { state = .failed("Couldn’t be fetched") }
        }
    }

    private nonisolated final class Watch: NSObject, URLSessionTaskDelegate, Sendable {
        let told: @Sendable (Double) -> Void
        private nonisolated(unsafe) var watching: NSKeyValueObservation?
        init(told: @escaping @Sendable (Double) -> Void) { self.told = told }
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { watching = task.progress.observe(\.fractionCompleted) { [told] progress, _ in told(progress.fractionCompleted) } }
    }
}
