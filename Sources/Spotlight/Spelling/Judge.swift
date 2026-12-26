import Accelerate
import Foundation
import Llama

/// Says which of a few ways of writing something is likeliest where it stands. A small language model: it never writes, it only
/// weighs what it's shown, so nothing can come out of it that wasn't put in.
actor Judge {
    static let shared = Judge()
    static let model = SpeechModel(id: "smollm2-360m", name: "SmolLM2 360M", about: "Tells which word fits", maker: "Hugging Face", repository: "QuantFactory/SmolLM2-360M-GGUF", revision: "38cd16bc62ab1b1f0d320be8b518ac2fd80faa88",
                                   file: "SmolLM2-360M.Q8_0.gguf", size: 386_404_352, sha256: "0a325a47c807debd1cb9c3f5c7f4c8d7a7689f3199cb56cee1104e3a39df1753", parameters: "360M", languages: ["en"], errors: [:], speed: nil, isRecommended: false)

    private let queue = DispatchSerialQueue(label: "judge", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var model: OpaquePointer?, context: OpaquePointer?, words: Int32 = 0
    private var leaving: Task<Void, Never>?
    private static let most = 64, room: Int32 = 2048
    /// For a check: another model.
    private static var file: URL { ProcessInfo.processInfo.environment["JUDGE"].map { URL(fileURLWithPath: $0) } ?? model.url }

    func load() -> Bool {
        leaving?.cancel()
        if context != nil { return true }
        guard FileManager.default.fileExists(atPath: Self.file.path) else { return false }
        llama_log_set({ level, text, _ in if level == GGML_LOG_LEVEL_ERROR, let text { NSLog("judge: %@", String(cString: text)) } }, nil)
        var how = llama_model_default_params()
        how.n_gpu_layers = 99
        model = llama_model_load_from_file(Self.file.path, how)
        guard let model else { return false }
        var with = llama_context_default_params()
        (with.n_ctx, with.n_batch, with.n_ubatch, with.n_seq_max) = (UInt32(Self.room), UInt32(Self.room), UInt32(Self.room), UInt32(Self.most + 1))
        (with.n_threads, with.n_threads_batch, with.no_perf, with.kv_unified) = (2, 2, true, true)
        context = llama_init_from_model(model, with)
        words = llama_vocab_n_tokens(llama_model_get_vocab(model))
        if context == nil { free(); return false }
        return true
    }
    func rest() { leaving?.cancel(); leaving = Task { guard (try? await Task.sleep(for: .seconds(256))) != nil else { return }; self.free() } }
    func free() { if let context { llama_free(context) }; if let model { llama_model_free(model) }; (context, model) = (nil, nil) }
    nonisolated func close() { let done = DispatchSemaphore(value: 0); Task.detached { await self.free(); done.signal() }; _ = done.wait(timeout: .now() + 1) }

    private func tokens(_ text: String, start: Bool) -> [llama_token] {
        guard let model else { return [] }
        let bytes = Array(text.utf8CString.dropLast())
        var out = [llama_token](repeating: 0, count: bytes.count + 8)
        let count = llama_tokenize(llama_model_get_vocab(model), bytes, Int32(bytes.count), &out, Int32(out.count), start, false)
        return count > 0 ? Array(out[..<Int(count)]) : []
    }

    /// How likely each way of going on is after `before`, as logarithms: only the differences between them say anything.
    func weigh(_ before: String, _ ways: [String]) -> [Double]? {
        guard load(), let context, let memory = llama_get_memory(context), !ways.isEmpty else { return nil }
        defer { rest() }
        var first = tokens(before, start: true)
        if first.isEmpty { first = [llama_vocab_bos(llama_model_get_vocab(model))] }
        first = first.suffix(256)
        let each = ways.map { tokens($0, start: false) }
        guard each.allSatisfy({ !$0.isEmpty }) else { return nil }
        var out = [Double](repeating: 0, count: ways.count), from = 0
        while from < ways.count {
            // As many at a time as there is room for.
            var to = from, count = first.count
            while to < ways.count, to - from < Self.most, count + each[to].count <= Int(Self.room) { count += each[to].count; to += 1 }
            guard to > from else { return nil }
            llama_memory_clear(memory, true)
            var batch = llama_batch_init(Int32(count), 0, Int32(to - from))
            defer { llama_batch_free(batch) }
            var n = 0
            // The beginning is read once, for all of them.
            for (at, token) in first.enumerated() {
                batch.token[n] = token; batch.pos[n] = Int32(at); batch.n_seq_id[n] = Int32(to - from)
                for s in 0..<(to - from) { batch.seq_id[n]![s] = Int32(s) }
                batch.logits[n] = at == first.count - 1 ? 1 : 0; n += 1
            }
            var rows: [[Int32]] = []
            for s in 0..<(to - from) {
                var mine = [Int32(first.count - 1)]
                for (at, token) in each[from + s].enumerated() {
                    batch.token[n] = token; batch.pos[n] = Int32(first.count + at); batch.n_seq_id[n] = 1; batch.seq_id[n]![0] = Int32(s)
                    // What comes after the last isn't asked.
                    batch.logits[n] = at < each[from + s].count - 1 ? 1 : 0
                    mine.append(Int32(n)); n += 1
                }
                rows.append(mine)
            }
            batch.n_tokens = Int32(n)
            guard llama_decode(context, batch) == 0 else { return nil }
            var wholes: [Int32: Float] = [:], buffer = [Float](repeating: 0, count: Int(words))
            for s in 0..<(to - from) {
                for (at, token) in each[from + s].enumerated() {
                    guard let row = llama_get_logits_ith(context, rows[s][at]) else { return nil }
                    let whole = wholes[rows[s][at]] ?? {
                        var top: Float = 0, count = words, sum: Float = 0
                        vDSP_maxv(row, 1, &top, vDSP_Length(words))
                        var down = -top
                        vDSP_vsadd(row, 1, &down, &buffer, 1, vDSP_Length(words))
                        vvexpf(&buffer, buffer, &count)
                        vDSP_sve(buffer, 1, &sum, vDSP_Length(words))
                        let whole = top + log(sum)
                        wholes[rows[s][at]] = whole
                        return whole
                    }()
                    out[from + s] += Double(row[Int(token)] - whole)
                }
            }
            from = to
        }
        return out
    }
}
