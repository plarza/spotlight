import AVFoundation
import AzaSystem
import SwiftUI

/// Dictation without a microphone: files read as if they were being said. Time that would be spent talking is skipped, what is
/// spent reading is real. A line of JSON for each.
enum DictationCheck {
    static func run(_ files: [String]) {
        CLI.wait { await SpeechModels.shared.look() }
        func now() -> Double { CACurrentMediaTime() * 1000 }
        let cold = now()
        CLI.wait { _ = await Speech.shared.load() }
        print("{\"load_ms\": \(Int(now() - cold))}")
        for path in files {
            guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false), let sound = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                  (try? file.read(into: sound)) != nil, let data = sound.floatChannelData?[0] else { continue }
            let samples = Array(UnsafeBufferPointer(start: data, count: Int(sound.frameLength))), rate = Speech.rate
            var whole: [Double] = [], batch = ""
            for _ in 0..<3 { let from = now(); batch = CLI.wait { await Speech.shared.read(samples[...], words: [], last: true) } ?? ""; whole.append(now() - from) }
            // As it goes in the app: a look, then as long again or a sixth of a second, and the voice has gone on meanwhile.
            let reader = Reader(words: [])
            var heard = rate / 4, looks: [Double] = []
            while Int(heard) < samples.count {
                let part = Array(samples[..<Int(heard)]), from = now()
                _ = CLI.wait { await reader.look(part) }
                let took = now() - from
                looks.append(took); heard += (took + max(160, took)) / 1000 * rate
            }
            let from = now(), (text, ready) = CLI.wait { await reader.finish(samples) }, after = now() - from
            looks.sort(); whole.sort()
            let out: [String: Any] = ["file": (path as NSString).lastPathComponent, "seconds": Double(samples.count) / rate, "whole_ms": whole[1], "after_ms": after, "was_ready": ready, "look_ms": looks.isEmpty ? 0 : looks[looks.count / 2], "worst_look_ms": looks.last ?? 0, "text": text, "batch": batch]
            if let line = try? JSONSerialization.data(withJSONObject: out) { print(String(decoding: line, as: UTF8.self)) }
        }
    }

    /// The pill in the middle of a sentence.
    static func still(_ text: String) -> NSBitmapImageRep? {
        let microphone = Microphone(), pill = Pill(), panel = OverlayPanel { PillView(model: pill.model) }
        panel.setFrame(NSRect(origin: Unseen.origin, size: Pill.size), display: false)
        Unseen.open(panel)
        microphone.pretend((0..<32_000).map { n in let t = Float(n) / 16_000; return sin(t * 900) * abs(sin(t * 9) * sin(t * 2.3)) * 0.4 }[...])
        pill.model.microphone = microphone; pill.model.isShown = true
        for _ in 0..<2 { pill.model.words.hear(text + ".") }
        for _ in 0..<48 { RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 64)); panel.contentView?.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush() }
        defer { panel.orderOut(nil) }
        return Unseen.picture(of: panel)
    }

    /// Each model fetched, chosen, given a file to read, and deleted again, through what the launcher's buttons do.
    static func models(_ ids: [String], _ path: String) {
        guard let samples = CLI.wait({ await Transcripts.samples(URL(fileURLWithPath: path)) }) else { return }
        let store = SpeechModels.shared, before = Pref.dictationModel.value
        for id in ids {
            guard let model = SpeechModel.byID[id] else { print("no \(id)"); continue }
            let had = store[model] == .there, from = CACurrentMediaTime()
            store.fetch(model)
            CLI.wait(upTo: 100) { switch store[model] { case .there, .failed: true; default: false } }
            guard store[model] == .there else { print("FAIL \(model.name): \(store[model])"); continue }
            let came = CACurrentMediaTime() - from
            store.use(model)
            let isGood = CLI.wait { await Speech.shared.warm(model) }, at = CACurrentMediaTime()
            let text = CLI.wait { await Reader(words: []).finish(samples).text }
            print(String(format: "%@ %@: here in %.1f s, read in %.0f ms: %@", isGood && !text.isEmpty ? "ok  " : "FAIL", model.name, came, (CACurrentMediaTime() - at) * 1000, text))
            if !had { store.delete(model); if model.isThere { print("FAIL still there") } }
        }
        Pref.dictationModel.value = before
    }

    /// The pill, off every display, while a recording is said to it at the speed it was said: `<folder>/000.png`…, and the words
    /// as they were each time they changed.
    static func film(_ path: String, into folder: URL, dark: Bool) {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false), let sound = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: sound)) != nil, let data = sound.floatChannelData?[0] else { return }
        let samples = Array(UnsafeBufferPointer(start: data, count: Int(sound.frameLength))), microphone = Microphone(), pill = Pill(), reader = Reader(words: [])
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        CLI.wait { await SpeechModels.shared.look(); _ = await Speech.shared.load(); _ = await Speech.shared.read(samples[..<min(samples.count, 32_000)], words: []) }
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let panel = OverlayPanel { PillView(model: pill.model) }
        panel.setFrame(NSRect(origin: Unseen.origin, size: Pill.size), display: false)
        Unseen.open(panel)
        pill.model.microphone = microphone
        var isOver = false, given = 0, times = "", n = 0
        let from = CACurrentMediaTime()
        var last = from
        let following = Task { await Dictation.follow(microphone, reader, isOver: { isOver }) { pill.model.words.hear($0); print(String(format: "%.2f\t%@\t%@", CACurrentMediaTime() - from, $0, pill.model.words.shown.map(\.text).joined(separator: " "))) } }
        move(.touch) { pill.model.isShown = true }
        while given < samples.count {
            let now = min(samples.count, Int((CACurrentMediaTime() - from) * Speech.rate))
            // In parts of a hundredth of a second, as a microphone gives it.
            while given + 160 <= now { microphone.pretend(samples[given..<given + 160]); given += 160 }
            if now == samples.count { break }
            RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 64))
            panel.contentView?.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
            guard let picture = Unseen.picture(of: panel) else { continue }
            let at = CACurrentMediaTime()
            times += String(format: "file '%03d.png'\nduration %.4f\n", n, at - last); last = at
            try? picture.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(String(format: "%03d.png", n))); n += 1
        }
        isOver = true; following.cancel()
        // Let go: being read, then as if there had been nothing.
        func shoot(_ name: String) {
            for _ in 0..<32 { RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 64)); panel.contentView?.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush() }
            try? Unseen.picture(of: panel)?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        pill.work(); shoot("end-1"); pill.model.words = SpokenWords(); shoot("end-2"); pill.say("No speech detected"); shoot("end-3")
        try? times.write(to: folder.appendingPathComponent("times.txt"), atomically: true, encoding: .utf8)
        panel.orderOut(nil)
    }
}
