import AppKit
import SwiftUI
import Files

/// `Spotlight --check`: what can be checked without a screen, on invented data and a clipboard of its own. Only a
/// test copy runs it.
enum Check {
    private static var failed = 0

    private static func expect(_ what: String, _ good: Bool, _ note: @autoclosure () -> String = "") {
        print(good ? "ok    \(what)" : "FAIL  \(what)  \(note())")
        if !good { failed += 1 }
    }

    static func run() -> Int32 {
        guard !Store.isInstalled else { return 64 }
        setvbuf(stdout, nil, _IOLBF, 0)
        copying()
        secrets()
        log()
        importing()
        actions()
        returning()
        icons()
        opening()
        typos()
        print(failed == 0 ? "PASS" : "FAILED: \(failed)")
        return failed == 0 ? 0 : 1
    }

    // MARK: Copy

    private static func copying() {
        let model = LauncherModel()
        func copied(_ query: String, _ action: String) -> String {
            model.reset(to: [RootScreen.shared])
            model.setQuery(query)
            CLI.wait(upTo: 8) { model.pending == nil && (model.items.first?.rich as? Answer)?.value != "…" }
            Paste.board.clearContents()
            guard let item = model.items.first, let action = item.actions.first(where: { $0.title == action }) else { return "no \(action)" }
            _ = action.perform()
            return Paste.board.string(forType: .string) ?? "nothing"
        }
        RootScreen.shared.prepare()
        for (query, action, wanted) in [("12% of 80", "Copy answer", "9.6"), ("1200 * 1200", "Copy answer", "1,440,000"), ("1200 * 1200", "Copy number", "1440000"),
                                        ("5 mi in km", "Copy answer", "8.04672 km"), ("5 mi in km", "Copy number", "8.04672"), ("#ff5733", "Copy HEX", "#FF5733"),
                                        ("#ff5733", "Copy RGB", "rgb(255, 87, 51)"), ("#ff5733", "Copy HSL", "hsl(11, 100%, 60%)"), ("2026-12-25 + 1 day", "Copy number", "2026-12-26")] {
            let got = copied(query, action)
            expect("\(action) of “\(query)”", got == wanted, got)
        }
        for word in ["serendipity", "run", "iphone"] {
            let text = copied("define " + word, "Copy definition")
            expect("Copy Definition of “\(word)” is clean", text.count > 20 && !text.contains("▸") && !text.contains("<") && !text.contains("  \n") && !text.contains("❬"))
            print(text.split(separator: "\n", omittingEmptySubsequences: false).prefix(7).map { "      | " + $0 }.joined(separator: "\n"))
        }
    }

    // MARK: Return

    /// Finds one row at once and, a moment later, another that goes before it.
    private final class Slow: Screen {
        let title = "", settles: Bool
        var ran: [String] = []
        init(settles: Bool) { self.settles = settles }
        private func rows(_ names: [String]) -> [ResultSection] {
            [ResultSection(title: nil, items: names.map { name in
                Item(id: name, title: name, subtitle: "", icon: .symbol("circle"), actions: [LauncherAction("Run", symbol: "circle") { [weak self] in self?.ran.append(name); return .stay }], learns: false)
            })]
        }
        func results(for query: String, filter: String?) -> [ResultSection] { rows(["soon " + query]) }
        func isSettled(for query: String, _ results: [ResultSection]) -> Bool { settles }
        func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
            try? await Task.sleep(for: .milliseconds(256))
            return Task.isCancelled ? nil : rows(settles ? ["soon " + query, "late " + query] : ["late " + query, "soon " + query])
        }
    }

    /// What was typed decides what Return runs, however soon it is pressed.
    private static func returning() {
        func key(_ code: Int) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(code))!
        }
        func pressed(after wait: Double, settles: Bool = false, _ before: (LauncherModel) -> Void = { _ in }) -> [String] {
            let model = LauncherModel(), screen = Slow(settles: settles)
            model.reset(to: [screen])
            model.typed("a")
            CLI.wait(upTo: 4) { model.pending == nil }
            model.typed("ab")
            RunLoop.main.run(until: Date().addingTimeInterval(wait))
            before(model)
            _ = model.handle(key(36))
            if settles { return screen.ran }
            CLI.wait(upTo: 4) { model.pending == nil }
            RunLoop.main.run(until: Date().addingTimeInterval(0.032))
            return screen.ran
        }
        for wait in [0, 0.032, 0.128, 0.512] {
            let ran = pressed(after: wait)
            expect("Return \(Int(wait * 1000)) ms after a key runs what the text leads to, once", ran == ["late ab"], "\(ran)")
        }
        var ran = pressed(after: 0, settles: true)
        expect("A first row that is certain runs at once", ran == ["soon ab"], "\(ran)")
        ran = pressed(after: 0) { $0.search() }
        expect("Searched again meanwhile: the same", ran == ["late ab"], "\(ran)")
    }

    // MARK: Opening

    /// Which app a file opens in: the one chosen, for its ending if not for its kind, and for text nobody chose an app for, the text's.
    private static func opening() {
        let folder = folder("opening"), edit = "com.apple.TextEdit", look = "com.apple.Preview"
        func made(_ name: String, _ data: Data) -> URL { let url = folder.appendingPathComponent(name); try! data.write(to: url); return url }
        func opens(_ url: URL, _ choices: [[String: Any]]) -> String? { Opener.app(for: url, Opener.Choices(choices)).flatMap { Bundle(url: $0)?.bundleIdentifier } }
        let text: [String: Any] = ["LSHandlerContentType": "public.plain-text", "LSHandlerRoleAll": edit]
        for name in ["tides.lock", "tides.ts", ".env", "tides", "tides.conf"] {
            let got = opens(made(name, Data("let tide = 1\n".utf8)), [text])
            expect("\(name) is text and opens where text does", got == edit, got ?? "nowhere")
        }
        let cut = made("cut.lock", Data(repeating: 97, count: 4095) + Data("é and on".utf8))
        expect("A letter cut in two where reading stops is no matter", opens(cut, [text]) == edit)
        expect("What is no text and nobody opens, opens nowhere", opens(made("tides.zzqx", Data([0, 1, 2, 3])), [text]) == nil)
        let image = made("tides.png", Data([0x89, 0x50, 0x4E, 0x47, 0]))
        expect("A kind with an app chosen", opens(image, [text, ["LSHandlerContentType": "public.png", "LSHandlerRoleAll": edit]]) == edit)
        expect("An ending with an app chosen", opens(made("tides.zzqy", Data("x".utf8)), [text, ["LSHandlerContentTag": "zzqy", "LSHandlerContentTagClass": "public.filename-extension", "LSHandlerRoleAll": look]]) == look)
        expect("An app chosen that is gone is no choice", opens(image, [["LSHandlerContentType": "public.png", "LSHandlerRoleAll": "example.gone"]]) != nil)
        expect("A folder opens in Finder", opens(folder, [text]) == "com.apple.finder")
    }

    private static func typos() {
        for (typed, name) in [("sptoify", "Spotify"), ("calcluator", "Calculator"), ("calulator", "Calculator"), ("teh terminal", "The Terminal"), ("finderr", "Finder"), ("studoi", "Visual Studio Code")] {
            expect("“\(typed)” finds \(name)", Fuzzy.score(typed, name) >= 0.5, "\(Fuzzy.score(typed, name))")
        }
        expect("A slip counts for less than the letters themselves", Fuzzy.score("calx", "Calculator") < Fuzzy.score("calc", "Calculator") && Fuzzy.score("obq", "OBS") == 0)
    }

    // MARK: Icons

    /// An app's icon is there before anything asks for it, and drawn again when the app is updated.
    private static func icons() {
        let app = folder("icons").appendingPathComponent("Invented.app"), contents = app.appendingPathComponent("Contents"), plist = contents.appendingPathComponent("Info.plist")
        try! FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try! Data("<plist><dict/></plist>".utf8).write(to: plist)
        let kept = Store.folder("Icons").path
        func files() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: kept)) ?? []) }
        let before = files()
        expect("No icon before it is drawn", Icons.ready(app.path) == nil)
        CLI.wait { await Icons.prepare([app.path]) }
        let first = Icons.ready(app.path), drawn = files().subtracting(before)
        expect("Drawn ahead, and kept", first != nil && drawn.count == 1, "\(drawn)")
        CLI.wait { await Icons.prepare([app.path]) }
        expect("Not drawn twice", Icons.ready(app.path) === first)
        try! FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-86400)], ofItemAtPath: plist.path)
        CLI.wait { await Icons.prepare([app.path]) }
        let after = files().subtracting(before)
        expect("Drawn again after an update, the old one gone", Icons.ready(app.path) !== first && after.count == 1 && after != drawn, "\(after)")
        for name in after { try? FileManager.default.removeItem(atPath: kept + "/" + name) }
    }

    // MARK: Actions

    /// Each kind of row's menu, without showing it: every action is in it, runs its own work from the menu and from
    /// its key, and no two share a key.
    private static func actions() {
        let clip = ClipboardHistory.Clip(id: UUID(), kind: .link, text: "https://example.org", appName: "Notes", date: Date(), digest: "x")
        let app = Items.app(AppCatalog.App(path: "/System/Applications/Calculator.app", name: "Calculator", bundleID: nil, category: nil, names: []))
        for (name, item) in [("a clip", Items.clip(clip)), ("a file", Items.file("/usr/share/dict/words")), ("an app", app),
                             ("a command", Items.command(Commands.byID["window.leftHalf"]!))] {
            var ran: [String] = []
            let menu = Launcher.menu(for: item) { ran.append($0.title) }
            let entries = menu.items.filter { !$0.isSeparatorItem }
            for entry in entries { _ = entry.target?.perform(entry.action) }
            expect("Actions of \(name): all \(item.actions.count) in the menu, each runs", ran == item.actions.map(\.title) && entries.map(\.title) == ran, "\(ran)")
            let keys = entries.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }.filter { !$0.hasSuffix(" ") }
            expect("Their keys show and differ", Set(keys).count == keys.count && keys.count == item.actions.enumerated().filter { $0.offset == 0 || $0.element.key != nil }.count, "\(keys)")
        }
    }

    // MARK: Clipboard

    private static func folder(_ name: String) -> URL {
        let folder = Store.folder("check-" + name)
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: old) }
        return folder
    }

    private static func secrets() {
        let history = ClipboardHistory(folder: folder("secrets")), board = Paste.board
        func copy(_ text: String, marked type: String? = nil) {
            board.clearContents()
            board.setString(text, forType: .string)
            if let type { board.setData(Data(), forType: NSPasteboard.PasteboardType(type)) }
            history.poll()
        }
        history.poll()
        for type in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
                     "com.typeit4me.clipping", "de.petermaurer.TransientPasteboardType", "Pasteboard generator type", "com.apple.is-remote-clipboard"] {
            copy("secret \(type)", marked: type)
            expect("Not kept: marked \(type)", history.all.isEmpty)
        }
        copy("first"); copy("second"); copy("https://example.org/a"); copy("#ff5733"); copy("first")
        expect("Kept, newest first, a repeat moved up", history.all.map(\.text) == ["first", "#ff5733", "https://example.org/a", "second"], "\(history.all.map(\.text))")
        expect("Kinds", history.all.map(\.kind) == [.text, .color, .link, .text])
        history.togglePin(history.all[3])
        history.delete(history.all.first { $0.text == "first" }!)
        history.stop()
        let file = Store.folder("check-secrets").appendingPathComponent("clips.log")
        let raw = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        expect("A deleted clip's text leaves the disk", !raw.contains("first") && raw.contains("second") && !raw.contains("secret"))
        let mode = (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
        expect("Readable by you alone", mode == 0o600, String(mode, radix: 8))
        let again = ClipboardHistory(folder: Store.folder("check-secrets"))
        expect("Opened again: the same, the pin too", again.all.map(\.text) == ["second", "#ff5733", "https://example.org/a"], "\(again.all.map(\.text))")
        again.clear()
        again.stop()
        expect("Clear leaves pinned clips", again.all.map(\.text) == ["second"])
    }

    private static func sample(_ count: Int) -> [ClipboardHistory.Clip] {
        (0..<count).map { n in
            ClipboardHistory.Clip(id: UUID(), kind: n % 9 == 0 ? .link : .text, text: "clip \(n) with a \"quote\", a { brace and an é \u{1F600}\n" + String(repeating: "tide ", count: n % 40),
                                  appName: n % 3 == 0 ? "Notes" : nil, date: Date(timeIntervalSinceReferenceDate: (Date.timeIntervalSinceReferenceDate - Double(n)).rounded()), pinned: n % 50 == 0,
                                  recognized: n % 11 == 0 ? "words \(n)" : nil, digest: "\(n)")
        }
    }

    private static func log() {
        let folder = folder("log"), file = folder.appendingPathComponent("clips.log"), clips = sample(300)
        let first = ClipLog(folder)
        for clip in clips { first.put(clip) }
        first.settle()
        let whole = try! Data(contentsOf: file)
        // Cut off anywhere, as a crash would: every line before the cut is there.
        var good = true
        for cut in stride(from: 0, to: whole.count, by: max(1, whole.count / 97)) {
            try! whole.prefix(cut).write(to: file)
            let lines = whole.prefix(cut).filter { $0 == 10 }.count
            // One more when only its line break was cut.
            good = good && (lines...lines + 1).contains(ClipLog(folder).load().count)
        }
        expect("Cut off at 97 places: only the line cut is lost", good)
        try! whole.write(to: file)
        let log = ClipLog(folder)
        _ = log.load()
        for clip in clips.suffix(200) { log.expire([clip.id]) }
        log.settle()
        expect("Expired clips are out of the file within 64", ClipLog(folder).load().count == 100 && (try! Data(contentsOf: file)).count < whole.count)
        let texts = ClipText()
        expect("Search: case and accents aside, in a picture's words, in the app's name",
               texts.matching(clips, "CLIP 7 ").count == 1 && texts.matching(clips, "an e").count == 300 && texts.matching(clips, "words 22").count == 2 && texts.matching(clips, "notes").count == 100,
               "\(texts.matching(clips, "CLIP 7 ").count) \(texts.matching(clips, "an e").count) \(texts.matching(clips, "words 22").count) \(texts.matching(clips, "notes").count)")
    }

    // MARK: What the app before this one kept

    private static func importing() {
        let folder = folder("import"), old = folder.appendingPathComponent("history.json"), new = folder.appendingPathComponent("clips.log"), clips = sample(500)
        let data = try! JSONEncoder().encode(clips)
        try! data.write(to: old)
        // As if stopped half way through writing.
        try! Data("half".utf8).write(to: folder.appendingPathComponent("clips.log.part"))
        let history = ClipboardHistory(folder: folder)
        let there = history.all
        expect("All 500 clips come over, pins first", there.count == 500 && there.prefix(10).allSatisfy(\.pinned) && Set(there.map(\.id)) == Set(clips.map(\.id)))
        expect("Texts, dates and words in pictures are the same", Dictionary(uniqueKeysWithValues: there.map { ($0.id, "\($0.text ?? "")\($0.date)\($0.recognized ?? "")") })
               == Dictionary(uniqueKeysWithValues: clips.map { ($0.id, "\($0.text ?? "")\($0.date)\($0.recognized ?? "")") }))
        expect("The old file stays to go back to", FileManager.default.fileExists(atPath: old.path))
        history.delete(there[200])
        history.stop()
        expect("Until something is deleted", !FileManager.default.fileExists(atPath: old.path))
        try! data.write(to: old)
        expect("Not imported twice", ClipboardHistory(folder: folder).all.count == 499)
        var least = 500, good = true
        for part in 1..<64 {
            let cut = data.count * part / 64
            let found = Import.read(data.prefix(cut))
            least = min(least, found.count - 500 * part / 64)
            good = good && zip(found, clips).allSatisfy { $0.id == $1.id }
        }
        expect("Cut short at 63 places: every clip before the cut", good && least > -40, "\(least)")
        var hurt = data
        hurt.replaceSubrange(data.count / 2..<data.count / 2 + 20, with: Data(repeating: 0x21, count: 20))
        expect("Twenty bytes damaged: all but a few", Import.read(hurt).count >= 240, "\(Import.read(hurt).count)")
        try? FileManager.default.removeItem(at: new)
        try! Data("[]".utf8).write(to: old)
        expect("An empty history", ClipboardHistory(folder: folder).all.isEmpty)

        // Ranking, aliases and favorites are read where they are; a damaged file isn't written over.
        let memory = Store.url("check.json")
        try! Data(#"{"usage":{"app:/Applications/A.app":{"count":3,"last":800000000,"words":{"a":3}}},"aliases":{"app:x":"x"},"favorites":["app:x"],"hidden":[]}"#.utf8).write(to: memory)
        let state = Store.load(LauncherMemory.State.self, from: "check.json")
        expect("What the launcher learned", state?.usage["app:/Applications/A.app"]?.count == 3 && state?.aliases["app:x"] == "x" && state?.favorites == ["app:x"])
        try! Data(#"{"usage":{"app"#.utf8).write(to: memory)
        expect("A damaged one is put aside, not lost", Store.load(LauncherMemory.State.self, from: "check.json") == nil && FileManager.default.fileExists(atPath: memory.path + ".damaged"))
        try? FileManager.default.removeItem(atPath: memory.path + ".damaged")
        // Every kind of setting, as the app before wrote it.
        for key in Pref.all { Pref.store.set(key.initialObject, forKey: key.key) }
        Pref.store.set(250, forKey: "clipboard.limit"); Pref.store.set(["~/Work"], forKey: "files.scopes"); Pref.store.set("1048576:49", forKey: "shortcut.launcher.open")
        expect("Settings are read as they were", Pref.clipboardLimit.value == 250 && Pref.filesScopes.value == ["~/Work"] && Commands.byID["launcher.open"]?.shortcut?.description == "⌘Space")
        Pref.store.set("not a number", forKey: "clipboard.limit")
        expect("A setting of the wrong kind falls back", Pref.clipboardLimit.value == 1000)
        Pref.store.removePersistentDomain(forName: "network.aza.spotlight.lab")
    }
}

/// `--answers <calc|root|fuzzy> <file of searches> [names]`: what each search gives, a line of JSON each, to set beside
/// what another version gives.
enum Answers {
    static func run(_ arguments: [String]) {
        func lines(_ path: String) -> [String] { ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func emit(_ value: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
            FileHandle.standardOutput.write(data + Data("\n".utf8))
        }
        let searches = lines(arguments[1])
        switch arguments[0] {
        case "calc":
            for query in searches {
                let start = DispatchTime.now().uptimeNanoseconds, result = Calculator.evaluate(query)
                emit(["q": query, "ms": [Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6],
                      "r": result.map { [$0.value, $0.question, $0.plain, $0.label, "\($0.isPending)"] } ?? []])
            }
        case "fuzzy":
            let names = lines(arguments[2]).map(Fuzzy.Name.init)
            for query in searches { let typed = Fuzzy.Query(query); emit(["q": query, "s": names.map { Fuzzy.score(typed, $0) }]) }
        default:
            CLI.loadCatalogs()
            RootScreen.shared.prepare()
            for query in searches {
                let sections = RootScreen.shared.results(for: query, filter: nil)
                emit(["q": query, "r": sections.flatMap { s in s.items.map { [s.title ?? "", $0.id, $0.title, ($0.rich as? Answer)?.value ?? ""] } }])
            }
        }
    }
}

/// `--check-cards`: windows closing and opening while ⌘Tab's cards are on screen, many times over, in a panel off every
/// display. On 25 December one window closing at the wrong moment ended the whole app.
enum CardCheck {
    static func run() -> Int32 {
        guard !Store.isInstalled else { return 64 }
        setvbuf(stdout, nil, _IOLBF, 0)
        let stage = CardStage()
        let panel = OverlayPanel { CardStageView(stage: stage) }
        var state: UInt64 = 25
        func next(_ n: Int) -> Int { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Int(state % UInt64(n)) }
        func set(_ ids: [Int]) {
            let grid = CardGrid.fit(ids.count, in: CGSize(width: 1500, height: 840)), size = CardStage.slabSize(ids.count, grid)
            stage.set(ids.map { CardStage.Entry(id: $0, window: nil, icon: nil, title: "Window \($0)") }, grid: grid,
                      slab: CGRect(x: 800 - size.width / 2, y: 450 - size.height / 2, width: size.width, height: size.height), moving: true)
        }
        func turn() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            panel.contentView?.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
        }
        var ids = Array(1...20), fresh = 21, closed = 0
        set(ids)
        panel.setFrame(NSRect(origin: Unseen.origin, size: CGSize(width: 1600, height: 900)), display: true)
        Unseen.open(panel)
        turn()
        for round in 0..<4096 {
            // Mostly windows closing, one or several, as quitting an app does; the selection moves meanwhile.
            for _ in 0...next(4) where ids.count > 1 { ids.remove(at: next(ids.count)); closed += 1 }
            stage.selected = stage.entries.isEmpty ? nil : stage.entries[next(stage.entries.count)].id
            set(ids)
            if ids.count < 4 { for _ in 0..<(8 + next(16)) { ids.append(fresh); fresh += 1 }; if round % 2 == 0 { turn() }; set(ids) }
            turn()
        }
        panel.orderOut(nil)
        print("PASS: \(closed) windows closed under the cards")
        return 0
    }
}

/// `--check-page`: the definition page while another word is typed, and its lines become fewer under what is drawn.
enum PageCheck {
    @Observable final class Shown { var page: Definitions.Page; init(_ page: Definitions.Page) { self.page = page } }

    static func run() -> Int32 {
        guard !Store.isInstalled else { return 64 }
        setvbuf(stdout, nil, _IOLBF, 0)
        struct Host: View { let shown: Shown; var body: some View { DefinitionView(page: shown.page) } }
        var state: UInt64 = 25
        func next(_ n: Int) -> Int { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return Int(state % UInt64(n)) }
        func page(_ n: Int) -> Definitions.Page {
            let entries = (0...next(4)).map { e in
                Definitions.Entry(word: "word \(n)", source: "Dictionary \(e)", groups: (0..<next(4)).map { g in
                    Definitions.Group(part: "part \(g)", senses: (0..<next(40)).map { Definitions.Sense(number: "\($0)", text: "sense \($0) of \(n)", senses: next(5) == 0 ? [Definitions.Sense(text: "under it")] : []) })
                }, sections: next(3) == 0 ? [Definitions.Section(title: "Origin", text: "from \(n)")] : [])
            }
            return Definitions.Page(word: "word \(n)", entries: entries)
        }
        let shown = Shown(page(0)), panel = OverlayPanel { Host(shown: shown) }
        panel.setFrame(NSRect(origin: Unseen.origin, size: CGSize(width: 680, height: 460)), display: true)
        Unseen.open(panel)
        for n in 1...4096 {
            shown.page = page(n)
            if next(4) == 0 { shown.page = page(n + 5000) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            panel.contentView?.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush()
        }
        panel.orderOut(nil)
        print("PASS: 4,096 words shown one after another")
        return 0
    }
}
