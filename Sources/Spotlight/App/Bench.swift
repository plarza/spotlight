import SwiftUI
import AppKit
import Carbon.HIToolbox
import Darwin
import Private
import Synchronization

/// `Spotlight --bench`: times the launcher's search and drawing, and reports
/// the memory and CPU it took, then exits. The same run on two builds shows
/// what a change did. Reads settings and history, never writes them.
enum Bench {
    static func run() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let started = cpuSeconds()
        let wallStart = Date()

        // Catalogs, as the launcher builds them when it first opens.
        CLI.loadCatalogs()
        report("ready.apps_ms", Date().timeIntervalSince(wallStart) * 1000)
        let root = RootScreen.shared
        if let flag = CommandLine.arguments.firstIndex(of: "--ocr") {
            // Reading the text in a picture, as Capture Text does: the first
            // time in this process, then again.
            let url = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
            guard let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            var text = ""
            report("ocr.first_ms", time { text = CLI.wait { await TextRecognizer.shared.text(in: image, fast: false) } })
            report("ocr.again_ms", time { text = CLI.wait { await TextRecognizer.shared.text(in: image, fast: false) } })
            report("ocr.chars", Double(text.count))
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--webp") {
            // A picture, encoded as an area screenshot is, lossless and at 80%, into <file> and <file>.q80.webp.
            guard CommandLine.arguments.indices.contains(flag + 2),
                  let still = NSImage(contentsOfFile: CommandLine.arguments[flag + 2])?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return }
            let file = CommandLine.arguments[flag + 1]
            for lossless in [true, false] {
                var data: Data?
                report("webp.\(lossless ? "lossless" : "q80")_ms", time { data = WebP.encode(still, lossless: lossless, quality: 80) })
                report("webp.\(lossless ? "lossless" : "q80")_kb", Double(data?.count ?? 0) / 1024)
                try? data?.write(to: URL(fileURLWithPath: lossless ? file : file + ".q80.webp"))
            }
            return
        }
        // What dictation shows in the launcher, and a word explained.
        if let flag = CommandLine.arguments.firstIndex(of: "--voice") {
            let (model, _, shot) = offscreen(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
            NSApp.appearance = NSAppearance(named: CommandLine.arguments.last == "dark" ? .darkAqua : .aqua)
            let history = Transcripts.shared
            history.clear(); Pref.dictationSound.value = true
            for text in ["Can you move the meeting to Thursday at 3 and tell Plaza that the new build is ready? I also need 12 copies of the lease.", "Pick up milk, eggs and the good bread on the way home.", "The kettle had boiled twice before anyone noticed."] { history.add(text, [Float](repeating: 0, count: 140_000), app: "Notes") }
            Pref.dictationSound.value = false
            for (name, screen) in [("models", ModelsScreen() as Screen), ("history", TranscriptsScreen()), ("settings", SettingsScreen(.dictation))] { model.reset(to: [RootScreen.shared, screen]); model.search(select: .first); shot(name) }
            model.reset(to: [RootScreen.shared, ModelsScreen()]); model.choose(filter: "Multilingual"); shot("models-multilingual")
            model.reset(to: [RootScreen.shared]); model.setQuery("define hello"); CLI.wait(upTo: 8) { model.pending == nil }; shot("define")
            for item in [model.items[0], Items.file("/usr/share/dict/words"), TranscriptsScreen.item(history.all[0]), ModelsScreen.item(SpeechModel.all[0])] {
                print(item.title.prefix(32), "→", Launcher.menu(for: item) { _ in }.items.map { $0.isSeparatorItem ? "|" : $0.title + ($0.submenu.map { " ▸ [" + $0.items.map(\.title).joined(separator: ", ") + "]" } ?? "") }.joined(separator: ", "))
            }
            history.clear()
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--motion") {
            motion(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
            return
        }
        if CommandLine.arguments.contains("--heavy") {
            heavy()
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--render") {
            render(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--review") {
            review(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--drive") {
            drive(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--showcase") {
            showcase(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
            return
        }
        report("ready.prepare_ms", time { root.prepare() })
        // Each later opening of the launcher prepares again.
        var opens: [Double] = []
        for _ in 0..<10 { opens.append(time { root.prepare(); _ = root.results(for: "", filter: nil) }) }
        report("ready.reopen_ms", median(opens))
        report("ready.cpu_s", cpuSeconds() - started)
        report("ready.footprint_mb", footprintMB())

        // The root search, each query typed as a whole, many times.
        let queries = ["s", "sa", "saf", "safari", "settings", "system settings", "finder", "fin", "term", "vsc",
                       "12% of 80", "5 ft 11 in in cm", "time in tokyo", "define serendipity", "serendipity", "#ff5733",
                       "quit safari", ":heart", "clip the", "~/Downloads/", "github.com", "left half", "focus follows",
                       "readme", "spotlight readme", "awake 2h"]
        var all: [Double] = []
        for query in queries {
            _ = root.results(for: query, filter: nil)  // warm
            var times: [Double] = []
            for _ in 0..<15 { times.append(time { _ = root.results(for: query, filter: nil) }) }
            all += times
            report("search.root[\(query)]_ms", median(times))
        }
        report("search.root.median_ms", median(all))
        report("search.root.p95_ms", percentile(all, 0.95))
        report("search.root.total_ms", all.reduce(0, +))

        // Other screens.
        func screen(_ name: String, _ make: () -> Screen, _ queries: [String]) {
            let screen = make()
            var times: [Double] = []
            for query in queries {
                _ = screen.results(for: query, filter: nil)
                for _ in 0..<5 { times.append(time { _ = screen.results(for: query, filter: nil) }) }
            }
            report("search.\(name).median_ms", median(times))
            report("search.\(name).total_ms", times.reduce(0, +))
        }
        screen("settings", { SettingsScreen() }, ["", "g", "gap", "focus", "shortcut", "clipboard"])
        screen("settings.sections", { SettingsScreen(.launcher) }, [""])
        screen("clipboard", { ClipboardScreen() }, ["", "a", "http", "the"])
        screen("emoji", { EmojiScreen() }, ["", "heart", "happy", "quirky", "fire"])
        screen("apps", { AppsScreen() }, ["", "s", "code"])
        report("search.footprint_mb", footprintMB())

        // Drawing: a launcher panel off screen, typed into key by key.
        let model = LauncherModel()
        let panel = LauncherPanel(model: model)
        panel.alphaValue = 0
        Unseen.open(panel)
        model.reset(to: [RootScreen.shared])
        model.search()
        draw(panel)
        func type(_ text: String) -> [Double] {
            var times: [Double] = []
            for end in text.indices {
                let prefix = String(text[...end])
                times.append(time { model.typed(prefix); draw(panel) })
            }
            times.append(time { model.typed(""); draw(panel) })
            return times
        }
        var typing: [Double] = [], slow: [(Double, String)] = []
        for word in ["safari", "settings", "system settings", "12% of 80", "define serendipity", "good morning in spanish", "finder", "readme"] {
            let times = type(word)
            typing += times
            slow += times.enumerated().map { ($0.element, $0.offset < word.count ? String(word.prefix($0.offset + 1)) : word + ", cleared") }
        }
        for (time, key) in slow.sorted(by: { $0.0 > $1.0 }).prefix(8) { report("draw.slow[\(key)]_ms", time) }
        report("draw.typing.median_ms", median(typing))
        report("draw.typing.p95_ms", percentile(typing, 0.95))
        report("draw.typing.total_ms", typing.reduce(0, +))

        // Moving through settings: open, go down, open a section, back.
        var moving: [Double] = []
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_DownArrow))!
        for _ in 0..<3 {
            moving.append(time { model.push(SettingsScreen()); draw(panel) })
            for _ in 0..<8 { moving.append(time { _ = model.handle(down); draw(panel) }) }
            moving.append(time { if let item = model.selected, let action = item.primary { model.run(action, on: item) }; draw(panel) })
            for _ in 0..<6 { moving.append(time { _ = model.handle(down); draw(panel) }) }
            moving.append(time { model.pop(); draw(panel) })
            moving.append(time { model.pop(); draw(panel) })
        }
        report("draw.settings.median_ms", median(moving))
        report("draw.settings.total_ms", moving.reduce(0, +))

        // Long lists: clipboard and emoji.
        var lists: [Double] = []
        for _ in 0..<3 {
            lists.append(time { model.push(ClipboardScreen()); draw(panel) })
            for _ in 0..<20 { lists.append(time { _ = model.handle(down); draw(panel) }) }
            lists.append(time { model.pop(); draw(panel) })
            lists.append(time { model.push(EmojiScreen()); draw(panel) })
            for _ in 0..<20 { lists.append(time { _ = model.handle(down); draw(panel) }) }
            lists.append(time { model.pop(); draw(panel) })
        }
        // Every app, as a grid of icons.
        var grid: [Double] = []
        for _ in 0..<3 {
            grid.append(time { model.push(AppsScreen()); draw(panel) })
            for _ in 0..<12 { grid.append(time { _ = model.handle(down); draw(panel) }) }
            grid.append(time { model.pop(); draw(panel) })
        }
        report("draw.apps.median_ms", median(grid))
        report("draw.apps.total_ms", grid.reduce(0, +))
        report("draw.footprint_mb", footprintMB())
        report("draw.lists.median_ms", median(lists))
        report("draw.lists.total_ms", lists.reduce(0, +))
        panel.orderOut(nil)

        // The pointer: resting near the Dock (as Dock Preview checks it,
        // thirty times a second) and clicking (as the green button checks).
        if let screen = NSScreen.screens.first {
            let point = CGPoint(x: screen.frame.midX, y: screen.frame.height - 30)
            let cpu = cpuSeconds()
            for _ in 0..<60 {
                _ = Dock.tile(at: point)
                RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 30))
            }
            report("pointer.dock_hover_cpu_ms_per_s", (cpuSeconds() - cpu) * 1000 / 2)
            var clicks: [Double] = []
            for _ in 0..<30 { clicks.append(time { _ = WindowServer.window(at: CGPoint(x: screen.frame.midX, y: 200)) }) }
            report("pointer.click_lookup_ms", median(clicks))
        }

        report("end.cpu_s", cpuSeconds() - started)
        report("end.footprint_mb", footprintMB())
        report("end.peak_footprint_mb", peakFootprintMB())
        if ProcessInfo.processInfo.environment["BENCH_HOLD"] != nil { sleep(20) }
    }

    /// Pictures of the launcher on its screens, as PNGs in `folder`: to look
    /// at a change without opening the launcher on the screen.
    private static func render(into folder: URL) {
        let (model, panel, shot) = offscreen(into: folder)
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                    characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_DownArrow))!
        model.reset(to: [RootScreen.shared])
        model.search()
        shot("1-idle")
        _ = model.handle(down)
        shot("2-expanded")
        model.typed("settings")
        shot("3-settings-query")
        model.typed("")
        model.push(SettingsScreen())
        shot("4-settings")
        for _ in 0..<9 { _ = model.handle(down) }
        shot("5-settings-moved")
        if let item = model.selected, let action = item.primary { model.run(action, on: item) }
        shot("6-section")
        model.pop()
        shot("7-back")
        model.pop()
        model.push(EmojiScreen())
        shot("8-emoji")
        // Under the pointer, three sections down: the highlight has to be on that very cell.
        for section in 1...3 where model.sections.indices.contains(section) {
            let index = model.sections[..<section].reduce(0) { $0 + $1.items.count } + 13, frame = model.plan.frames[index]
            if frame.maxY < 400 { model.hover(at: CGPoint(x: frame.midX, y: frame.midY), scrolled: true); shot("8-emoji-\(section)") }
        }
        model.choose(filter: "Food"); model.showHeld(); if model.items.count > 47 { let frame = model.plan.frames[47]; model.hover(at: CGPoint(x: frame.midX, y: frame.midY), scrolled: true); shot("8-emoji-47") }
        model.pop()
        model.push(ClipboardScreen())
        shot("9-clipboard")
        // The first picture, previewed.
        if let picture = model.items.firstIndex(where: { if case .thumbnail = $0.icon { true } else { false } }) {
            let frame = model.plan.frames[picture]
            model.hover(at: CGPoint(x: frame.midX, y: frame.midY - model.scrollOffset), scrolled: true)
            CLI.wait(upTo: 2) { false }
            shot("10-clipboard-picture")
        }
        model.pop()
        model.push(FilesScreen(query: "baby driver"))
        CLI.wait(upTo: 10) { model.pending == nil }
        shot("11-files-text")
        panel.orderOut(nil)
    }

    /// The README's pictures, on invented things: no app, file, clip or setting of whoever makes them is in them.
    private static func showcase(into folder: URL) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // As on a new Mac: its own browser, no menus of what is in front.
        Items.Apps.isPlain = true
        LauncherView.isPicture = true
        Pref.menus.value = false; Pref.dictationModel.value = SpeechModel.standard
        CLI.wait { await Translator.learn() }
        let (model, panel, shot) = offscreen(into: folder)
        // Exchange rates and the translator take a moment the first time.
        for query in ["1 usd in yen", "hello in spanish"] { model.reset(to: [RootScreen.shared]); model.setQuery(query); CLI.wait(upTo: 8) { model.pending == nil } }
        for (name, query) in [("translate", "where is the train station in spanish"), ("money", "100 usd in yen * 10"), ("define", "define serendipity"), ("color", "#ff5733"), ("event", "lunch with Priya friday 1pm")] {
            model.reset(to: [RootScreen.shared])
            model.setQuery(query)
            CLI.wait(upTo: 8) { model.pending == nil }
            // What came later on the first row, selected, as when it was there at once.
            model.search(select: .first)
            CLI.wait(upTo: 8) { model.pending == nil }
            // The panel is still opening.
            RunLoop.main.run(until: Date().addingTimeInterval(0.75))
            shot(name)
        }
        let history = Transcripts.shared
        history.clear(); Pref.dictationKeep.value = 256
        for (text, app) in [("The kettle had boiled twice before anyone noticed.", "Pages"), ("Pick up milk, eggs and the good bread on the way home.", "Reminders"), ("Can you move the meeting to Thursday at 3 and tell Priya that the new build is ready? I also need 12 copies of the lease.", "Mail")] { history.add(text, [Float](repeating: 0, count: 90_000 + text.count * 600), app: app) }
        for (name, screen) in [("files", Showcase.files()), ("everything", Showcase.everything()), ("clipboard", SampleClips() as Screen), ("emoji", EmojiScreen(query: "huh")), ("models", ModelsScreen()), ("history", TranscriptsScreen()), ("settings", SettingsScreen(.windows))] {
            model.reset(to: [RootScreen.shared, screen]); model.search(select: .first); CLI.wait(upTo: 8) { model.pending == nil }; RunLoop.main.run(until: Date().addingTimeInterval(0.75)); shot(name)
        }
        history.clear()
        model.reset(to: [RootScreen.shared, ActionsScreen()]); model.choose(filter: "Window"); model.showHeld(); RunLoop.main.run(until: Date().addingTimeInterval(0.75)); shot("layouts")
        Showcase.remember()
        model.reset(to: [RootScreen.shared, RewindScreen(query: "lisbon")]); model.search(select: .first); CLI.wait(upTo: 8) { model.pending == nil }; RunLoop.main.run(until: Date().addingTimeInterval(1)); shot("rewind")
        CLI.wait { await Rewind.shared.forgetAll() }
        Pref.rewind.value = false
        panel.orderOut(nil)
        try? Showcase.switcher()?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("switcher.png"))
        try? Showcase.spelling()?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("spelling.png"))
        try? DictationCheck.still("Can you move the meeting to Thursday at 3 and tell Priya that the new build is ready")?.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("pill.png"))
    }

    /// Screens as they are, drawn into files.
    static func pictures(_ folder: URL, _ screens: [(String, Screen)]) {
        NSApp.appearance = NSAppearance(named: .darkAqua); LauncherView.isPicture = true
        let (model, panel, shot) = offscreen(into: folder)
        for (name, screen) in screens { model.reset(to: [RootScreen.shared, screen]); model.search(select: .first); CLI.wait(upTo: 8) { model.pending == nil }; RunLoop.main.run(until: Date().addingTimeInterval(0.75)); shot(name) }
        panel.orderOut(nil)
    }

    /// The design review's pictures: searches, settings and an invented clipboard, in the look asked for (`--look dark`).
    private static func review(into folder: URL) {
        if let flag = CommandLine.arguments.firstIndex(of: "--look") { NSApp.appearance = NSAppearance(named: CommandLine.arguments[flag + 1] == "dark" ? .darkAqua : .aqua) }
        let (model, panel, shot) = offscreen(into: folder)
        // Something behind the glass, as there is on a desktop.
        if let content = panel.contentView, let frame = content.superview {
            let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
let gradient = LinearGradient(colors: dark ? [Color(white: 0.2), Color(white: 0.12)] : [Color(red: 0.86, green: 0.91, blue: 0.96), Color(red: 0.95, green: 0.95, blue: 0.93)], startPoint: .top, endPoint: .bottom)  // aza: a wallpaper to test on
            // `--busy`: the worst wallpaper there is, small and loud.
            let busy = CommandLine.arguments.contains("--busy")
            let back = NSHostingView(rootView: ZStack {
                gradient
                if busy {
                    Canvas { context, size in
                        for n in 0..<1200 {
                            let x = Double(n * 7919 % 997) / 997 * size.width, y = Double(n * 104729 % 991) / 991 * size.height, r = Double(8 + n * 31 % 50)
                            context.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(Color(hue: Double(n * 37 % 100) / 100, saturation: 0.9, brightness: n % 3 == 0 ? 1 : 0.35)))  // aza: a wallpaper to test on
                        }
                    }
                }
            })
            back.frame = content.frame; back.autoresizingMask = [.width, .height]
            frame.addSubview(back, positioned: .below, relativeTo: content)
        }
        model.reset(to: [RootScreen.shared])
        if let flag = CommandLine.arguments.firstIndex(of: "--ask") {
            for query in CommandLine.arguments[(flag + 1)...] {
                // "@files harbour": a screen, with something typed.
                if query.hasPrefix("@") {
                    let words = query.dropFirst().split(separator: " ", maxSplits: 1).map(String.init), typed = words.count > 1 ? words[1] : ""
                    let screens: [String: () -> Screen] = ["files": { FilesScreen(query: typed) }, "clipboard": { ClipboardScreen(query: typed) }, "emoji": { EmojiScreen(query: typed) },
                                                           "apps": { AppsScreen() }, "actions": { ActionsScreen() }, "settings": { SettingsScreen() },
                                                           "dictation": { SettingsScreen(.dictation) }, "rewind": { RewindScreen(query: typed) }, "rewinding": { SettingsScreen(.rewind) }, "selection": { SelectionScreen(typed) }, "snippets": { SnippetsScreen() }, "snippet": { SnippetScreen(Snippet(name: "Address", keyword: ";addr", text: "12 Example Street\nSydney NSW 2000")) },
                                                           "section": { SettingsScreen(SettingsSection(rawValue: typed)!) }]
                    model.reset(to: [RootScreen.shared, screens[words[0]]!()])
                    model.search(select: .first)
                    CLI.wait(upTo: 8) { model.pending == nil }
                    shot(query.dropFirst().replacingOccurrences(of: " ", with: "-"))
                    model.reset(to: [RootScreen.shared])
                    continue
                }
                model.setQuery(query)
                // Rates, definitions and files come a moment later.
                CLI.wait(upTo: 8) { model.pending == nil && (model.items.first?.rich as? Answer)?.value != "…" }
                model.search(select: .first)
                shot(query.replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: "/", with: "_"))
                if CommandLine.arguments.contains("--open"), let item = model.selected, let action = item.primary, item.rich is DefinitionRow {
                    model.run(action, on: item)
                    CLI.wait(upTo: 8) { model.pending == nil }
                    shot(query.replacingOccurrences(of: " ", with: "-") + "-page")
                    model.pop()
                }
            }
            panel.orderOut(nil)
            return
        }
        if CommandLine.arguments.contains("--typing") {
            typing(model, panel)
            return
        }
        // Exchange rates arrive after the first question about money.
        model.setQuery("1 usd in yen"); CLI.wait(upTo: 8) { (model.items.first?.rich as? Answer).map { $0.value.contains("¥") } ?? false }
        for (name, query) in [("money", "100 usd in yen * 10"), ("define", "define serendipity"), ("time", "3pm london in tokyo"),
                              ("color", "#ff5733"), ("half", "left half"), ("app", "calcul")] {
            model.setQuery(query)
            CLI.wait(upTo: 8) { model.pending == nil }
            model.search(select: .first)
            CLI.wait(upTo: 8) { model.pending == nil }
            shot(name)
        }
        model.reset(to: [RootScreen.shared, SampleClips()]); model.search(select: .first); shot("clipboard")
        model.reset(to: [RootScreen.shared, EmojiScreen()]); model.search(select: .first); CLI.wait(upTo: 4) { model.pending == nil }; shot("emoji")
        model.reset(to: [RootScreen.shared, SettingsScreen()]); model.search(select: .first); shot("settings")
        panel.orderOut(nil)
    }

    /// Presses every new button and key in a panel off every display. The events are made here and handed to the
    /// panel itself: nothing goes through the Mac's pointer or keyboard, and no window becomes key.
    private static func drive(into folder: URL) {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, pointer = NSEvent.mouseLocation
        let (model, panel, shot) = offscreen(into: folder)
        guard let launcher = panel as? LauncherPanel else { return }
        launcher.takesKeys = false
        func settle() { for _ in 0..<6 { draw(panel); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        func say(_ what: String, _ works: Bool, _ more: String = "") { print("USE | \(what) | \(works ? "works" : "FAILS") | \(more)") }
        /// From the panel's top left, in its glass.
        func click(_ x: CGFloat, _ y: CGFloat) {
            let at = NSPoint(x: LauncherModel.margin + x, y: panel.frame.height - LauncherModel.margin - y)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { return }
                panel.sendEvent(event); RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            settle()
        }
        func press(_ key: Int, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key)) else { return }
            if !model.handle(event) { panel.sendEvent(event) }
            settle()
        }
        func open(_ screens: [Screen], _ query: String = "") {
            model.reset(to: screens); if !query.isEmpty { model.setQuery(query) }
            CLI.wait(upTo: 8) { model.pending == nil }; model.search(select: .first); CLI.wait(upTo: 8) { model.pending == nil }; settle()
        }
        let row = LauncherModel.fieldHeight / 2, right = LauncherView.width - 34
        // Actions is the system's menu, which would come up on screen: that it was asked for is what counts here.
        var asked = 0
        model.onShowActions = { asked += 1 }
        // The pointer.
        open([RootScreen.shared, SampleClips()])
        let chips = LauncherModel.fieldHeight + 1 + LauncherModel.chipsHeight / 2
        click(80, chips); say("Click a filter", model.filter == "Text", model.filter ?? "none"); shot("filter")
        click(30, chips); say("Click All", model.filter == nil || model.filter == "All", model.filter ?? "none")
        click(right, row); say("Click Actions", asked == 1)
        click(30, row); say("Click Back", model.levels.count == 1, "\(model.levels.count) deep")
        open([RootScreen.shared, SettingsScreen()])
        click(200, LauncherModel.fieldHeight + 1 + 12 + LauncherModel.rowHeight / 2)
        // The first is a switch.
        say("Click a setting", !Pref.launcher.value); Pref.launcher.value = true
        // The keyboard.
        open([RootScreen.shared, SampleClips()])
        press(kVK_DownArrow); say("Down arrow", model.selection == 1); shot("selected")
        press(kVK_UpArrow); say("Up arrow", model.selection == 0)
        press(kVK_Tab); say("Tab, the next filter", model.filter == "Text", model.filter ?? "none")
        press(kVK_Tab, .shift); say("Shift Tab, the one before", model.filter == nil || model.filter == "All", model.filter ?? "none")
        press(kVK_ANSI_K, .command); say("Command K, actions", asked == 2)
        press(kVK_Escape); say("Escape goes back one", model.levels.count == 1)
        open([RootScreen.shared, SettingsScreen(), SampleClips()])
        press(kVK_Escape, .command); say("Command Escape, all the way", model.levels.count == 1)
        press(kVK_ANSI_Comma, .command); say("Command comma, settings", model.levels.count == 2)
        open([RootScreen.shared], "define serendipity"); shot("definition")
        press(kVK_Return); say("Return opens the definition", model.levels.count == 2, "\(model.levels.count) deep, on \(model.selected?.title ?? "nothing")")
        say("Never the key window, never the active app", !panel.isKeyWindow && !NSApp.isActive, "key \(panel.isKeyWindow), active \(NSApp.isActive)")
        print("NOTE | front app \(NSWorkspace.shared.frontmostApplication?.processIdentifier == front ? "the same" : "changed by someone") | pointer \(NSEvent.mouseLocation == pointer ? "still" : "moved by someone")")
        panel.orderOut(nil)
    }

    /// Five years of use: what the first and each later opening of every screen, and each key in it, hold the main
    /// thread for.
    private static func heavy() {
        let model = LauncherModel(), panel = LauncherPanel(model: model)
        Unseen.open(panel)
        report("clips", Double(ClipboardHistory.shared.all.count))
        func settle() { CLI.wait(upTo: 5) { model.pending == nil }; draw(panel) }
        report("first.prepare_ms", time { RootScreen.shared.prepare() })
        report("first.root_ms", time { model.reset(to: [RootScreen.shared]); model.search(select: .first); draw(panel) })
        if CommandLine.arguments.contains("--warm") { EmojiCatalog.warm(); CLI.wait { await SettingsPanes.warm() }; RunLoop.main.run(until: Date().addingTimeInterval(6)) }
        let screens: [(String, () -> Screen, String)] = [("clipboard", { ClipboardScreen() }, "tide"), ("emoji", { EmojiScreen() }, "happy"), ("apps", { AppsScreen() }, "cal"),
                                                         ("actions", { ActionsScreen() }, "half"), ("settings", { SettingsScreen() }, "clip")]
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                    charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_DownArrow))!
        for (name, make, word) in screens {
            for turn in ["first", "again"] {
                report("\(name).\(turn).open_ms", time { model.reset(to: [RootScreen.shared, make()]); model.search(select: .first); draw(panel) })
                settle()
            }
            var moves: [Double] = [], keys: [Double] = []
            for _ in 0..<64 { moves.append(time { _ = model.handle(down); draw(panel) }) }
            for end in word.indices { keys.append(time { model.typed(String(word[...end])); draw(panel) }); settle() }
            report("\(name).down.median_ms", median(moves)); report("\(name).down.worst_ms", moves.max()!)
            report("\(name).key.worst_ms", keys.max()!)
        }
        model.reset(to: [RootScreen.shared])
        for word in [":happy", "define run", "clip tide", "harbour"] {
            var keys: [Double] = [], rest: [Double] = []
            for end in word.indices { keys.append(time { model.typed(String(word[...end])); draw(panel) }); rest.append(time { settle() }) }
            report("root[\(word)].worst_ms", keys.max()!); report("root[\(word)].until_all_worst_ms", rest.max()!)
        }
        report("footprint_mb", footprintMB())
        panel.orderOut(nil)
    }

    /// Pictures of every frame of what moves, off every display, and what jumped: `<folder>/<name>/000.png`…
    private static func motion(into folder: URL) {
        NSApp.appearance = NSAppearance(named: .aqua)
        CLI.wait { await SettingsPanes.warm() }
        CLI.wait { await Definitions.look(up: ["word"], suggesting: nil) }
        let (model, panel, _) = offscreen(into: folder)
        func film(_ window: NSWindow, _ name: String, frames: Int, _ step: (Int) -> Void) {
            let place = folder.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            // When each frame was taken, as ffmpeg reads it: the film runs as it was seen.
            var times = "", last = CACurrentMediaTime()
            defer { try? times.write(to: place.appendingPathComponent("times.txt"), atomically: true, encoding: .utf8) }
            for n in 0..<frames {
                step(n)
                RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 64))
                window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded(); CATransaction.flush()
                guard let picture = Unseen.picture(of: window) else { continue }
                let now = CACurrentMediaTime()
                times += String(format: "file '%03d.png'\nduration %.4f\n", n, now - last)
                last = now
                try? picture.representation(using: .png, properties: [:])?.write(to: place.appendingPathComponent(String(format: "%03d.png", n)))
            }
        }
        let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "",
                                    charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_DownArrow))!
        model.reset(to: [RootScreen.shared])
        let text = Array("define serendipity")
        film(panel, "typing", frames: text.count * 4 + 12) { n in if n % 4 == 0, n / 4 < text.count { model.setQuery(String(text[0...n / 4])) } }
        film(panel, "page", frames: 48) { n in
            if n == 2, let item = model.selected, let action = item.primary { model.run(action, on: item) }
            if n == 24 { model.pop() }
        }
        model.reset(to: [RootScreen.shared]); model.setQuery("s")
        film(panel, "words", frames: 48) { n in
            let steps = ["sa", "saf", "safari", "sa", "s", "", "c", "clip", "clip tide"]
            if n % 5 == 0, n / 5 < steps.count { model.setQuery(steps[n / 5]) }
        }
        // Applications, opened from what was typed: its icons are there in the first frame.
        model.reset(to: [RootScreen.shared]); model.setQuery("applications")
        film(panel, "apps", frames: 80) { n in
            if n == 4 { model.push(AppsScreen()) }
            if n == 5 { print("apps in the grid: \(AppCatalog.shared.apps.count), without an icon: \(AppCatalog.shared.apps.filter { Icons.ready($0.path) == nil }.count)") }
            if (16..<40).contains(n), n % 2 == 0 { _ = model.handle(down) }
            if n == 48 { model.typed("c") }; if n == 52 { model.typed("ca") }; if n == 56 { model.typed("cal") }
            if n == 68 { model.pop() }
        }
        panel.orderOut(nil)

        // Window cards, invented: one closed, many at once, and the list changing at every frame (it crashed on that).
        let stage = CardStage(), cards = OverlayPanel { CardStageView(stage: stage) }, screen = CGSize(width: 1400, height: 800)
        let icons = AppCatalog.shared.apps.prefix(48).map { NSWorkspace.shared.icon(forFile: $0.path) }
        func set(_ ids: [Int], moving: Bool) {
            let grid = CardGrid.fit(ids.count, in: CGSize(width: screen.width * 0.94, height: screen.height * 0.94)), size = CardStage.slabSize(ids.count, grid)
            stage.set(ids.map { CardStage.Entry(id: $0, window: nil, icon: icons[abs($0) % icons.count], title: "Window \($0)") }, grid: grid,
                      slab: CGRect(x: (screen.width - size.width) / 2, y: (screen.height - size.height) / 2, width: size.width, height: size.height), moving: moving)
            stage.selected = ids.first
        }
        set(Array(0..<9), moving: false)
        cards.setFrame(NSRect(origin: Unseen.origin, size: screen), display: true); Unseen.open(cards)
        film(cards, "closing", frames: 48) { n in
            if n == 4 { set([0, 1, 3, 4, 5, 6, 7, 8], moving: true) }
            if n == 14 { set([0, 1, 4, 5, 6, 7, 8], moving: true) }
            if n == 30 { set(Array(0..<48), moving: true) }
        }
        for n in 0..<512 { set(Array((0..<(1 + n * 7919 % 47)).map { ($0 * 31 + n) % 97 }.reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }), moving: true); draw(cards) }
        print("512 changes of the cards, none crashed")
        cards.orderOut(nil)
    }

    /// Every key of searches with rows of their own, until the panel is laid out and drawn; and that a row, once
    /// shown, keeps its height as the rest arrives.
    private static func typing(_ model: LauncherModel, _ panel: NSPanel) {
        var keys: [Double] = [], results: [Double] = [], late: [Double] = [], jumps = 0
        for _ in 0..<8 {
            for text in ["define serendipity", "define run", "define harbour", "100 usd in yen", "5 ft 11 in in cm", "3pm london in tokyo", "#ff5733",
                         "days until easter", "12% of 80 + 5", "safari", "settings"] {
                for end in text.indices {
                    var found = 0.0
                    keys.append(time { found = time { model.typed(String(text[...end])) }; draw(panel) })
                    results.append(found)
                    let first = model.items.first.map { ($0.id, $0.height) }
                    let start = DispatchTime.now().uptimeNanoseconds
                    CLI.wait(upTo: 2) { model.pending == nil }
                    draw(panel)
                    late.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                    if let first, let now = model.items.first(where: { $0.id == first.0 }), now.height != first.1 { jumps += 1 }
                }
                model.typed("")
            }
        }
        report("typing.key.median_ms", median(keys)); report("typing.key.p95_ms", percentile(keys, 0.95)); report("typing.key.p99_ms", percentile(keys, 0.99))
        report("typing.results.median_ms", median(results)); report("typing.results.p95_ms", percentile(results, 0.95))
        report("typing.rest.median_ms", median(late)); report("typing.rest.p95_ms", percentile(late, 0.95))
        report("typing.rows_that_changed_height", Double(jumps))
        report("typing.keys", Double(keys.count))
        panel.orderOut(nil)
    }

    /// Clipboard history's screen with things nobody copied.
    private final class SampleClips: Screen {
        let title = "Clipboard", symbol = "doc.on.clipboard", layout = ScreenLayout.split
        let filters = ["All", "Text", "Links", "Images", "Colours", "Files"]
        func results(for query: String, filter: String?) -> [ResultSection] {
            func clip(_ text: String, _ from: String, _ symbol: String, _ color: NSColor) -> Item {
                Item(id: text, title: text.split(separator: "\n").first.map(String.init) ?? text, subtitle: from, icon: .tile(symbol, color),
                     actions: [LauncherAction("Paste", symbol: "doc.on.clipboard") { .stay }, LauncherAction("Copy", symbol: "doc.on.doc") { .stay }], preview: .text(text))
            }
            return [ResultSection(title: "Pinned", items: [clip("Harbour Tides, 12 Wharf Road\nBuzzer 4, second floor", "Text · from Notes", "text.alignleft", .systemOrange)]),
                    ResultSection(title: "Today", items: [
                        clip("https://example.org/tides", "Link · from Browser", "link", .systemBlue),
                        clip("The harbour empties twice a day. By six the boats lean on their keels.", "Text · from Browser", "text.alignleft", .systemGray),
                        clip("let tide = tides.first { $0.height > 1.8 }", "Text · from Xcode", "text.alignleft", .systemGray)]),
                    ResultSection(title: "Yesterday", items: [clip("Slow bread: 500 g flour, 350 g water, 10 g salt", "Text · from Notes", "text.alignleft", .systemGray)])]
        }
    }

    /// A launcher panel far off every display, and what saves a picture of it.
    private static func offscreen(into folder: URL) -> (LauncherModel, NSPanel, (String) -> Void) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        RootScreen.shared.prepare()
        let model = LauncherModel()
        let panel = LauncherPanel(model: model)
        Unseen.open(panel)
        func shot(_ name: String) {
            for _ in 0..<5 { draw(panel); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            guard let rep = Unseen.picture(of: panel) else { return }
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        return (model, panel, shot)
    }

    /// Lets SwiftUI take the change, then lays out and draws the panel.
    private static func draw(_ panel: NSPanel) {
        RunLoop.main.run(until: Date())
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        CATransaction.flush()
    }

    private static func time(_ work: () -> Void) -> Double {
        // Each in a pool of its own, as each event in the app is.
        let start = DispatchTime.now().uptimeNanoseconds
        autoreleasepool { work() }
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private static func report(_ name: String, _ value: Double) {
        print("\(name)\t\(String(format: "%.3f", value))")
        fflush(stdout)
    }

    private static func median(_ values: [Double]) -> Double { percentile(values, 0.5) }

    private static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p + 0.5))]
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    private static func vmInfo() -> task_vm_info_data_t {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return info
    }

    private static func footprintMB() -> Double { Double(vmInfo().phys_footprint) / 1_048_576 }
    private static func peakFootprintMB() -> Double { Double(vmInfo().ledger_phys_footprint_peak) / 1_048_576 }
}

/// A test copy's windows: nobody ever sees one, and no display is ever captured.
enum Unseen {
    static let origin = NSPoint(x: -20000, y: -20000)

    /// Fully transparent and outside every display, or the copy ends.
    static func open(_ window: NSWindow) {
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.setFrameOrigin(origin)
        check(window)
        window.orderFrontRegardless()
        // macOS may move a window as it opens it.
        check(window)
    }

    private static func check(_ window: NSWindow) {
        guard window.alphaValue == 0, !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else {
            window.orderOut(nil)
            fatalError("A test copy's window would be on a display")
        }
    }

    /// The window as it draws itself, without the glass, which only the display's own compositing has.
    static func picture(of window: NSWindow) -> NSBitmapImageRep? {
        guard let view = window.contentView?.superview ?? window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: picture)
        return picture
    }
}
