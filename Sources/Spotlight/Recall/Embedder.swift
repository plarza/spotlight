import Foundation
import Llama

/// Where a text lies in meaning: 256 numbers, near those of texts about the same thing. Google's EmbeddingGemma, run by
/// llama.cpp on the graphics chip. One answers what is typed; the other reads, many texts at once, so a search never waits for it.
actor Embedder {
    static let shared = Embedder(for: "asking"), reader = Embedder(for: "reading")
    static let width = 256
    static let model = SpeechModel(id: "embeddinggemma-300m", name: "EmbeddingGemma 300M", about: "Finds things by what they mean", maker: "Google", repository: "ggml-org/embeddinggemma-300M-GGUF", revision: "0f741b5a6585bd53aeb15cd1372c56f2a0f65e12",
                                   file: "embeddinggemma-300M-Q8_0.gguf", size: 333_590_944, sha256: "b5ce9d77a3fc4b3b39ccb5643c36777911cc4eb46a66962eadfa3f5f60490d63", parameters: "300M", languages: ["en"], errors: [:], speed: nil, isRecommended: false)

    private let queue: DispatchSerialQueue
    private init(for what: String) { queue = DispatchSerialQueue(label: "meaning." + what, qos: what == "asking" ? .userInteractive : .userInitiated) }
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var model: OpaquePointer?, context: OpaquePointer?
    private var leaving: Task<Void, Never>?
    private static let most: Int32 = 2048, side = 64

    /// What was searched for lately: typed on and back again, it is known.
    private var asked: [String: [Int8]] = [:]

    func load() -> Bool {
        leaving?.cancel()
        if context != nil { return true }
        guard Self.model.isThere else { return false }
        llama_log_set({ level, text, _ in if level == GGML_LOG_LEVEL_ERROR, let text { NSLog("meaning: %@", String(cString: text)) } }, nil)
        var how = llama_model_default_params()
        how.n_gpu_layers = 99
        model = llama_model_load_from_file(Self.model.url.path, how)
        guard let model else { return false }
        var with = llama_context_default_params()
        (with.n_ctx, with.n_batch, with.n_ubatch) = (UInt32(Self.most), UInt32(Self.most), UInt32(Self.most))
        (with.n_seq_max, with.kv_unified) = (UInt32(Self.side), true)
        (with.embeddings, with.n_threads, with.n_threads_batch, with.no_perf) = (true, 2, 2, true)
        context = llama_init_from_model(model, with)
        if context == nil { free(); return false }
        return true
    }

    /// Its memory goes back after a minute without a question.
    func rest() {
        leaving?.cancel()
        leaving = Task { guard (try? await Task.sleep(for: .seconds(64))) != nil else { return }; self.free() }
    }

    func free() {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        (context, model) = (nil, nil)
    }

    func query(_ text: String) -> [Int8]? {
        let text = text.trimmed
        if let known = asked[text] { rest(); return known }
        defer { rest() }
        guard load(), let made = place([tokens("task: search result | query: " + text)])?.first ?? nil else { return nil }
        if asked.count > 256 { asked.removeAll() }
        asked[text] = made
        return made
    }

    /// Where each lies, by no more than its first `most` tokens, as many at a time as fit; `turn` is waited for before each lot and says how many tokens it may have; none ends it.
    func things(_ all: [(title: String?, text: String)], most: Int = 512, turn: @Sendable (Duration) async -> Int) async -> [[Int8]?]? {
        defer { rest() }
        guard load() else { return nil }
        let tokens = all.map { tokens("title: \($0.title?.trimmed.nonEmpty ?? "none") | text: " + $0.text, most) }
        var out: [[Int8]?] = [], took = Duration.zero
        while out.count < all.count {
            let room = min(Self.most, Int32(await turn(took)))
            guard room > 0, load() else { return nil }
            var lot = 0, count = 0
            while out.count + lot < all.count, lot < Self.side, lot == 0 || count + tokens[out.count + lot].count <= room { count += tokens[out.count + lot].count; lot += 1 }
            let from = ContinuousClock.now
            guard let made = place(Array(tokens[out.count..<(out.count + lot)])) else { return nil }
            out += made; took = ContinuousClock.now - from
        }
        return out
    }

    private func tokens(_ text: String, _ most: Int = 512) -> [llama_token] {
        guard let model else { return [] }
        let bytes = Array(text.utf8CString.dropLast())
        var tokens = [llama_token](repeating: 0, count: bytes.count + 8)
        let count = llama_tokenize(llama_model_get_vocab(model), bytes, Int32(bytes.count), &tokens, Int32(tokens.count), true, true)
        guard count > 0 else { return [] }
        // Cut short it still ends as a text does.
        return count <= most ? Array(tokens[..<Int(count)]) : Array(tokens[..<(most - 1)]) + [tokens[Int(count) - 1]]
    }

    private func place(_ texts: [[llama_token]]) -> [[Int8]?]? {
        let count = texts.reduce(0) { $0 + $1.count }
        guard load(), let model, let context else { return nil }
        guard count > 0 else { return texts.map { _ in nil } }
        if let memory = llama_get_memory(context) { llama_memory_clear(memory, true) }
        var batch = llama_batch_init(Int32(count), 0, 1), n = 0
        defer { llama_batch_free(batch) }
        for (which, text) in texts.enumerated() { for (at, token) in text.enumerated() {
            batch.token[n] = token; batch.pos[n] = Int32(at); batch.n_seq_id[n] = 1; batch.seq_id[n]![0] = Int32(which); batch.logits[n] = 1; n += 1
        } }
        batch.n_tokens = Int32(count)
        let isEncoder = llama_model_has_encoder(model) && !llama_model_has_decoder(model)
        guard (isEncoder ? llama_encode(context, batch) : llama_decode(context, batch)) == 0 else { return nil }
        return texts.indices.map { which in
            guard !texts[which].isEmpty, let found = llama_get_embeddings_seq(context, Int32(which)) else { return nil }
            // The first 256 of its 768 say nearly all of it.
            let part = UnsafeBufferPointer(start: found, count: Self.width), length = part.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return length > 0 ? part.map { Int8(max(-127, min(127, ($0 / length * 256).rounded()))) } : nil
        }
    }

    nonisolated func close() {
        let done = DispatchSemaphore(value: 0)
        Task.detached { await self.free(); done.signal() }
        _ = done.wait(timeout: .now() + 1)
        if self === Self.shared { Self.reader.close() }
    }
}
