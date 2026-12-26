import AppKit
import ApplicationServices
import AVFoundation
import AzaSystem
import Carbon.HIToolbox
import NaturalLanguage
import os
import Synchronization
import SwiftUI

/// Hold a key, talk, let go: the words are where the cursor is. Tapped twice it listens without being held, until the key is
/// pressed again. ⎋ drops it.
final class Dictation: Feature {
    static let shared = Dictation()
    let setting = Pref.dictation

    enum Key: String, CaseIterable {
        case fn, option, command
        var name: String { switch self { case .fn: "🌐 / Fn"; case .option: "Right ⌥"; case .command: "Right ⌘" } }
        nonisolated var code: Int { switch self { case .fn: kVK_Function; case .option: kVK_RightOption; case .command: kVK_RightCommand } }
        /// The bit of the event's flags that says this very key is down, not the one on the left.
        nonisolated var bit: UInt64 { switch self { case .fn: CGEventFlags.maskSecondaryFn.rawValue; case .option: 0x40; case .command: 0x10 } }
    }

    private var tap: EventTap?
    private let microphone = Microphone(), pill = Pill()
    /// The one he is talking into now; those before it may still be writing.
    private var take: Take?
    private var pressed = Date.distantPast
    private var letGo: Task<Void, Never>?
    private var last: String { Transcripts.shared.all.first?.text ?? said }
    /// The last one, where none are kept.
    private var said = ""
    /// The one he has let go of that is still being read.
    private var working: Take?

    /// One time he talks.
    private final class Take {
        let reader: Reader
        var isLocked = false, isOver = false, isCancelled = false
        /// A space, if what stands before the cursor needs one: asked while he talks, there when it's wanted.
        let space: Task<String, Never>
        init(_ words: [String]) { reader = Reader(words: words); space = Task { await Dictation.spaceBefore() } }
    }

    func start() {
        Task {
            await SpeechModels.shared.look()
            guard SpeechModels.shared.isReady else { return }
            listen()
            if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { microphone.prepare(Pref.dictationMicrophone.value) }
            let key = "dictation.warmed", version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
            guard Pref.store.string(forKey: key) != version + " " + (SpeechModel.chosen?.id ?? "") else { return }
            await SpeechModels.shared.prepare()
            if take == nil { await Speech.shared.free() }
        }
    }

    func stop() { tap = nil; Globe.giveBack(); drop(); Speech.shared.close() }

    func refresh() { Transcripts.shared.trim(); if SpeechModels.shared.isReady { listen() } else { tap = nil; Globe.giveBack() } }

    private func listen() {
        let key = Key(rawValue: Pref.dictationKey.value) ?? .fn
        if key == .fn { Globe.take() } else { Globe.giveBack() }
        let (code, bit) = (key.code, key.bit)
        tap = EventTap([.flagsChanged, .keyDown], hardware: true, thread: "dictation") { type, event in
            let pressed = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if type == .flagsChanged {
                guard pressed == code else { return event }
                let down = event.flags.rawValue & bit != 0
                Task { @MainActor in Dictation.shared.key(down) }
                // Alone it does nothing more; with another key that one has it in its own flags.
                return code == kVK_Function ? nil : event
            }
            guard event.getIntegerValueField(.eventSourceUserData) != Typing.mark else { return event }
            let isEscape = pressed == kVK_Escape
            guard DictationState.isOn || DictationState.isWorking && isEscape else { return event }
            Task { @MainActor in Dictation.shared.other(escape: isEscape) }
            return isEscape ? nil : event
        }
    }

    // MARK: The key

    private func key(_ down: Bool) {
        if down {
            pressed = .now
            guard let take else { return begin() }
            if take.isLocked { return finish(take) }
            // The second tap: it stays on.
            letGo?.cancel(); letGo = nil; take.isLocked = true; pill.model.isLocked = true
        } else if let take, !take.isLocked {
            guard Date.now.timeIntervalSince(pressed) < 0.25 else { return finish(take) }
            // Only a tap: the first of two, or nothing.
            letGo = Task { guard (try? await Task.sleep(for: .milliseconds(384))) != nil else { return }; letGo = nil; drop() }
        }
    }

    /// Another key while it listens. Held, it was a shortcut all along; locked, he writes as he talks.
    private func other(escape: Bool) {
        if take != nil { if escape || take?.isLocked == false { drop() } } else if escape, let working {
            working.isCancelled = true; self.working = nil; DictationState.isWorking = false
            Speech.shared.cancel(); pill.hide()
        }
    }

    // MARK: Listening

    private func begin() {
        guard !IsSecureEventInputEnabled() else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [microphone] ok in if ok { microphone.prepare("") } }
            return
        default: return Toast.show("Allow the microphone in System Settings ▸ Privacy & Security", symbol: "mic.slash")
        }
        let take = Take(Pref.dictationWords.value)
        // The one before goes on being read, without the pill.
        working = nil; DictationState.isWorking = false
        self.take = take; DictationState.isOn = true
        pill.show(microphone)
        Task {
            guard await microphone.start(Pref.dictationMicrophone.value) else {
                if self.take === take { drop(); Toast.show("Couldn’t start the microphone", symbol: "mic.slash") }
                return
            }
            if take.isOver, self.take == nil { await microphone.stop() }
        }
        Task { await Speech.shared.begin(); await Speech.shared.load(); await Self.follow(microphone, take.reader, isOver: { take.isOver }) { [pill] in pill.model.words.hear($0) } }
    }

    /// The words as he says them.
    static func follow(_ microphone: Microphone, _ reader: Reader, isOver: () -> Bool, tell: (String) -> Void) async {
        var read = 0
        while !isOver() {
            let samples = await microphone.samples, from = ContinuousClock.now
            if samples.count > read + Int(Speech.rate / 4) {
                read = samples.count
                if let text = await reader.look(samples), !isOver(), !text.isEmpty { tell(tidy(text)) }
            }
            // At most half of the time, and six times a second.
            try? await Task.sleep(for: max(.milliseconds(160), ContinuousClock.now - from))
        }
    }

    private func finish(_ take: Take) {
        guard !take.isOver else { return }
        take.isOver = true; self.take = nil; DictationState.isOn = false
        working = take; DictationState.isWorking = true
        pill.work()
        let from = ContinuousClock.now, app = NSWorkspace.shared.frontmostApplication?.localizedName
        Task {
            // The end of the last word is still on its way in.
            try? await Task.sleep(for: .milliseconds(48))
            let samples = await microphone.samples
            if self.take == nil { await microphone.stop() }
            Speech.shared.hurry()
            let (text, wasReady) = await take.reader.finish(samples), read = ContinuousClock.now - from
            let tidy = Self.tidy(text)
            await Speech.shared.rest()
            guard !take.isCancelled else { return }
            // Talking again already: the pill is the next one's.
            let isMine = working === take
            if isMine { working = nil; DictationState.isWorking = false }
            guard !tidy.isEmpty else {
                if isMine { Double(samples.count) / Speech.rate > 1 ? pill.say(Speech.shared.isLoaded.load(ordering: .relaxed) ? "No speech detected" : "Couldn’t load \(SpeechModel.chosen?.name ?? "the model")") : pill.hide() }
                return
            }
            if isMine { pill.hide() }
            said = tidy
            Typing.insert((tidy.first!.isUnspaced ? "" : await take.space.value) + tidy)
            Transcripts.shared.add(tidy, samples, app: app)
            Self.log.info("\(Double(samples.count) / Speech.rate, format: .fixed(precision: 1)) s, first sound after \(Int(self.microphone.delay)) ms, read \(Int(read / .milliseconds(1))) ms after letting go\(wasReady ? " (it was ready)" : "", privacy: .public)")
        }
    }
    private nonisolated static let log = Logger(subsystem: "network.aza.spotlight", category: "dictation")

    private func drop() {
        letGo?.cancel(); letGo = nil
        guard let take else { return }
        take.isOver = true; self.take = nil; DictationState.isOn = false
        pill.hide(); Speech.shared.hurry()
        Task { await microphone.stop(); await Speech.shared.rest() }
    }

    // MARK: The words

    /// Without the noises between them, if he wants that.
    static func tidy(_ text: String) -> String {
        // "Er" and "um" are words in German and Portuguese, and "nous nous" is right in French.
        guard Pref.dictationTidy.value, isEnglish(text) else { return text.trimmed }
        var out = text
        for (find, with) in [(#"(?i)(?<![\w'])(?:u+[hm]+|e+r+m*|hm+|mhm)(?![\w'])[,.]?\s*"#, ""), (#"(?i)\b(\w+)(?:,?\s+\1\b)+(?<!\bhad had)(?<!\bthat that)"#, "$1"), (#"\s+([,.!?])"#, "$1"), (#"^[\s,.]+"#, ""), (#" {2,}"#, " ")] {
            out = out.replacingOccurrences(of: find, with: with, options: .regularExpression)
        }
        out = out.trimmed
        // The word after a dropped "Um," starts the sentence now.
        return text.trimmed.first?.isUppercase == true ? out.prefix(1).uppercased() + out.dropFirst() : out
    }

    private static func isEnglish(_ text: String) -> Bool {
        if SpeechModel.chosen?.isEnglishOnly == true || Pref.dictationLanguage.value == "en" { return true }
        return Pref.dictationLanguage.value.isEmpty && NLLanguageRecognizer.dominantLanguage(for: text) == .english
    }

    /// A space where it goes on from a word.
    @concurrent private nonisolated static func spaceBefore() async -> String {
        guard let front = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }),
              let field = AXUIElement.application(front).element(kAXFocusedUIElementAttribute), let at: AXValue = field.value(kAXSelectedTextRangeAttribute) else { return "" }
        var range = CFRange()
        guard AXValueGetValue(at, .cfRange, &range), range.location > 0 else { return "" }
        var before = CFRange(location: range.location - 1, length: 1), found: CFTypeRef?
        guard let asked = AXValueCreate(.cfRange, &before),
              AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString, asked, &found) == .success, let c = (found as? String)?.first else { return "" }
        return c.isWhitespace || "([{“‘\"'/@#-—".contains(c) ? "" : " "
    }

    private func again() {
        guard !last.isEmpty else { return Toast.show("No dictation to paste", symbol: "mic") }
        let text = last
        Task { try? await Task.sleep(for: .milliseconds(64)); Typing.insert(text) }
    }

    static let commands: [Command] = [
        Command(id: "dictation.history", title: "Transcription history", group: "Launcher", symbol: "waveform", keywords: ["dictation", "voice", "speech", "transcripts", "transcribed"], setting: Pref.dictation, needsAccessibility: false,
                run: { Launcher.shared.open(TranscriptsScreen()) }),
        Command(id: "dictation.again", title: "Paste last dictation", group: "Launcher", symbol: "mic.badge.plus", keywords: ["dictation", "voice", "speech"], setting: Pref.dictation,
                run: { shared.again() }),
    ]
}

/// Whether it listens, for the input thread.
nonisolated enum DictationState { nonisolated(unsafe) static var isOn = false, isWorking = false }

/// What macOS does when 🌐 is pressed alone: nothing while it is ours, and as it was after.
private enum Globe {
    private static let kept = "dictation.globe", name = "AppleFnUsageType" as CFString, domain = "com.apple.HIToolbox" as CFString
    static func take() {
        guard Store.isInstalled else { return }
        let now = CFPreferencesCopyAppValue(name, domain) as? Int
        if now == 0 { return }
        if Pref.store.object(forKey: kept) == nil { Pref.store.set(now ?? -1, forKey: kept) }
        CFPreferencesSetAppValue(name, 0 as CFNumber, domain); CFPreferencesAppSynchronize(domain)
    }
    static func giveBack() {
        guard Store.isInstalled, let was = Pref.store.object(forKey: kept) as? Int else { return }
        CFPreferencesSetAppValue(name, was < 0 ? nil : was as CFNumber, domain); CFPreferencesAppSynchronize(domain)
        Pref.store.removeObject(forKey: kept)
    }
}

// MARK: What is seen

/// The words so far, as they can be read while they come: a word is shown once two looks in a row agree on it, and then it stays
/// where it is. What the engine is still guessing at is never seen.
struct SpokenWords {
    struct Word: Identifiable, Equatable { let id: Int; var text: String; let order: Int; let isApart: Bool }
    struct Line: Identifiable, Equatable { let id: Int; var words: [Word] }
    private(set) var lines: [Line] = []
    private(set) var shown: [Word] = []
    private var before: [Substring] = []
    /// Which have a space before them.
    private var apart: [Bool] = []

    static let font = NSFont.systemFont(ofSize: 15, weight: .medium), width: CGFloat = 448
    static let space = wide(" ")

    mutating func hear(_ text: String) {
        let last = before
        (before, apart) = Self.split(text)
        let now = before
        let agreed = zip(now, last).prefix { Self.bare($0) == Self.bare($1) }.count
        guard agreed >= shown.count, agreed > 0 else { return }
        let had = shown.count
        for n in 0..<agreed {
            // The end of what was said so far isn't the end of the sentence.
            let word = n == now.count - 1 ? Self.open(now[n]) : String(now[n])
            if n >= had { shown.append(Word(id: n, text: word, order: n - had, isApart: apart[n])) } else if now[n] == last[n], n < now.count - 1 { shown[n].text = word }
        }
        lines = Self.lines(shown)
    }

    /// At the spaces, and in a script without them at each character.
    private static func split(_ text: String) -> ([Substring], [Bool]) {
        var words: [Substring] = [], apart: [Bool] = []
        for part in text.split(whereSeparator: \.isWhitespace) {
            var from = part.startIndex, isFirst = true
            func add(_ to: Substring.Index) { if from < to { words.append(part[from..<to]); apart.append(isFirst); isFirst = false }; from = to }
            for at in part.indices where part[at].isUnspaced {
                // What ends a clause stays with the character before it.
                if "、。，．！？）」』".contains(part[at]), at > part.startIndex { continue }
                add(at)
            }
            add(part.endIndex)
        }
        return (words, apart)
    }

    /// A comma or a full stop that comes later doesn't move its word to the next line: there is room kept for it.
    private static func lines(_ words: [Word]) -> [Line] {
        var out: [Line] = [], at: CGFloat = 0
        for word in words {
            let wide = wide(open(word.text[...])), gap = word.isApart && at > 0 ? space : 0
            if out.isEmpty || at + gap + wide > width - 8 { out.append(Line(id: out.count, words: [])); at = 0 }
            at += (at > 0 ? gap : 0) + Self.wide(word.text)
            out[out.count - 1].words.append(word)
        }
        return out
    }

    static func wide(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
    private static func bare(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
    private static func open(_ word: Substring) -> String { var word = word; while let c = word.last, ".,?!;:、。，．！？".contains(c) { word.removeLast() }; return String(word) }
}

/// The pill at the bottom of the screen while it listens: his voice, and above it the words so far.
final class Pill {
    @Observable final class Model {
        /// Listening, reading what was said, or saying why there is nothing.
        enum Phase: Equatable { case listening, working(String), saying(String) }
        var isShown = false
        var isLocked = false
        var phase = Phase.listening
        var words = SpokenWords()
        @ObservationIgnored var microphone: Microphone?
    }
    let model = Model()
    private var panel: OverlayPanel?
    private var next: Task<Void, Never>?
    static let size = CGSize(width: 768, height: 256)

    func show(_ microphone: Microphone) {
        let panel = self.panel ?? OverlayPanel(level: .popUpMenu) { PillView(model: model) }
        self.panel = panel
        next?.cancel()
        (model.words, model.isLocked, model.microphone, model.phase) = (SpokenWords(), false, microphone, .listening)
        let room = (NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]).visibleFrame, size = Self.size
        panel.ignoresMouseEvents = true
        panel.show(NSRect(x: room.midX - size.width / 2, y: room.minY, width: size.width, height: size.height))
        move(.touch) { model.isShown = true }
    }

    /// Being read now. Mostly that's over before it could be seen; it is said only if it isn't.
    func work() {
        next?.cancel()
        next = Task {
            guard (try? await Task.sleep(for: .milliseconds(128))) != nil else { return }
            move(.quick) { model.isLocked = false; model.phase = .working(Speech.shared.isLoaded.load(ordering: .relaxed) ? "Transcribing…" : "Loading \(SpeechModel.chosen?.name ?? "model")…") }
            while !Task.isCancelled, !Speech.shared.isLoaded.load(ordering: .relaxed) { try? await Task.sleep(for: .milliseconds(64)) }
            if !Task.isCancelled, model.phase != .working("Transcribing…") { move(.quick) { model.phase = .working("Transcribing…") } }
        }
    }

    /// Why nothing was written, for as long as it takes to read.
    func say(_ text: String) {
        next?.cancel()
        move(.quick) { model.words = SpokenWords(); model.phase = .saying(text) }
        next = Task { if (try? await Task.sleep(for: .milliseconds(1536))) != nil { hide() } }
    }

    func hide() { next?.cancel(); move(.quick) { model.isShown = false } then: { [self] in if !model.isShown { panel?.orderOut(nil) } } }
}

struct PillView: View {
    var model: Pill.Model
    private static let row: CGFloat = 48, line: CGFloat = 24, most = 3

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if model.isShown { pill.padding(.bottom, Space.x32).transition(.from(.bottom)) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The voice never moves: the pill opens around it, once, and grows upward a line at a time.
    private var pill: some View {
        let lines = model.words.lines, tall = CGFloat(min(lines.count, Self.most)) * Self.line, shape = RoundedRectangle(cornerRadius: Self.row / 2, style: .continuous)
        return ZStack(alignment: .bottom) {
            SpokenLines(lines: lines.suffix(Self.most + 2), last: lines.count - 1, line: Self.line)
                .frame(width: SpokenWords.width, height: CGFloat(Self.most) * Self.line, alignment: .bottomLeading)
                .mask { VStack(spacing: 0) { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 4); Color.black } }
                .padding(.bottom, Self.row)
            status.frame(height: Self.row)
        }
        .frame(width: lines.isEmpty ? compact : SpokenWords.width + 48, height: Self.row + (lines.isEmpty ? 0 : tall + 16), alignment: .bottom)
        .overlay(alignment: .bottomTrailing) {
            if model.isLocked { Image(systemName: "lock.fill").font(.system(.footnote)).foregroundStyle(Color.quiet).frame(width: Self.row, height: Self.row).transition(.opacity) }
        }
        .clipShape(shape)
        .foregroundStyle(Color.ink)
        .background(Color.raised.opacity(0.875), in: shape).glassEffect(.regular, in: shape)
        .motion(.quick, value: lines.count).motion(.quick, value: model.isLocked).motion(.quick, value: model.phase)
    }

    /// As wide as what it says.
    private var compact: CGFloat {
        switch model.phase {
        case .listening: model.isLocked ? 208 : 176
        case .working(let text): SpokenWords.wide(text) + 72
        case .saying(let text): SpokenWords.wide(text) + 48
        }
    }

    @ViewBuilder private var status: some View {
        ZStack {
            switch model.phase {
            case .listening: Waveform(microphone: model.microphone).frame(width: Waveform.width, height: 28).transition(.opacity)
            case .working(let text):
                HStack(spacing: 8) { Working().frame(width: 16, height: 16); Text(text).font(Font(SpokenWords.font)).foregroundStyle(Color.quiet).id(text) }.fixedSize().transition(.opacity)
            case .saying(let text): Text(text).font(Font(SpokenWords.font)).foregroundStyle(Color.quiet).fixedSize().transition(.opacity)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Busy: the waveform's bars, a wave of their own going through them.
struct Working: View {
    var body: some View {
        TimelineView(.animation) { time in
            let at = time.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                for n in 0..<3 {
                    let level = 0.5 + 0.5 * sin(at * 7 - Double(n) * 1.1), height = 4 + level * (size.height - 6), x = CGFloat(n) * 6 + 0.5
                    context.fill(Path(roundedRect: CGRect(x: x, y: (size.height - height) / 2, width: 3, height: height), cornerRadius: 1.5), with: .style(.primary))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The last lines, each at its own height: a new one below moves them all up together, and nothing else ever moves.
private struct SpokenLines: View {
    let lines: ArraySlice<SpokenWords.Line>, last: Int, line: CGFloat

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ForEach(lines) { one in
                HStack(spacing: 0) { ForEach(one.words) { SpokenWord(word: $0).padding(.leading, $0.isApart && $0.id != one.words[0].id ? SpokenWords.space : 0) } }
                    .frame(height: line).offset(y: CGFloat(one.id - last) * line).transition(.identity)
            }
        }
    }
}

/// Comes in where it stands, once.
private struct SpokenWord: View {
    let word: SpokenWords.Word
    @State private var isSeen = false

    var body: some View {
        Text(word.text).font(Font(SpokenWords.font)).lineLimit(1).fixedSize().contentTransition(.identity)  // aza: read at a glance while talking
            .opacity(isSeen ? 1 : 0).transition(.identity)
            .onAppear { withAnimation(.easeOut(duration: Motion.touch.spring.duration).delay(Double(min(word.order, 8)) / 32)) { isSeen = true } }
    }
}

/// His voice: what is said now in the middle, running out to both sides. The bars stand still and only their height changes, so
/// it's calm to look at and quick to answer.
struct Waveform: View {
    var microphone: Microphone?
    private static let bar: CGFloat = 3, gap: CGFloat = 3, side = 10
    static let width = CGFloat(side * 2 + 1) * (bar + gap) - gap

    var body: some View {
        TimelineView(.animation) { time in
            // The time goes in: without it nothing has changed for SwiftUI, and it draws the first frame for ever.
            Bars(microphone: microphone, at: time.date)
        }
        .foregroundStyle(Color(light: .black, dark: .white))
        .accessibilityHidden(true)
    }

    private struct Bars: View {
        let microphone: Microphone?, at: Date

        var body: some View {
            let levels = Waveform.levels(microphone?.peaks(256))
            Canvas { context, size in
                for n in -side...side {
                    let height = max(bar, levels[abs(n)] * size.height), x = size.width / 2 + CGFloat(n) * (bar + gap) - bar / 2
                    context.fill(Path(roundedRect: CGRect(x: x, y: (size.height - height) / 2, width: bar, height: height), cornerRadius: bar / 2), with: .style(.primary))
                }
            }
        }
    }

    /// The height of each bar, from the middle out, 0…1.
    private static func levels(_ heard: (last: [Float], total: Int, now: Double)?) -> [CGFloat] {
        guard let heard, !heard.last.isEmpty else { return Array(repeating: 0, count: side + 1) }
        // Measured against his own voice over the last seconds, so a quiet microphone moves as much as a loud one; a silent room doesn't.
        var top = -28.0
        let loud = heard.last.map { peak in
            let level = 20 * log10(max(Double(peak), 1e-5))
            top = max(level, top - 6 / Microphone.peakRate, -28)
            return pow(min(max((level - top + 26) / 26, 0), 1), 1.5)
        }
        let first = heard.total - loud.count
        return (0...side).map { n in
            // One and a half peaks a bar: the sound is at the edge a quarter of a second later.
            let at = heard.now - 2.5 - Double(n) * 1.5, reach = 2.0
            var sum = 0.0, weights = 0.0
            for one in Int((at - reach).rounded(.up))...Int(at + reach) where one >= first && one < heard.total {
                let weight = reach - abs(Double(one) - at) + 1e-6
                sum += loud[one - first] * weight; weights += weight
            }
            let out = Double(n) / Double(side)
            return weights > 0 ? sum / weights * (1 - 0.625 * out * out) : 0
        }
    }
}
