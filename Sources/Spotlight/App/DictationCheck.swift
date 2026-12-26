import AVFoundation
import AzaSystem
import SwiftUI

/// Dictation without a microphone: files read as if they were being said. Time that would be spent talking is skipped, what is
/// spent reading is real. A line of JSON for each.
enum DictationCheck {
    static func run(_ files: [String]) {
        CLI.wait { await SpeechModel.shared.look() }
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

    /// The pill, off every display, while a recording is said to it at the speed it was said: `<folder>/000.png`…, and the words
    /// as they were each time they changed.
    static func film(_ path: String, into folder: URL, dark: Bool) {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false), let sound = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: sound)) != nil, let data = sound.floatChannelData?[0] else { return }
        let samples = Array(UnsafeBufferPointer(start: data, count: Int(sound.frameLength))), microphone = Microphone(), pill = Pill(), reader = Reader(words: [])
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        CLI.wait { await SpeechModel.shared.look(); _ = await Speech.shared.load(); _ = await Speech.shared.read(samples[..<min(samples.count, 32_000)], words: []) }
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
        try? times.write(to: folder.appendingPathComponent("times.txt"), atomically: true, encoding: .utf8)
        panel.orderOut(nil)
    }
}
