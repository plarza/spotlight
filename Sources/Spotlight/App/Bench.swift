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
        if let flag = CommandLine.arguments.firstIndex(of: "--settings-page") {
            return settingsPage(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
        }
        if CommandLine.arguments.contains("--settings-lag") { settingsLag(); exit(0) }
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
        screen("settings.sections", { SettingsSectionScreen(section: .launcher) }, [""])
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
        var typing: [Double] = []
        for word in ["safari", "settings", "system settings", "12% of 80", "define serendipity", "finder", "readme"] {
            typing += type(word)
        }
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
        model.pop()
        model.push(ClipboardScreen())
        shot("9-clipboard")
        // The first picture, previewed.
        if let picture = model.items.firstIndex(where: { if case .thumbnail = $0.icon { true } else { false } }) {
            model.hover(picture)
            CLI.wait(upTo: 2) { false }
            shot("10-clipboard-picture")
        }
        model.pop()
        model.push(FilesScreen(query: "baby driver"))
        CLI.wait(upTo: 10) { model.pending == nil }
        shot("11-files-text")
        panel.orderOut(nil)
    }

    /// The README's pictures: searches that show what the launcher reads,
    /// none of them touching your clipboard, files or history.
    private static func showcase(into folder: URL) {
        let (model, panel, shot) = offscreen(into: folder)
        model.reset(to: [RootScreen.shared])
        for (name, query) in [("1-money", "100 usd in yen * 10"), ("2-define", "define serendipity"),
                              ("3-time", "3pm london in tokyo"), ("4-color", "#ff5733"), ("5-units", "5 ft 11 in in cm")] {
            model.setQuery(query)
            CLI.wait(upTo: 8) { model.pending == nil }
            // What came later on the first row, selected, as when it was there at once.
            model.search(select: .first)
            CLI.wait(upTo: 8) { model.pending == nil }
            shot(name)
        }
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
                                                           "section": { SettingsSectionScreen(section: SettingsSection(rawValue: typed)!) }]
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
        click(200, LauncherModel.fieldHeight + 1 + 12 + LauncherModel.rowHeight / 2); say("Click a setting", model.levels.count == 3, "\(model.levels.count) deep")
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

    /// The settings page drawn into files, its window never shown: a window with a title could be moved onto a display.
    private static func settingsPage(into folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        CLI.wait { await Icons.prepare(["/System/Applications/Calculator.app"]) }
        let window = SettingsPanel.make()
        func shot(_ name: String, _ path: [String] = [], width: CGFloat = SettingsPanel.size.width, dark: Bool = false) {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: width, height: SettingsPanel.size.height))
            SettingsPanel.place.path = path
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            guard let rep = Unseen.picture(of: window) else { return }
            try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
        }
        shot("top"); shot("dock", ["Dock"]); shot("clipboard", ["Clipboard"], dark: true); shot("shortcuts", ["Window layout", "Layout shortcuts"]); shot("never", ["Clipboard", "Never keep from"]); shot("scopes", ["File search", "Search in"]); shot("aliases", ["Launcher", "Aliases"]); shot("narrow", width: 512); shot("wide", width: 896)
    }

    /// What the settings page holds the main thread for: opening, each step of a scroll, a switch, a page, a search.
    /// In the processor's time, not the clock's: the same on a busy Mac.
    private static func settingsLag() {
        func time(_ work: () -> Void) -> Double {
            let from = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            work()
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - from) / 1e6
        }
        CLI.loadCatalogs()
        report("settings.groups_ms", median((0..<16).map { _ in time { _ = Settings.groups } }))
        var window: NSWindow!
        func settle(_ seconds: Double = 0.5) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func frame() { RunLoop.main.run(mode: .default, before: Date()); window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded(); CATransaction.flush() }
        report("settings.open.first_ms", time { window = SettingsPanel.make(); Unseen.open(window); frame() })
        settle(1)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            let view = window.standardWindowButton(button)
            print("NOTE | button \(button.rawValue) \(view.map { "\($0.convert($0.bounds, to: nil)) hidden \($0.isHiddenOrHasHiddenAncestor)" } ?? "none") in \(window.frame.size), \(view.flatMap { v in window.contentView?.superview?.hitTest(v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)) } === view ? "on top" : "COVERED")")
        }
        /// What a frame costs while something moves. Off every display nothing paces the frames: they follow one another
        /// without a pause, so what a movement takes in all says nothing, and what each of its frames takes does.
        func moving(_ name: String, _ work: () -> Void) {
            var frames = 0
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in frames += 1 }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            let took = time { work(); settle(1) }
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            report("settings.\(name).each_frame_ms", took / Double(max(frames, 1))); report("settings.\(name).frames", Double(frames))
        }
        func scrollers(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollers) }
        guard let list = scrollers(window.contentView!).max(by: { $0.frame.width < $1.frame.width }) else { return print("NOTE | nothing scrolls") }
        var steps: [Double] = []
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: list)
        for n in 0..<256 {
            steps.append(time { list.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(n % 128) * 24)); list.reflectScrolledClipView(list.contentView); frame() })
        }
        report("settings.scroll.median_ms", median(steps)); report("settings.scroll.p95_ms", percentile(steps, 0.95)); report("settings.scroll.worst_ms", steps.max()!)
        // Within one group: nothing beside the page moves.
        steps = (0..<128).map { n in time { list.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(n % 16) * 8)); list.reflectScrolledClipView(list.contentView); frame() } }
        report("settings.scroll.within_ms", median(steps))
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: list)
        settle()
        var flips: [Double] = []
        for _ in 0..<8 { flips.append(time { Pref.launcherShowRecent.value.toggle(); frame(); settle(0.5) }) }
        report("settings.switch.until_still_ms", median(flips))
        for (name, path) in [("section", ["Dock"]), ("page", ["Window layout", "Layout shortcuts"]), ("section.back", ["Launcher"])] {
            moving(name) { SettingsPanel.place.path = path; frame() }
        }
        func press(_ key: Int, _ flags: NSEvent.ModifierFlags = [], _ letters: String = "") {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                             characters: letters, charactersIgnoringModifiers: letters, isARepeat: false, keyCode: UInt16(key)).map(NSApp.sendEvent)
        }
        report("settings.key.group.at_once_ms", time { press(kVK_ANSI_9, .command, "9"); frame() })
        moving("key.group") {}
        press(kVK_ANSI_1, .command, "1"); settle(1)
        var downs: [Double] = []
        for _ in 0..<32 { downs.append(time { press(kVK_DownArrow); frame() }) }
        report("settings.key.down.median_ms", median(downs)); report("settings.key.down.worst_ms", downs.max()!)
        press(kVK_ANSI_1, .command, "1"); settle(1); for _ in 0..<6 { press(kVK_DownArrow) }; settle()
        report("settings.key.into_page.at_once_ms", time { press(kVK_RightArrow); frame() })
        moving("key.into_page") {}
        report("settings.key.back.at_once_ms", time { press(kVK_LeftArrow); frame() })
        moving("key.back") {}
        var still: [Double] = [], ticks: [Double] = []
        for _ in 0..<64 { still.append(time { frame() }) }
        report("settings.frame.still_ms", median(still))
        // Every file made or deleted on the Mac changes the index's count: one row of the page says it.
        for n in 0..<64 { ticks.append(time { FileIndex.shared.pretend(100_000 + n); frame() }) }
        report("settings.frame.file_changed_ms", median(ticks))
        report("settings.idle_second_ms", time { settle(1) })
        window.orderOut(nil)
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
        let title = "Clipboard History", symbol = "doc.on.clipboard", layout = ScreenLayout.split
        let filters = ["All", "Text", "Links", "Images", "Files", "Colors"]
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
