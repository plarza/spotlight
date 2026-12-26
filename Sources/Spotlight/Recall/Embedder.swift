import Foundation
import ImageIO
import Llama

/// Where a text or a picture lies in meaning: 256 numbers, near those of what is about the same thing, whichever it is.
/// Google's EmbeddingGemma 2, run by llama.cpp on the graphics chip. One answers what is typed; the other reads, many texts at once, so a search never waits for it.
actor Embedder {
    static let shared = Embedder(for: "asking"), reader = Embedder(for: "reading")
    static let width = 256
    static let model = part("embeddinggemma-2", "EmbeddingGemma 2", "embeddinggemma-2-Q8_0.gguf", 309_855_456, "2188ac1deca4b77dffefd603c2776a9d76d9d74ec01841392982ebb840b09135")
    /// Its half that sees. Words are found without it, pictures aren't.
    static let sight = part("embeddinggemma-2-sight", "EmbeddingGemma 2 for pictures", "mmproj-embeddinggemma-2-Q8_0.gguf", 554_821_056, "0531309472a6bc6f4b146c3736eee7795ec9db1903c25490d3c937490cef6dd8")
    private static func part(_ id: String, _ name: String, _ file: String, _ size: Int64, _ sum: String) -> SpeechModel {
        SpeechModel(id: id, name: name, about: "Finds things by what they mean", maker: "Google", repository: "ggml-org/embeddinggemma-2-GGUF", revision: "6ea3e3a309d12a4779cfda98b8c19800d2d5da71",
                    file: file, size: size, sha256: sum, parameters: "740M", languages: ["en"], errors: [:], speed: nil, isRecommended: false)
    }
    /// The model before this one, which only read words.
    static let old = "embeddinggemma-300M-Q8_0.gguf"

    private let queue: DispatchSerialQueue
    private init(for what: String) { queue = DispatchSerialQueue(label: "meaning." + what, qos: what == "asking" ? .userInteractive : .userInitiated) }
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    private var model: OpaquePointer?, context: OpaquePointer?, eyes: OpaquePointer?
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
        if let eyes { mtmd_free(eyes) }
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        (eyes, context, model) = (nil, nil, nil)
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
            return Self.short(found)
        }
    }
    /// The first 256 of its 768 numbers say nearly all of it.
    private static func short(_ found: UnsafePointer<Float>) -> [Int8]? {
        let part = UnsafeBufferPointer(start: found, count: width), length = part.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? part.map { Int8(max(-127, min(127, ($0 / length * 256).rounded()))) } : nil
    }

    // MARK: Pictures

    /// Where each picture lies, as things do. One at a time: read together, llama.cpp gives some of them another's place.
    func looks(_ all: [Sight], turn: @Sendable (Duration) async -> Int) async -> [[Int8]?]? {
        defer { rest() }
        var out: [[Int8]?] = [], took = Duration.zero
        for one in all {
            guard await turn(took) > 0, load(), open() else { return nil }
            let from = ContinuousClock.now
            out.append(look(one)); took = ContinuousClock.now - from
        }
        return out
    }

    private func open() -> Bool {
        if eyes != nil { return true }
        guard Self.sight.isThere, let model else { return false }
        mtmd_log_set({ level, text, _ in if level == GGML_LOG_LEVEL_ERROR, let text { NSLog("sight: %@", String(cString: text)) } }, nil)
        var how = mtmd_context_params_default()
        // A picture comes at the size it is to be read at: nothing is done to it here.
        (how.use_gpu, how.warmup, how.print_timings, how.n_threads, how.image_min_tokens, how.image_max_tokens) = (true, false, false, 2, 1, Int32(Sight.most))
        eyes = mtmd_init_from_file(Self.sight.url.path, model, how)
        return eyes != nil
    }

    private func look(_ sight: Sight) -> [Int8]? {
        guard let eyes, let context, let model, let picture = sight.pixels.withUnsafeBufferPointer({ mtmd_bitmap_init(UInt32(sight.width), UInt32(sight.height), $0.baseAddress) }) else { return nil }
        defer { mtmd_bitmap_free(picture) }
        guard let pieces = mtmd_input_chunks_init(), let batch = llama_batch_ext_init(context) else { return nil }
        defer { mtmd_input_chunks_free(pieces); llama_batch_ext_free(batch) }
        // The picture and nothing beside it: what it shows is all there is to say.
        let marker = String(cString: mtmd_default_marker())
        let isCut = marker.withCString { text in
            var input = mtmd_input_text(text: text, text_len: strlen(text), add_special: true, parse_special: true)
            var one: OpaquePointer? = picture
            return mtmd_tokenize(eyes, pieces, &input, &one, 1) == 0
        }
        guard isCut else { return nil }
        var at: llama_pos = 0
        func add(_ index: Int32) -> Bool {
            guard index >= 0, llama_batch_ext_set_pos(batch, index, &at) else { return false }
            at += 1
            return llama_batch_ext_set_output_embd(batch, index, true)
        }
        let width = Int(llama_model_n_embd_inp(model))
        for n in 0..<mtmd_input_chunks_size(pieces) {
            guard let piece = mtmd_input_chunks_get(pieces, n) else { return nil }
            if mtmd_input_chunk_get_type(piece) == MTMD_INPUT_CHUNK_TYPE_TEXT {
                var count = 0
                guard let tokens = mtmd_input_chunk_get_tokens_text(piece, &count) else { continue }
                for t in 0..<count { guard add(llama_batch_ext_add_token(batch, 0, tokens[t])) else { return nil } }
            } else {
                guard mtmd_encode_chunk(eyes, piece) == 0, let seen = mtmd_get_output_embd(eyes) else { return nil }
                for t in 0..<mtmd_input_chunk_get_n_tokens(piece) { guard add(llama_batch_ext_add_embd(batch, 0, llama_embd(data: seen + t * width, n_rows: 1, n_embd: width))) else { return nil } }
            }
        }
        if let memory = llama_get_memory(context) { llama_memory_clear(memory, true) }
        guard llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) == 0, let found = llama_get_embeddings_seq(context, 0) else { return nil }
        return Self.short(found)
    }

    nonisolated func close() {
        let done = DispatchSemaphore(value: 0)
        Task.detached { await self.free(); done.signal() }
        _ = done.wait(timeout: .now() + 1)
        if self === Self.shared { Self.reader.close() }
    }
}

/// A picture as the model takes it: its own shape, near enough, in squares of 48 pixels a side, each read as one piece.
nonisolated struct Sight: Sendable {
    let width: Int, height: Int, pixels: [UInt8]
    /// How many squares at most. Of a thousand photographs four times as many find hardly one more, and take ten times as long.
    static let most = 64, side = 48

    static func size(_ width: Int, _ height: Int, in most: Int) -> (width: Int, height: Int) {
        let (w, h) = (Double(max(1, width)), Double(max(1, height))), fit = (Double(most * side * side) / (w * h)).squareRoot()
        var across = min(most, max(1, Int(w * fit / Double(side)))), down = min(most, max(1, Int(h * fit / Double(side))))
        // Of a very long one, a side was made whole: the other gives way.
        if across * down > most { if across > down { across = most / down } else { down = most / across } }
        return (across * side, down * side)
    }

    /// An icon says nothing: none.
    static func open(_ url: URL, in most: Int) -> Sight? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let wide = about[kCGImagePropertyPixelWidth] as? Int, let high = about[kCGImagePropertyPixelHeight] as? Int, min(wide, high) >= 64 else { return nil }
        let isTurned = (about[kCGImagePropertyOrientation] as? Int ?? 1) > 4, (width, height) = size(isTurned ? high : wide, isTurned ? wide : high, in: most)
        // Opened at a half, a quarter or an eighth of its size where that is still enough, which is much quicker.
        let much = max(wide, high) / max(1, max(width, height) * 2), part = much >= 8 ? 8 : much >= 4 ? 4 : much >= 2 ? 2 : 1
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceSubsampleFactor: part,
                                                                         kCGImageSourceThumbnailMaxPixelSize: max(width, height) * 2, kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // What is clear in it is seen on white, as on a page.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return Sight(width: width, height: height, pixels: [UInt8](unsafeUninitializedCapacity: width * height * 3) { out, count in
            for n in 0..<(width * height) { (out[n * 3], out[n * 3 + 1], out[n * 3 + 2]) = (data[n * 4], data[n * 4 + 1], data[n * 4 + 2]) }
            count = width * height * 3
        })
    }
}
