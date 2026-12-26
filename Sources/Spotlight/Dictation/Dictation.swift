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
        Task { await Speech.shared.begin(); await Speech.shared.load(); await follow(take) }
    }

    /// The words as he says them.
    private func follow(_ take: Take) async {
        var read = 0
        while !take.isOver {
            let samples = await microphone.samples, from = ContinuousClock.now
            if samples.count > read + Int(Speech.rate / 4) {
                read = samples.count
                if let text = await take.reader.look(samples), !take.isOver, !text.isEmpty { pill.model.text = Self.tidy(text) }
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

/// The pill at the bottom of the screen while it listens: his voice, and the words so far.
final class Pill {
    @Observable final class Model {
        var isShown = false
        var isLocked = false
        var text = ""
        @ObservationIgnored var microphone: Microphone?
    }
    let model = Model()
    private var panel: OverlayPanel?

    func show(_ microphone: Microphone) {
        let panel = self.panel ?? OverlayPanel(level: .popUpMenu) { PillView(model: model) }
        self.panel = panel
        (model.text, model.isLocked, model.microphone) = ("", false, microphone)
        let room = (NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]).visibleFrame, size = CGSize(width: 768, height: 128)
        panel.ignoresMouseEvents = true
        panel.show(NSRect(x: room.midX - size.width / 2, y: room.minY, width: size.width, height: size.height))
        move(.touch) { model.isShown = true }
    }

    func hide() { move(.quick) { model.isShown = false } then: { [self] in if !model.isShown { panel?.orderOut(nil) } } }
}

struct PillView: View {
    var model: Pill.Model

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if model.isShown {
                HStack(spacing: 14) {
                    Waveform(microphone: model.microphone).frame(width: 112, height: 32)
                    if !model.text.isEmpty {
                        // The newest words stay put at the end; older ones run out under the edge.
                        Text(model.text).font(.system(size: 15, weight: .medium)).lineLimit(1).fixedSize()  // aza: read at a glance while talking
                            .frame(maxWidth: 480, alignment: .trailing).clipped()
                            .mask(LinearGradient(stops: [.init(color: model.text.count > 56 ? .clear : .black, location: 0), .init(color: .black, location: 0.125)], startPoint: .leading, endPoint: .trailing))
                    }
                    if model.isLocked { Image(systemName: "lock.fill").font(.system(.footnote)).foregroundStyle(Color.quiet) }
                }
                .foregroundStyle(Color.ink).padding(.horizontal, 20).frame(height: 56)
                .background(Color.raised.opacity(0.875), in: .capsule).glassEffect(.regular, in: .capsule)
                .motion(.quick, value: model.text.count / 8).motion(.quick, value: model.isLocked)
                .padding(.bottom, Space.x32).transition(.from(.bottom))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// His voice as it comes in, running from right to left: a bar for each sixty-fourth of a second, drawn with the display, so it
/// flows and doesn't step.
struct Waveform: View {
    var microphone: Microphone?
    /// A voice to draw for a picture.
    var sample: [Float]?
    private static let bar: CGFloat = 2.5, gap: CGFloat = 2

    var body: some View {
        TimelineView(.animation) { _ in
            Canvas { context, size in
                let step = Self.bar + Self.gap, count = Int(size.width / step) + 2, each = 2
                let (peaks, part) = sample.map { ($0, 0) } ?? microphone?.peaks(count * each + each) ?? ([], 0)
                // Two peaks a bar, always the same two, or it would flicker as it runs.
                let total = microphone?.peakCount ?? peaks.count, odd = total % each
                let whole = Array(peaks.dropLast(odd)), shift = (CGFloat(odd) + CGFloat(part)) / CGFloat(each) * step
                for n in 0..<count {
                    let at = whole.count - (n + 1) * each
                    let peak = at >= 0 ? max(whole[at], whole[at + 1]) : 0
                    // A whisper is seen and a shout fits: decibels, and the loud end stretched.
                    let level = pow(min(max((20 * log10(max(CGFloat(peak), 1e-5)) + 50) / 44, 0), 1), 1.6)
                    let x = size.width - CGFloat(n) * step - shift - Self.bar, height = max(Self.bar, level * size.height)
                    let fade = min(1, max(0, x / 24)) * min(1, max(0, (size.width - x) / 8))
                    context.opacity = fade
                    context.fill(Path(roundedRect: CGRect(x: x, y: (size.height - height) / 2, width: Self.bar, height: height), cornerRadius: Self.bar / 2), with: .style(.primary))
                }
            }
        }
        .foregroundStyle(Color(light: .black, dark: .white))
        .accessibilityHidden(true)
    }
}
