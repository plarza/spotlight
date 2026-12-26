import AppKit
import AVFoundation
import AzaSystem
import Carbon.HIToolbox

/// What was dictated: the words, and the sound too if he wants it kept. Only on this Mac.
@Observable final class Transcripts {
    static let shared = Transcripts()

    nonisolated struct Entry: Codable, Identifiable, Sendable, Equatable {
        var id = UUID(), date = Date.now, text: String
        let seconds: Double
        /// The model's name, as it was then.
        var model: String
        /// Where it went.
        var app: String?
        var pinned = false, hasSound = false
        var sound: URL { Transcripts.folder.appendingPathComponent(id.uuidString + ".wav") }
    }

    nonisolated static var folder: URL { Store.folder("Transcripts") }
    /// Newest first.
    private(set) var all: [Entry]
    /// The one whose sound is playing.
    private(set) var playing: UUID?
    /// Those being read again.
    private(set) var reading: Set<UUID> = []
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var ending: Task<Void, Never>?

    private init() { all = Store.load([Entry].self, from: "Transcripts/all.json") ?? []; trim() }

    func add(_ text: String, _ samples: [Float], app: String?) {
        guard Pref.dictationKeep.value > 0 else { return }
        var entry = Entry(text: text, seconds: Double(samples.count) / Speech.rate, model: SpeechModel.chosen?.name ?? "", app: app)
        entry.hasSound = Pref.dictationSound.value
        if entry.hasSound { let entry = entry; Task { await Self.write(samples, to: entry.sound) } }
        all.insert(entry, at: 0)
        trim()
        RecallFeature.shared.poke()
    }

    /// Down to what is kept. Pinned ones stay.
    func trim() {
        let oldest = Pref.dictationDays.value > 0 ? Date.now.addingTimeInterval(-Double(Pref.dictationDays.value) * 86400) : .distantPast
        var room = Pref.dictationKeep.value
        let kept = all.filter { entry in
            if entry.pinned { return true }
            guard entry.date > oldest, room > 0 else { return false }
            room -= 1
            return true
        }
        let ids = Set(kept.map(\.id))
        for entry in all where entry.hasSound && !ids.contains(entry.id) { try? FileManager.default.removeItem(at: entry.sound) }
        all = kept
        save()
    }

    func delete(_ id: UUID) {
        if playing == id { stop() }
        if let entry = all.first(where: { $0.id == id }), entry.hasSound { try? FileManager.default.removeItem(at: entry.sound) }
        all.removeAll { $0.id == id }
        RecallFeature.shared.deleted(.said, [id.uuidString])
        save()
    }

    func clear() { stop(); RecallFeature.shared.deleted(.said, all.filter { !$0.pinned }.map(\.id.uuidString)); for entry in all where !entry.pinned { if entry.hasSound { try? FileManager.default.removeItem(at: entry.sound) } }; all.removeAll { !$0.pinned }; save() }

    func pin(_ id: UUID) { change(id) { $0.pinned.toggle() } }

    func play(_ entry: Entry) {
        if playing == entry.id { return stop() }
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: entry.sound) else { return Toast.show("Recording not found", symbol: "waveform.slash") }
        self.player = player
        playing = entry.id
        player.play()
        ending = Task { guard (try? await Task.sleep(for: .seconds(player.duration))) != nil else { return }; stop() }
    }

    func stop() { ending?.cancel(); player?.stop(); (player, playing) = (nil, nil) }

    /// Read once more, by the model chosen now.
    func again(_ entry: Entry) {
        guard !reading.contains(entry.id), let model = SpeechModel.chosen else { return }
        reading.insert(entry.id)
        Task {
            defer { reading.remove(entry.id) }
            guard let samples = await Self.samples(entry.sound) else { return Toast.show("Recording not found", symbol: "waveform.slash") }
            await Speech.shared.begin()
            let text = Dictation.tidy(await Reader(words: Pref.dictationWords.value).finish(samples).text)
            await Speech.shared.rest()
            guard !text.isEmpty else { return Toast.show("Couldn’t transcribe it", symbol: "exclamationmark.triangle") }
            change(entry.id) { $0.text = text; $0.model = model.name }
            Toast.show("Transcribed with \(model.name)", symbol: "waveform")
        }
    }

    private func change(_ id: UUID, _ how: (inout Entry) -> Void) {
        guard let n = all.firstIndex(where: { $0.id == id }) else { return }
        how(&all[n]); save()
    }

    private func save() { _ = Self.folder; Store.save(all, to: "Transcripts/all.json") }

    @concurrent private nonisolated static func write(_ samples: [Float], to file: URL) async {
        let how: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Speech.rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
        guard !samples.isEmpty, let out = try? AVAudioFile(forWriting: file, settings: how, commonFormat: .pcmFormatFloat32, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        try? out.write(from: buffer)
    }

    @concurrent nonisolated static func samples(_ file: URL) async -> [Float]? {
        guard let from = try? AVAudioFile(forReading: file, commonFormat: .pcmFormatFloat32, interleaved: false), from.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: from.processingFormat, frameCapacity: AVAudioFrameCount(from.length)), (try? from.read(into: buffer)) != nil else { return nil }
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
}

/// What was dictated, by day, each in full beside the list.
final class TranscriptsScreen: Screen {
    let title = "Transcription history", placeholder = "Search transcriptions", symbol = "waveform", layout = ScreenLayout.split

    func results(for query: String, filter: String?) -> [ResultSection] {
        let history = Transcripts.shared, typed = query.trimmed
        let found = history.all.filter { typed.isEmpty || $0.text.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        guard !found.isEmpty else {
            return [ResultSection(title: nil, items: [Items.note(!typed.isEmpty ? "No results" : Pref.dictationKeep.value == 0 ? "History is off in Settings" : "Nothing dictated yet", symbol: "waveform")])]
        }
        var sections = [ResultSection(title: "Pinned", items: found.filter(\.pinned).map(Self.item))]
        for entry in found where !entry.pinned {
            let day = Items.day(of: entry.date)
            if sections.last?.title != day { sections.append(ResultSection(title: day, items: [])) }
            sections[sections.count - 1].items.append(Self.item(entry))
        }
        return sections.filter { !$0.items.isEmpty }
    }

    func dismissed() { Transcripts.shared.stop() }

    static func item(_ entry: Transcripts.Entry) -> Item {
        let history = Transcripts.shared, isPlaying = history.playing == entry.id, isReading = history.reading.contains(entry.id)
        let length = Duration.seconds(entry.seconds.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .narrow))
        var actions = [
            LauncherAction("Paste", symbol: "doc.on.clipboard") { Paste.text(entry.text); return .close },
            LauncherAction("Copy", symbol: "doc.on.doc", key: .command(kVK_Return)) { Paste.copy(entry.text); return .close },
        ]
        if entry.hasSound {
            actions += [
                LauncherAction(isPlaying ? "Stop playing" : "Play recording", symbol: isPlaying ? "stop" : "play", key: .command(kVK_ANSI_P, .shift)) { history.play(entry); return .refresh },
                LauncherAction("Transcribe again", symbol: "arrow.clockwise", key: .command(kVK_ANSI_R)) { history.again(entry); return .refresh },
                LauncherAction("Show recording in Finder", symbol: "folder", key: .command(kVK_ANSI_F, .option)) { NSWorkspace.shared.activateFileViewerSelecting([entry.sound]); return .close },
            ]
        }
        actions += [
            LauncherAction(entry.pinned ? "Unpin" : "Pin", symbol: entry.pinned ? "pin.slash" : "pin", key: .command(kVK_ANSI_P)) { history.pin(entry.id); return .refresh },
            LauncherAction("Delete", symbol: "trash", key: .command(kVK_Delete), destructive: true) { history.delete(entry.id); return .refresh },
            LauncherAction("Delete all unpinned", symbol: "trash.slash", key: .command(kVK_Delete, .shift), destructive: true) {
                .push(AskScreen(title: "Delete all unpinned transcriptions?", yes: "Delete", symbol: "trash") { history.clear() })
            },
        ]
        var item = Item(id: "transcript:" + entry.id.uuidString, title: entry.text.replacingOccurrences(of: "\n", with: " "), subtitle: [entry.date.formatted(date: .omitted, time: .shortened), length, entry.app].compactMap(\.self).joined(separator: " · "),
                        icon: .tile(isReading ? "ellipsis" : isPlaying ? "speaker.wave.2" : "waveform", entry.pinned ? .systemOrange : .systemRed), actions: actions, learns: false, preview: .transcript(entry))
        item.isProse = true
        item.drag = .text(entry.text)
        return item
    }
}
