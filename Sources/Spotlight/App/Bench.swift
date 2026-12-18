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
            // A picture, or else the main display, encoded as an area
            // screenshot is, lossless and at 80%, into <file> and <file>.q80.webp.
            let picture = CommandLine.arguments.indices.contains(flag + 2) ? CommandLine.arguments[flag + 2] : nil
            guard let still = picture.map({ NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) })
                    ?? NSScreen.screens.first.flatMap({
                        SPWindowListCreateImage($0.frame.flipped, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution])
                    })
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
        if let flag = CommandLine.arguments.firstIndex(of: "--render") {
            render(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--showcase") {
            showcase(into: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--build-to") {
            print(FileIndex.buildForBench(scopes: benchScopes, to: URL(fileURLWithPath: CommandLine.arguments[flag + 1])).0)
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--contents"), CommandLine.arguments.indices.contains(flag + 1) {
            // A folder indexed on its own, then searched as the Files screen
            // does, for each query after it: for checking file search end to end.
            contents(of: CommandLine.arguments[flag + 1], queries: Array(CommandLine.arguments[(flag + 2)...]))
            return
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--watch"), CommandLine.arguments.indices.contains(flag + 1) {
            // A folder watched as the file index watches your files, changed, and searched after each change:
            // for checking end to end that what's added is found and what's left out never wakes the app.
            watching(CommandLine.arguments[flag + 1])
            return
        }
        if CommandLine.arguments.contains("--files") {
            // What file search finds, to compare two builds by.
            for query in ["readme", "spotlight readme", "png", "app", "main.swift", "set", "invoice", "bench"] {
                for strong in [true, false] {
                    print("» \(query) strong=\(strong)")
                    for hit in FileIndex.shared.search(query, limit: strong ? 9 : 30, strong: strong) { print("  \(hit.path)") }
                }
            }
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

        // File search, as the launcher asks (strong matches) and the Files screen.
        var files: [Double] = []
        for query in ["read", "readme", "settings", "spotlight readme", "png", "swift", "main", "invoice", "set", "app"] {
            var times: [Double] = []
            for _ in 0..<5 { times.append(time { _ = FileIndex.shared.search(query, limit: 9, strong: true) }) }
            report("search.files.strong[\(query)]_ms", median(times))
            files += times
            times = []
            for _ in 0..<5 { times.append(time { _ = FileIndex.shared.search(query, limit: 60) }) }
            report("search.files.all[\(query)]_ms", median(times))
            files += times
        }
        report("search.files.median_ms", median(files))
        report("search.files.total_ms", files.reduce(0, +))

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
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.orderFrontRegardless()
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

        // Building the file index, of folders every Mac has, into a file of its own.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("bench-files.idx")
        let scopes = benchScopes
        var builds: [Double] = []
        var buildCPU: [Double] = []
        var entries = 0
        for _ in 0..<3 {
            let cpu = cpuSeconds()
            builds.append(time { entries = FileIndex.buildForBench(scopes: scopes, to: scratch).0 })
            buildCPU.append(cpuSeconds() - cpu)
        }
        try? FileManager.default.removeItem(at: scratch)
        report("index.entries", Double(entries))
        report("index.build_ms", median(builds))
        report("index.build_cpu_s", median(buildCPU))

        // The text in those files: built once, then searched.
        let text = FileManager.default.temporaryDirectory.appendingPathComponent("bench-contents.idx")
        var docs = 0
        let cpu = cpuSeconds()
        report("contents.build_ms", time { docs = FileIndex.buildForBench(scopes: scopes, to: scratch, text: text).1 })
        report("contents.build_cpu_s", cpuSeconds() - cpu)
        report("contents.files", Double(docs))
        report("contents.size_mb", Double((try? text.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1_048_576)
        if let map = ContentIndex.open(text) {
            var searches: [Double] = []
            for query in ["copyright", "the", "license agreement", "zzqxj", "kCFBundle", "return value"] {
                var times: [Double] = []
                for _ in 0..<5 { times.append(time { _ = ContentIndex.search(query, in: map, fresh: [], limit: 30) { false } }) }
                report("contents.search[\(query)]_ms", median(times))
                searches += times
            }
            report("contents.search.median_ms", median(searches))
        }
        try? FileManager.default.removeItem(at: scratch)
        try? FileManager.default.removeItem(at: text)

        report("end.cpu_s", cpuSeconds() - started)
        report("end.footprint_mb", footprintMB())
        report("end.peak_footprint_mb", peakFootprintMB())
        if ProcessInfo.processInfo.environment["BENCH_HOLD"] != nil { sleep(20) }
    }

    private static func contents(of folder: String, queries: [String]) {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("check-\(getpid())")
        let (names, text) = (scratch.appendingPathExtension("files.idx"), scratch.appendingPathExtension("contents.idx"))
        defer { [names, text].forEach { try? FileManager.default.removeItem(at: $0) } }
        let (entries, docs) = FileIndex.buildForBench(scopes: [folder], to: names, text: text)
        print("indexed \(entries) files, the text of \(docs)")
        CLI.wait { await FileIndex.shared.openForBench(names, text: text) }
        let screen = FilesScreen()
        for query in queries {
            print("» \(query)")
            let sections = CLI.wait { await screen.later(for: query, filter: nil) ?? [] }
            for section in sections {
                if let title = section.title { print("  [\(title)]") }
                for item in section.items { print("    - \(item.title)\(item.subtitle.isEmpty ? "" : " — " + item.subtitle)") }
            }
        }
    }

    private static func watching(_ folder: String) {
        let manager = FileManager.default
        // By another process: the stream doesn't tell the app of its own writes, and files come from other apps.
        func shell(_ command: String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = ["-c", command]
            try? process.run()
            process.waitUntilExit()
        }
        func write(_ path: String) {
            let file = folder + "/" + path
            shell("mkdir -p '\((file as NSString).deletingLastPathComponent)' && echo words > '\(file)'")
        }
        // Long enough for FSEvents (a second and a half) and the index after it.
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(3.5)) }
        func found(_ name: String) -> Bool { FileIndex.shared.search(name).contains { ($0.path as NSString).lastPathComponent == name } }
        let heard = { FileIndex.shared.heardCount.withLock { $0 } }
        write("notes/kept.txt")
        write(".hidden/kept.txt")
        write("Library/kept.txt")
        let scratch = manager.temporaryDirectory.appendingPathComponent("watch-\(getpid())")
        let (names, text) = (scratch.appendingPathExtension("files.idx"), scratch.appendingPathExtension("contents.idx"))
        defer { [names, text].forEach { try? manager.removeItem(at: $0) } }
        print("indexed \(FileIndex.buildForBench(scopes: [folder], to: names).0) files")
        CLI.wait { await FileIndex.shared.openForBench(names, text: text) }
        FileIndex.shared.watchForBench(scopes: [folder], ignored: [folder + "/Library", "node_modules"])
        settle()

        let before = heard()
        shell("for i in $(seq 0 49); do echo x > '\(folder)/.hidden/churn'$i.txt; echo x > '\(folder)/Library/churn'$i.txt; done")
        settle()
        print("paths heard from a hidden folder and an ignored one: \(heard() - before)")
        // A folder ignored by name, deep inside one that's watched, is heard and left out.
        shell("mkdir -p '\(folder)/notes/node_modules' && for i in $(seq 0 49); do echo x > '\(folder)/notes/node_modules/churn'$i.txt; done")
        settle()
        write("notes/nested-new.txt")
        write("top-new.txt")
        settle()
        print("nested-new.txt found: \(found("nested-new.txt"))")
        print("top-new.txt found: \(found("top-new.txt"))")
        shell("mkdir '\(folder)/Fresh'")
        settle()
        write("Fresh/in-fresh.txt")
        settle()
        print("in-fresh.txt found: \(found("in-fresh.txt"))")
        shell("rm '\(folder)/notes/nested-new.txt' '\(folder)/top-new.txt'")
        settle()
        print("nested-new.txt found after removal: \(found("nested-new.txt"))")
        print("top-new.txt found after removal: \(found("top-new.txt"))")
        print("churn in hidden or ignored folders found: \(found("churn7.txt"))")
    }

    /// What the index build is timed on: on the sealed system volume, so
    /// the same on every Mac with the same macOS, and about as big as a
    /// person's files. (Apps and frameworks are packages, not gone into.)
    private static let benchScopes = ["/System/Library", "/usr/share"]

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

    /// A launcher panel far off every display, and what saves a picture of it.
    private static func offscreen(into folder: URL) -> (LauncherModel, NSPanel, (String) -> Void) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        RootScreen.shared.prepare()
        let model = LauncherModel()
        let panel = LauncherPanel(model: model)
        panel.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        panel.orderFrontRegardless()
        func shot(_ name: String) {
            for _ in 0..<5 { draw(panel); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            // As the window server composites it, glass and all. The panel is
            // far off every display, so nothing shows.
            guard let image = SPWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(panel.windowNumber),
                                                       [.boundsIgnoreFraming, .bestResolution]) else { return }
            let rep = NSBitmapImageRep(cgImage: image)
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
