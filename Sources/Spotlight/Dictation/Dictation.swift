import AppKit
import ApplicationServices
import AVFoundation
import AzaSystem
import Carbon.HIToolbox
import os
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
    private(set) var last = ""

    /// One time he talks.
    private final class Take {
        let reader: Reader
        var isLocked = false, isOver = false
        /// A space, if what stands before the cursor needs one: asked while he talks, there when it's wanted.
        let space: Task<String, Never>
        init(_ words: [String]) { reader = Reader(words: words); space = Task { await Dictation.spaceBefore() } }
    }

    func start() {
        Task {
            await SpeechModel.shared.look()
            guard SpeechModel.shared.state == .there else { return }
            listen()
            if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { microphone.prepare(Pref.dictationMicrophone.value) }
            // The graphics chip's code is made once for each version of the app, several seconds of it: now, not at the first word.
            let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
            guard Pref.store.string(forKey: "dictation.warm") != version else { return }
            _ = await Speech.shared.read([Float](repeating: 0, count: 32_000)[...], words: [])
            Pref.store.set(version, forKey: "dictation.warm")
            if take == nil { await Speech.shared.free() }
        }
    }

    func stop() { tap = nil; Globe.giveBack(); drop(); Speech.shared.close() }

    func refresh() { if SpeechModel.shared.state == .there { listen() } }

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
            guard event.getIntegerValueField(.eventSourceUserData) != Typing.mark, DictationState.isOn else { return event }
            let isEscape = pressed == kVK_Escape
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
    private func other(escape: Bool) { if escape || take?.isLocked == false { drop() } }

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
        pill.hide()
        let from = ContinuousClock.now
        Task {
            // The end of the last word is still on its way in.
            try? await Task.sleep(for: .milliseconds(48))
            let samples = await microphone.samples
            if self.take == nil { await microphone.stop() }
            Speech.shared.hurry()
            let (text, wasReady) = await take.reader.finish(samples), read = ContinuousClock.now - from
            let tidy = Self.tidy(text)
            await Speech.shared.rest()
            guard !tidy.isEmpty else { return }
            last = tidy
            Typing.insert(await take.space.value + tidy)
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
        guard Pref.dictationTidy.value else { return text.trimmed }
        var out = text
        for (find, with) in [(#"(?i)(?<![\w'])(?:u+[hm]+|e+r+m*|hm+|mhm)(?![\w'])[,.]?\s*"#, ""), (#"(?i)\b(\w+)(?:,?\s+\1\b)+(?<!\bhad had)(?<!\bthat that)"#, "$1"), (#"\s+([,.!?])"#, "$1"), (#"^[\s,.]+"#, ""), (#" {2,}"#, " ")] {
            out = out.replacingOccurrences(of: find, with: with, options: .regularExpression)
        }
        out = out.trimmed
        // The word after a dropped "Um," starts the sentence now.
        return text.trimmed.first?.isUppercase == true ? out.prefix(1).uppercased() + out.dropFirst() : out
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
        Command(id: "dictation.again", title: "Paste last dictation", group: "Launcher", symbol: "mic.badge.plus", keywords: ["dictation", "voice", "speech"], setting: Pref.dictation,
                run: { shared.again() }),
    ]
}

/// Whether it listens, for the input thread.
nonisolated enum DictationState { nonisolated(unsafe) static var isOn = false }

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
    struct Word: Identifiable, Equatable { let id: Int; var text: String; let order: Int }
    struct Line: Identifiable, Equatable { let id: Int; var words: [Word] }
    private(set) var lines: [Line] = []
    private(set) var shown: [Word] = []
    private var before: [Substring] = []

    static let font = NSFont.systemFont(ofSize: 15, weight: .medium), width: CGFloat = 448
    static let space = wide(" ")

    mutating func hear(_ text: String) {
        let now = text.split(whereSeparator: \.isWhitespace), last = before
        before = now
        let agreed = zip(now, last).prefix { Self.bare($0) == Self.bare($1) }.count
        guard agreed >= shown.count, agreed > 0 else { return }
        let had = shown.count
        for n in 0..<agreed {
            // The end of what was said so far isn't the end of the sentence.
            let word = n == now.count - 1 ? Self.open(now[n]) : String(now[n])
            if n >= had { shown.append(Word(id: n, text: word, order: n - had)) } else if now[n] == last[n], n < now.count - 1 { shown[n].text = word }
        }
        lines = Self.lines(shown)
    }

    /// A comma or a full stop that comes later doesn't move its word to the next line: there is room kept for it.
    private static func lines(_ words: [Word]) -> [Line] {
        var out: [Line] = [], at: CGFloat = 0
        for word in words {
            let wide = wide(open(word.text[...]))
            if out.isEmpty || at + wide > width - 8 { out.append(Line(id: out.count, words: [])); at = 0 }
            out[out.count - 1].words.append(word); at += Self.wide(word.text) + space
        }
        return out
    }

    private static func wide(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
    private static func bare(_ word: Substring) -> String { word.lowercased().filter { $0.isLetter || $0.isNumber } }
    private static func open(_ word: Substring) -> String { var word = word; while let c = word.last, ".,?!;:".contains(c) { word.removeLast() }; return String(word) }
}

/// The pill at the bottom of the screen while it listens: his voice, and above it the words so far.
final class Pill {
    @Observable final class Model {
        var isShown = false
        var isLocked = false
        var words = SpokenWords()
        @ObservationIgnored var microphone: Microphone?
    }
    let model = Model()
    private var panel: OverlayPanel?
    static let size = CGSize(width: 768, height: 256)

    func show(_ microphone: Microphone) {
        let panel = self.panel ?? OverlayPanel(level: .popUpMenu) { PillView(model: model) }
        self.panel = panel
        (model.words, model.isLocked, model.microphone) = (SpokenWords(), false, microphone)
        let room = (NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]).visibleFrame, size = Self.size
        panel.ignoresMouseEvents = true
        panel.show(NSRect(x: room.midX - size.width / 2, y: room.minY, width: size.width, height: size.height))
        move(.touch) { model.isShown = true }
    }

    func hide() { move(.quick) { model.isShown = false } then: { [self] in if !model.isShown { panel?.orderOut(nil) } } }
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
            Waveform(microphone: model.microphone).frame(width: Waveform.width, height: 28).frame(height: Self.row)
        }
        .frame(width: lines.isEmpty ? (model.isLocked ? 208 : 176) : SpokenWords.width + 48, height: Self.row + (lines.isEmpty ? 0 : tall + 16), alignment: .bottom)
        .overlay(alignment: .bottomTrailing) {
            if model.isLocked { Image(systemName: "lock.fill").font(.system(.footnote)).foregroundStyle(Color.quiet).frame(width: Self.row, height: Self.row).transition(.opacity) }
        }
        .clipShape(shape)
        .foregroundStyle(Color.ink)
        .background(Color.raised.opacity(0.875), in: shape).glassEffect(.regular, in: shape)
        .motion(.quick, value: lines.count).motion(.quick, value: model.isLocked)
    }
}

/// The last lines, each at its own height: a new one below moves them all up together, and nothing else ever moves.
private struct SpokenLines: View {
    let lines: ArraySlice<SpokenWords.Line>, last: Int, line: CGFloat

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ForEach(lines) { one in
                HStack(spacing: SpokenWords.space) { ForEach(one.words) { SpokenWord(word: $0) } }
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
