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

    /// The pill as it looks while he talks.
    static func picture(_ dark: Bool) -> NSImage? {
        let voice: [Float] = (0..<256).map { n in
            let t = Double(n), swell = abs(sin(t / 7) * sin(t / 23)), rough = 0.6 + 0.4 * sin(t * 2.7)
            return Float(swell * rough * 0.5 + 0.001)
        }
        let view = HStack(spacing: 14) {
            Waveform(sample: voice).frame(width: 112, height: 32)
            Text("can you move the meeting to Thursday").font(.system(size: 15, weight: .medium))  // aza: as in the pill
        }.foregroundStyle(Color.ink).padding(.horizontal, 20).frame(height: 56).background(Color.raised, in: .capsule).padding(24).background(dark ? Color.black : Color(white: 0.8)).environment(\.colorScheme, dark ? .dark : .light)  // aza: something behind it
        let made = ImageRenderer(content: view); made.scale = 2
        return made.nsImage
    }
}
