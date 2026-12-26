import AppKit
import ApplicationServices
import AVFoundation
import AzaSystem
import Carbon.HIToolbox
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
    private var phase = Phase.idle
    /// Counts the times it listened: what comes late from one before is dropped.
    private var turn = 0
    private var pressed = Date.distantPast, tapped = Date.distantPast
    private var letGo: Task<Void, Never>?
    private(set) var last = ""

    private enum Phase { case idle, held, locked, writing }

    func start() {
        Task {
            await SpeechModel.shared.look()
            guard SpeechModel.shared.state == .there else { return }
            listen()
            // The graphics chip's code is made once for each version of the app, several seconds of it: now, not at the first word.
            let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
            guard Pref.store.string(forKey: "dictation.warm") != version else { return }
            _ = await Speech.shared.read([Float](repeating: 0, count: 32_000), words: [])
            await Speech.shared.free()
            Pref.store.set(version, forKey: "dictation.warm")
        }
    }

    func stop() { tap = nil; Globe.giveBack(); drop(); Task { await Speech.shared.free() } }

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
            switch phase {
            case .idle: begin()
            case .held where letGo != nil:
                // The second tap: it stays on.
                letGo?.cancel(); letGo = nil; phase = .locked; pill.model.isLocked = true
            case .locked: finish()
            default: break
            }
            pressed = .now
        } else if phase == .held {
            guard Date.now.timeIntervalSince(pressed) < 0.25 else { return finish() }
            // Only a tap: the first of two, or nothing.
            letGo = Task { guard (try? await Task.sleep(for: .milliseconds(384))) != nil else { return }; letGo = nil; drop() }
        }
    }

    /// Another key while it listens. Held, it was a shortcut all along; locked, he writes as he talks.
    private func other(escape: Bool) { if escape || phase == .held { drop() } }

    // MARK: Listening

    private func begin() {
        guard !IsSecureEventInputEnabled() else { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: break
        case .notDetermined: AVCaptureDevice.requestAccess(for: .audio) { _ in }; return
        default:
            Toast.show("Dictation needs the microphone: System Settings ▸ Privacy", symbol: "mic.slash")
            return
        }
        turn += 1; phase = .held; DictationState.isOn = true
        let mine = turn
        pill.show()
        Task { await Speech.shared.load() }
        Task {
            guard await microphone.start(Pref.dictationMicrophone.value) else {
                if mine == turn { drop(); Toast.show("The microphone didn’t start", symbol: "mic.slash") }
                return
            }
            if mine != turn { if phase == .idle { await microphone.stop() }; return }
            await follow(mine)
        }
    }

    /// Reads all of it again and again while he talks: the whole takes a few hundredths of a second, and what comes after a word
    /// often tells what the word was.
    private func follow(_ mine: Int) async {
        let words = Pref.dictationWords.value
        var read = 0, wait = 0.25, next = Date.now.addingTimeInterval(0.375)
        while mine == turn, phase == .held || phase == .locked {
            pill.model.levels = microphone.levels(9)
            if Date.now >= next {
                let samples = microphone.samples
                if samples.count > read + 3200 {
                    read = samples.count
                    let from = Date.now, text = await Speech.shared.read(samples, words: words)
                    guard mine == turn, phase != .idle else { return }
                    if let text, !text.isEmpty { pill.model.text = Self.tidy(text) }
                    // A long one takes longer: never more than a quarter of the time.
                    wait = max(0.25, Date.now.timeIntervalSince(from) * 4)
                }
                next = .now.addingTimeInterval(wait)
            }
            try? await Task.sleep(for: .milliseconds(32))
        }
    }

    private func finish() {
        phase = .writing
        let mine = turn
        Task {
            // The end of the last word is still on its way in.
            try? await Task.sleep(for: .milliseconds(128))
            let samples = microphone.samples
            await microphone.stop()
            let text = await Speech.shared.read(samples, words: Pref.dictationWords.value) ?? ""
            await Speech.shared.rest()
            guard mine == turn, phase == .writing else { return }
            phase = .idle; DictationState.isOn = false
            let tidy = Self.tidy(text)
            pill.hide()
            guard !tidy.isEmpty else { return }
            last = tidy
            await Typing.insert(Self.fitting(tidy))
        }
    }

    private func drop() {
        guard phase != .idle else { return }
        turn += 1; phase = .idle; DictationState.isOn = false
        letGo?.cancel(); letGo = nil
        pill.hide()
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

    /// With a space before it where it goes on from a word.
    @concurrent private nonisolated static func fitting(_ text: String) async -> String {
        guard let front = await MainActor.run(body: { NSWorkspace.shared.frontmostApplication?.processIdentifier }),
              let field = AXUIElement.application(front).element(kAXFocusedUIElementAttribute), let at: AXValue = field.value(kAXSelectedTextRangeAttribute) else { return text }
        var range = CFRange()
        guard AXValueGetValue(at, .cfRange, &range), range.location > 0 else { return text }
        var before = CFRange(location: range.location - 1, length: 1), found: CFTypeRef?
        guard let asked = AXValueCreate(.cfRange, &before),
              AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString, asked, &found) == .success, let c = (found as? String)?.first else { return text }
        return c.isWhitespace || "([{“‘\"'/@#-—".contains(c) ? text : " " + text
    }

    private func again() {
        guard !last.isEmpty else { return Toast.show("Nothing dictated yet", symbol: "mic") }
        let text = last
        Task { try? await Task.sleep(for: .milliseconds(64)); Typing.insert(text) }
    }

    static let commands: [Command] = [
        Command(id: "dictation.again", title: "Paste the last dictation", group: "Launcher", symbol: "mic.badge.plus", keywords: ["dictation", "voice", "speech"], setting: Pref.dictation,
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

/// The pill at the bottom of the screen while it listens: how loud he is and the words so far.
final class Pill {
    @Observable final class Model {
        var isShown = false
        var isLocked = false
        var text = ""
        var levels = [Float](repeating: 0, count: 9)
    }
    let model = Model()
    private var panel: OverlayPanel?

    func show() {
        let panel = self.panel ?? OverlayPanel(level: .popUpMenu) { PillView(model: model) }
        self.panel = panel
        (model.text, model.isLocked, model.levels) = ("", false, [Float](repeating: 0, count: 9))
        let room = (NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]).visibleFrame, size = CGSize(width: 640, height: 128)
        panel.ignoresMouseEvents = true
        panel.show(NSRect(x: room.midX - size.width / 2, y: room.minY, width: size.width, height: size.height))
        move(.quick) { model.isShown = true }
    }

    func hide() { move(.quick) { model.isShown = false } then: { [self] in if !model.isShown { panel?.orderOut(nil) } } }
}

struct PillView: View {
    var model: Pill.Model

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if model.isShown {
                HStack(spacing: 12) {
                    HStack(spacing: 3) {
                        ForEach(model.levels.indices, id: \.self) { n in
                            Capsule().fill(Color.bad).frame(width: 3, height: 4 + 20 * CGFloat(model.levels[n]))
                        }
                    }
                    .frame(height: 24).motion(.touch, value: model.levels)
                    if !model.text.isEmpty {
                        // Its end is what he has just said.
                        Text(model.text).type(.body).lineLimit(1).truncationMode(.head).frame(maxWidth: 448, alignment: .trailing).fixedSize(horizontal: false, vertical: true)
                    }
                    if model.isLocked { Image(systemName: "lock.fill").font(.system(.footnote)).foregroundStyle(Color.quiet) }
                }
                .foregroundStyle(Color.ink).padding(.horizontal, 20).frame(minHeight: 48).fixedSize(horizontal: true, vertical: false)
                .background(Color.raised.opacity(0.875), in: .capsule).glassEffect(.regular, in: .capsule)
                .motion(.quick, value: model.text.isEmpty).padding(.bottom, Space.x32).transition(.from(.bottom))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
