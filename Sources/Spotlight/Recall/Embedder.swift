import Foundation
import Llama

/// Where a text lies in meaning: 256 numbers, near those of texts about the same thing. Google's EmbeddingGemma, run by
/// llama.cpp on the graphics chip, a hundredth of a second a text.
actor Embedder {
    static let shared = Embedder()
    static let width = 256
    static let model = SpeechModel(id: "embeddinggemma-300m", name: "EmbeddingGemma 300M", about: "Finds things by what they mean", maker: "Google", repository: "ggml-org/embeddinggemma-300M-GGUF", revision: "0f741b5a6585bd53aeb15cd1372c56f2a0f65e12",
                                   file: "embeddinggemma-300M-Q8_0.gguf", size: 333_590_944, sha256: "b5ce9d77a3fc4b3b39ccb5643c36777911cc4eb46a66962eadfa3f5f60490d63", parameters: "300M", languages: ["en"], errors: [:], speed: nil, isRecommended: false)

    private let queue = DispatchSerialQueue(label: "meaning", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var model: OpaquePointer?, context: OpaquePointer?
    private var leaving: Task<Void, Never>?
    private static let most: Int32 = 2048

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
        guard let made = place("task: search result | query: " + text) else { return nil }
        if asked.count > 256 { asked.removeAll() }
        asked[text] = made
        return made
    }

    func thing(_ text: String, title: String?) -> [Int8]? {
        defer { rest() }
        return place("title: \(title?.trimmed.nonEmpty ?? "none") | text: " + text)
    }

    private func place(_ text: String) -> [Int8]? {
        guard load(), let model, let context else { return nil }
        let bytes = Array(text.utf8CString.dropLast())
        var tokens = [llama_token](repeating: 0, count: bytes.count + 8)
        var count = llama_tokenize(llama_model_get_vocab(model), bytes, Int32(bytes.count), &tokens, Int32(tokens.count), true, true)
        guard count > 0 else { return nil }
        count = min(count, Self.most)
        if let memory = llama_get_memory(context) { llama_memory_clear(memory, true) }
        var batch = llama_batch_init(count, 0, 1)
        defer { llama_batch_free(batch) }
        for n in 0..<Int(count) { batch.token[n] = tokens[n]; batch.pos[n] = Int32(n); batch.n_seq_id[n] = 1; batch.seq_id[n]![0] = 0; batch.logits[n] = 1 }
        batch.n_tokens = count
        let isEncoder = llama_model_has_encoder(model) && !llama_model_has_decoder(model)
        guard (isEncoder ? llama_encode(context, batch) : llama_decode(context, batch)) == 0, let found = llama_get_embeddings_seq(context, 0) else { return nil }
        // The first 256 of its 768 say nearly all of it.
        let part = UnsafeBufferPointer(start: found, count: Self.width), length = part.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? part.map { Int8(max(-127, min(127, ($0 / length * 256).rounded()))) } : nil
    }

    nonisolated func close() {
        let done = DispatchSemaphore(value: 0)
        Task.detached { await self.free(); done.signal() }
        _ = done.wait(timeout: .now() + 1)
    }
}
