import AppKit
import ApplicationServices
import AzaSystem
import Carbon.HIToolbox
import SwiftUI

/// Looks over what he writes in any app and underlines what's misspelled or not meant. Nothing changes until he says so: a press
/// on what's offered, or one shortcut for the sentence.
final class Proofreader: Feature {
    static let shared = Proofreader()
    let setting = Pref.spelling

    struct Mark { let mistake: Mistake; /** In the whole field. */ let range: NSRange; var place: CGRect? }

    private var observer: AXObserver?, watched: AXUIElement?, pid: pid_t = 0, isBrowser = false
    private var activation: NSObjectProtocol?
    private var checking: Task<Void, Never>?, placing: Task<Void, Never>?, watching: Timer?
    private var monitors: [Any] = []
    private var seen: Field.Seen?
    private var marks: [Mark] = []
    /// Paragraphs looked over already.
    private var known: [String: [Mistake]] = [:]
    private let lines = Underlines(), bubble = Bubble()

    // MARK: Following him

    func start() {
        activation = NSWorkspace.shared.notificationCenter.observe(NSWorkspace.didActivateApplicationNotification) { [weak self] _ in self?.follow() }
        bubble.onPick = { [weak self] mark, word in self?.fix([(mark, word)]) }
        bubble.onIgnore = { [weak self] mark in
            let word = mark.mistake.word.lowercased()
            if !Pref.spellingKnown.value.contains(word) { Pref.spellingKnown.value += [word] }
            self?.known.removeAll(); self?.check(after: 0)
        }
        follow()
    }

    func stop() {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil; leave(); known.removeAll()
        Task { await Field.shared.close(); await Judge.shared.free() }
    }

    func refresh() { known.removeAll(); follow() }

    /// Apps in which words are not for reading: terminals, code, passwords.
    static let never: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "dev.warp.Warp-Stable", "org.alacritty", "com.github.wez.wezterm", "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92",
                                     "dev.zed.Zed", "com.sublimetext.4", "com.panic.Nova", "com.apple.keychainaccess", "com.apple.Passwords", "com.1password.1password", "com.bitwarden.desktop", "me.proton.pass.electron", "me.proton.pass.catalyst", "com.apple.systempreferences", "com.apple.finder"]

    private func leave() {
        checking?.cancel(); hide(); marks = []; seen = nil
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        (observer, watched, pid) = (nil, nil, 0)
    }

    private func follow() {
        leave()
        guard Store.isInstalled, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let id = app.bundleIdentifier ?? ""
        guard !Self.never.contains(id), !id.hasPrefix("com.jetbrains."), !Pref.spellingIgnored.value.contains(id) else { return }
        pid = app.processIdentifier
        let me = Unmanaged.passUnretained(self).toOpaque()
        var made: AXObserver?
        guard AXObserverCreate(pid, { _, _, name, me in
            guard let me else { return }
            let name = name as String
            MainActor.assumeIsolated { Unmanaged<Proofreader>.fromOpaque(me).takeUnretainedValue().heard(name) }
        }, &made) == .success, let made else { return }
        observer = made
        let element = AXUIElement.application(pid)
        AXObserverAddNotification(made, element, kAXFocusedUIElementChangedNotification as CFString, me)
        for name in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXFocusedWindowChangedNotification] { AXObserverAddNotification(made, element, name as CFString, me) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .commonModes)
        let pid = pid, web = app.bundleURL.flatMap(Field.web)
        isBrowser = web == .browser
        Task {
            if let web { await Field.shared.open(pid, web) }
            await enter()
            // A page takes a while to say what is in it, and doesn't call when it's ready.
            for _ in 0..<(web == nil ? 0 : 32) where watched == nil && pid == self.pid { try? await Task.sleep(for: .milliseconds(256)); if watched == nil, pid == self.pid { await enter() } }
        }
    }

    /// The field that has the keyboard now.
    private func enter() async {
        let pid = pid
        let field = await Field.shared.focused(pid, inPage: isBrowser)
        guard pid == self.pid, let observer else { return }
        if let field, let watched, CFEqual(field, watched) { return }
        let me = Unmanaged.passUnretained(self).toOpaque()
        if let watched { for name in [kAXValueChangedNotification, kAXSelectedTextChangedNotification] { AXObserverRemoveNotification(observer, watched, name as CFString) } }
        hide(); marks = []; seen = nil; watched = field
        guard let field else { return }
        for name in [kAXValueChangedNotification, kAXSelectedTextChangedNotification] { AXObserverAddNotification(observer, field, name as CFString, me) }
        check(after: 256)
    }

    private func heard(_ name: String) {
        switch name {
        case kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification: hide(); Task { await enter() }
        case kAXValueChangedNotification: bubble.hide(); lines.fade(); check(after: 320)
        case kAXSelectedTextChangedNotification: if checking == nil { check(after: 320) }
        default: place(after: 128)
        }
    }

    // MARK: Looking it over

    private func check(after wait: Int) {
        checking?.cancel()
        checking = Task {
            defer { if !Task.isCancelled { checking = nil } }
            guard (try? await Task.sleep(for: .milliseconds(wait))) != nil, let field = watched, let now = await Field.shared.read(field), !Task.isCancelled else { return }
            let found = await look(now)
            guard !Task.isCancelled, watched.map({ CFEqual($0, field) }) == true else { return }
            (seen, marks) = (now, found)
            place(after: 0)
        }
    }

    private func look(_ now: Field.Seen) async -> [Mark] {
        let text = now.text as NSString, caret = now.caret - now.from, right = Set(Pref.spellingKnown.value.map { $0.lowercased() } + Pref.dictationWords.value.flatMap { $0.lowercased().split(separator: " ").map(String.init) })
        var parts: [NSRange] = [], at = 0
        while at < text.length { let line = text.paragraphRange(for: NSRange(location: at, length: 0)); if line.length > 2 { parts.append(line) }; at = max(at + 1, line.location + line.length) }
        // Those near the caret: what he is writing, not the whole of a book.
        func far(_ range: NSRange) -> Int { caret < range.location ? range.location - caret : max(0, caret - range.location - range.length) }
        parts = Array(parts.sorted { far($0) < far($1) }.prefix(12))
        var out: [Mark] = []
        for part in parts where part.length < 2048 {
            let said = text.substring(with: part), isHere = NSLocationInRange(caret, NSRange(location: part.location, length: part.length + 1))
            var found = isHere ? nil : known[said]
            if found == nil {
                found = await Speller.check(said, known: right, upTo: isHere && !now.isSelecting ? caret - part.location : nil)
                guard !Task.isCancelled else { return [] }
                if known.count > 256 { known.removeAll() }
                if !isHere { known[said] = found }
            }
            out += (found ?? []).map { Mark(mistake: $0, range: NSRange(location: now.from + part.location + $0.range.location, length: $0.range.length), place: nil) }
        }
        return out.sorted { $0.range.location < $1.range.location }
    }

    // MARK: Showing it

    private func place(after wait: Int) {
        placing?.cancel()
        if wait > 0 { lines.hide(); bubble.hide() }
        guard !marks.isEmpty, let field = watched else { return hide() }
        placing = Task {
            if wait > 0 { guard (try? await Task.sleep(for: .milliseconds(wait))) != nil else { return } }
            var places = await Field.shared.places(field, marks.map(\.range))
            // A page that has only just been asked knows its words before it knows where they are.
            for _ in 0..<16 where places.allSatisfy({ $0 == nil }) { guard (try? await Task.sleep(for: .milliseconds(256))) != nil else { return }; places = await Field.shared.places(field, marks.map(\.range)) }
            guard !Task.isCancelled, places.count == marks.count else { return }
            for n in marks.indices { marks[n].place = places[n] }
            lines.show(marks.compactMap(\.place))
            guard marks.contains(where: { $0.place != nil }) else { return }
            if monitors.isEmpty, Store.isInstalled {
                monitors = [NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] _ in self?.place(after: 160) },
                            NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in self?.pointed() }].compactMap(\.self)
            }
            // Text that moved without telling: the first and last are looked for now and then.
            watching = watching ?? .onMain(every: 0.5, tolerance: 0.25) { [weak self] in self?.look() }
        }
    }

    private func look() {
        let shown = marks.filter { $0.place != nil }
        guard let first = shown.first, let last = shown.last, let field = watched, checking == nil else { return }
        Task {
            let now = await Field.shared.places(field, [first.range, last.range])
            if now[0] != first.place || now[1] != last.place { place(after: 16) }
        }
    }

    private func hide() {
        placing?.cancel(); lines.hide(); bubble.hide(); watching?.invalidate(); watching = nil
        monitors.forEach(NSEvent.removeMonitor); monitors = []
    }

    private func pointed() {
        let at = NSEvent.mouseLocation
        if let mark = marks.first(where: { $0.place.map { $0.flipped.insetBy(dx: -2, dy: -4).contains(at) } ?? false }), let place = mark.place { bubble.offer(mark, over: place.flipped) } else { bubble.left(at) }
    }

    // MARK: Putting it right

    /// The shortcut: the sentence he is in, or the nearest one with something wrong; or what is selected, where a field can't be read.
    func fixSentence() {
        Task {
            if let field = watched, let now = await Field.shared.read(field), !now.isSelecting {
                checking?.cancel()
                let found = await look(now)
                (seen, marks) = (now, found)
                guard !found.isEmpty else { lines.hide(); return Toast.show("No mistakes found", symbol: "checkmark") }
                let text = now.text as NSString, caret = now.caret - now.from
                let near = found.min { abs($0.range.location - now.caret) < abs($1.range.location - now.caret) }!
                var sentence = Self.sentence(text, min(caret, max(0, text.length - 1)))
                if !found.contains(where: { NSLocationInRange($0.range.location - now.from, sentence) }) { sentence = Self.sentence(text, near.range.location - now.from) }
                return fix(found.filter { NSLocationInRange($0.range.location - now.from, sentence) }.map { ($0, $0.mistake.instead[0]) })
            }
            guard let said = await Typing.selection() else { return Toast.show("Select some text first", symbol: "text.cursor") }
            let found = await Speller.check(said, known: Set(Pref.spellingKnown.value))
            guard !found.isEmpty else { return Toast.show("No mistakes found", symbol: "checkmark") }
            var out = said as NSString
            for one in found.reversed() { out = out.replacingCharacters(in: one.range, with: one.instead[0]) as NSString }
            Typing.insert(out as String)
        }
    }

    private static func sentence(_ text: NSString, _ at: Int) -> NSRange {
        var out = NSRange(location: 0, length: text.length)
        text.enumerateSubstrings(in: text.paragraphRange(for: NSRange(location: max(0, at), length: 0)), options: [.bySentences, .substringNotRequired]) { _, _, whole, stop in if NSLocationInRange(at, whole) { out = whole; stop.pointee = true } }
        return out
    }

    /// From the last to the first, so none moves another; then the caret goes back to where it was in the words.
    private func fix(_ all: [(Mark, String)]) {
        guard let field = watched, let seen else { return }
        hide(); checking?.cancel()
        let caret = seen.caret
        Task {
            var moved = 0
            for (mark, word) in all.sorted(by: { $0.0.range.location > $1.0.range.location }) {
                switch await Field.shared.replace(field, mark.range, mark.mistake.word, word) {
                case .done: break
                case .typed:
                    Typing.insert(word)
                    // Not on to the next before this one stands: what is typed goes wherever the caret is by then.
                    guard await Field.shared.stands(field, word, at: mark.range.location) else { marks = []; return check(after: 256) }
                case .gone: continue
                }
                if mark.range.location < caret { moved += word.utf16.count - mark.range.length }
            }
            await Field.shared.select(field, max(0, caret + moved))
            marks = []; check(after: 64)
        }
    }

    static let commands: [Command] = [
        Command(id: "spelling.fix", title: "Fix spelling in this sentence", group: "Launcher", symbol: "textformat.abc.dottedunderline", keywords: ["spell check", "correct", "typo", "proofread"], defaultShortcut: Shortcut(key: UInt16(kVK_ANSI_Semicolon), [.control]),
                setting: Pref.spelling, run: { Launcher.shared.close(); shared.fixSentence() }),
    ]
}

/// The lines under the words: a clear window over the screen that lets everything through.
final class Underlines {
    private var panel: NSPanel?
    private let layer = CAShapeLayer()

    func show(_ places: [CGRect]) {
        guard !places.isEmpty, let screen = NSScreen.screens.first(where: { $0.frame.intersects(places[0].flipped) }) else { return hide() }
        let panel = self.panel ?? OverlayPanel(level: .floating) { Color.clear }
        if self.panel == nil {
            panel.contentView?.wantsLayer = true
            layer.fillColor = nil; layer.lineWidth = 2; layer.lineCap = .round
            panel.contentView?.layer?.addSublayer(layer)
            panel.ignoresMouseEvents = true
            self.panel = panel
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        panel.setFrame(screen.frame, display: false)
        layer.frame = CGRect(origin: .zero, size: screen.frame.size)
        layer.strokeColor = NSColor.systemOrange.cgColor
        layer.path = Self.path(places.map { $0.flipped.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) })
        layer.opacity = 1
        CATransaction.commit()
        panel.orderFrontRegardless()
    }
    static func path(_ places: [CGRect]) -> CGPath {
        let path = CGMutablePath()
        for place in places { path.move(to: CGPoint(x: place.minX + 1, y: place.minY - 0.5)); path.addLine(to: CGPoint(x: place.maxX - 1, y: place.minY - 0.5)) }
        return path
    }
    /// While he types, what is under the words may be moving: they step back at once.
    func fade() { layer.opacity = 0 }
    func hide() { panel?.orderOut(nil) }
}

/// What a word could be, over it, while the pointer is there.
final class Bubble {
    @Observable final class Model { var mark: Proofreader.Mark?; var isShown = false }
    var onPick: (Proofreader.Mark, String) -> Void = { _, _ in }, onIgnore: (Proofreader.Mark) -> Void = { _ in }
    private let model = Model()
    private var panel: OverlayPanel?, over = CGRect.zero, waiting: Task<Void, Never>?, leaving: Task<Void, Never>?

    func offer(_ mark: Proofreader.Mark, over place: CGRect) {
        leaving?.cancel(); leaving = nil
        guard place != over || panel?.isVisible != true, waiting == nil || place != over else { return }
        over = place; waiting?.cancel()
        waiting = Task {
            guard (try? await Task.sleep(for: .milliseconds(160))) != nil else { return }
            let panel = self.panel ?? OverlayPanel(level: .popUpMenu) { BubbleView(model: model, pick: { [weak self] in self?.onPick($0, $1); self?.hide() }, ignore: { [weak self] in self?.onIgnore($0); self?.hide() }) }
            self.panel = panel
            model.mark = mark
            let size = BubbleView.size(mark), screen = NSScreen.containing(place.center)?.visibleFrame ?? place
            // Over the word, or under it where there's no room.
            let y = place.maxY + 4 + size.height < screen.maxY ? place.maxY + 4 : place.minY - 6 - size.height
            panel.show(NSRect(x: min(max(place.minX - 8, screen.minX + 4), screen.maxX - size.width - 4), y: y, width: size.width, height: size.height))
            move(.touch) { model.isShown = true }
        }
    }

    /// The pointer is elsewhere: on its way to the bubble, or gone.
    func left(_ at: NSPoint) {
        guard panel?.isVisible == true else { waiting?.cancel(); waiting = nil; return }
        if panel!.frame.insetBy(dx: -4, dy: -8).contains(at) { leaving?.cancel(); leaving = nil; return }
        if leaving == nil { leaving = Task { guard (try? await Task.sleep(for: .milliseconds(256))) != nil else { return }; hide() } }
    }

    func hide() { waiting?.cancel(); leaving?.cancel(); (waiting, leaving, over) = (nil, nil, .zero); model.isShown = false; panel?.orderOut(nil) }
}

struct BubbleView: View {
    var model: Bubble.Model
    let pick: (Proofreader.Mark, String) -> Void, ignore: (Proofreader.Mark) -> Void
    private static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

    static func size(_ mark: Proofreader.Mark) -> CGSize {
        let words = mark.mistake.instead.prefix(3).reduce(0.0) { $0 + ($1 as NSString).size(withAttributes: [.font: font]).width + 21 }
        return CGSize(width: words.rounded(.up) + 28 + 12, height: 34)
    }

    var body: some View {
        if let mark = model.mark {
            HStack(spacing: 1) {
                ForEach(Array(mark.mistake.instead.prefix(3).enumerated()), id: \.offset) { n, word in Choice(first: n == 0, help: "Change to “\(word)”") { pick(mark, word) } label: { Text(word).font(Font(Self.font)).fixedSize() } }
                Choice(first: false, help: "Leave “\(mark.mistake.word)” alone from now on") { ignore(mark) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.quiet) }  // aza: a small cross
            }
            .padding(4).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.raised.opacity(0.875), in: .rect(cornerRadius: 11, style: .continuous))  // aza: a corner round its choices
            .modifier(PanelGlass(radius: 11))
            .opacity(model.isShown ? 1 : 0)
        }
    }

    private struct Choice<Label: View>: View {
        let first: Bool, help: String, act: () -> Void
        @ViewBuilder let label: Label
        @State private var over = false
        init(first: Bool, help: String, act: @escaping () -> Void, @ViewBuilder label: () -> Label) { (self.first, self.help, self.act) = (first, help, act); self.label = label() }
        var body: some View {
            Button(action: act) { label.padding(.horizontal, 10).frame(maxHeight: .infinity).foregroundStyle(Color.ink).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.primary.opacity(over ? 0.16 : first ? 0.08 : 0))).contentShape(Rectangle()) }  // aza: a corner inside another
                .buttonStyle(.plain).help(help).onHover { over = $0 }
        }
    }
}
