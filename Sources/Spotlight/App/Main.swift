import AppKit
import AVFoundation
import AzaSystem
import ServiceManagement
import SwiftUI

@main
enum Main {
    static func main() {
        Pref.store.register(defaults: Pref.defaults)
        // `Spotlight --query "5 mi in km"`: what the launcher shows for a
        // search, printed. For checking the search end to end.
        if let index = CommandLine.arguments.firstIndex(of: "--query"), CommandLine.arguments.indices.contains(index + 1) {
            QueryTool.run(Array(CommandLine.arguments[(index + 1)...]))
            FileIndex.shared.stop()
            Speech.shared.close(); Embedder.shared.close(); Judge.shared.close()
            exit(0)
        }
        // Reading PDFs and documents, run apart by the app itself.
        if CommandLine.arguments.contains("--read-documents") {
            Documents.run()
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--check-switcher"), CommandLine.arguments.indices.contains(index + 1) {
            SwitcherCheck.run(report: CommandLine.arguments[index + 1])
        }
        if CommandLine.arguments.contains("--window-host") {
            WindowHostTool.run()
        }
        if let index = CommandLine.arguments.firstIndex(of: "--answers"), CommandLine.arguments.count > index + 2, !Store.isInstalled {
            _ = NSApplication.shared
            Answers.run(Array(CommandLine.arguments[(index + 1)...]))
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--emoji") { EmojiTool.run(Array(CommandLine.arguments[(index + 1)...])); exit(0) }
        // `--rewind <looks>`: invented windows looked at as real ones are, what each look costs, and how fast they are found again.
        if let index = CommandLine.arguments.firstIndex(of: "--rewind"), !Store.isInstalled, CommandLine.arguments.count > index + 1 {
            _ = NSApplication.shared
            RewindCheck.run(Int(CommandLine.arguments[index + 1]) ?? 64)
            exit(0)
        }
        // `--dictate <sound files>`: each as if it were being said now, and what is waited for after the last word.
        if let index = CommandLine.arguments.firstIndex(of: "--dictate"), CommandLine.arguments.count > index + 1 {
            DictationCheck.run(Array(CommandLine.arguments[(index + 1)...]))
            Speech.shared.close()
            exit(0)
        }
        // `--talk <sound file> <folder> [dark]`: what is seen while it is said.
        if let index = CommandLine.arguments.firstIndex(of: "--talk"), !Store.isInstalled, CommandLine.arguments.count > index + 2 {
            _ = NSApplication.shared
            DictationCheck.film(CommandLine.arguments[index + 1], into: URL(fileURLWithPath: CommandLine.arguments[index + 2]), dark: CommandLine.arguments.last == "dark")
            Speech.shared.close()
            exit(0)
        }
        // `--speech-models <sound file> <ids>`: each downloaded, used and deleted.
        if let index = CommandLine.arguments.firstIndex(of: "--speech-models"), !Store.isInstalled, CommandLine.arguments.count > index + 2 {
            _ = NSApplication.shared
            DictationCheck.models(Array(CommandLine.arguments[(index + 2)...]), CommandLine.arguments[index + 1])
            Speech.shared.close()
            exit(0)
        }
        // `--plans Tests/plans.tsv`: what lines are read as, as events and reminders.
        if let index = CommandLine.arguments.firstIndex(of: "--plans"), CommandLine.arguments.count > index + 1 { exit(PlanCheck.run(CommandLine.arguments[index + 1])) }
        // `--recall Tests/recall-things.tsv Tests/recall.tsv`: how often the thing meant comes first.
        if let index = CommandLine.arguments.firstIndex(of: "--recall"), !Store.isInstalled, CommandLine.arguments.count > index + 2 {
            _ = NSApplication.shared
            if CommandLine.arguments[index + 1] == "pictures" {
                // `--recall pictures <list> <queries>`: how long the pictures named in a file take, and what is found among them.
                RecallCheck.pictures(CommandLine.arguments[index + 2], CommandLine.arguments.last!)
            } else if CommandLine.arguments[index + 1] == "scale" { CLI.loadCatalogs(); RecallCheck.scale(Array(CommandLine.arguments[(index + 2)...])) } else if CommandLine.arguments[index + 1] == "whole" { CLI.loadCatalogs(); RecallCheck.whole(URL(fileURLWithPath: CommandLine.arguments[index + 2])) } else { RecallCheck.run(CommandLine.arguments[index + 1], CommandLine.arguments[index + 2]) }
            Embedder.shared.close()
            exit(0)
        }
        // `--spelling Tests/spelling.tsv Tests/spelling-fine.txt`: what is put right, missed and wrongly touched.
        if let index = CommandLine.arguments.firstIndex(of: "--spelling"), !Store.isInstalled, CommandLine.arguments.count > index + 2 {
            _ = NSApplication.shared
            SpellingCheck.run(CommandLine.arguments[index + 1], CommandLine.arguments[index + 2])
            Judge.shared.close()
            exit(0)
        }
        if CommandLine.arguments.contains("--field-host") { FieldCheck.host() }
        // `--field-in <process>`: the same in a browser with that text in a text area (`Scripts/field-web.sh`).
        if let index = CommandLine.arguments.firstIndex(of: "--field-in"), !Store.isInstalled {
            _ = NSApplication.shared
            let code = FieldCheck.run(nil, in: pid_t(CommandLine.arguments[index + 1]))
            Judge.shared.close()
            exit(code)
        }
        // `--field [folder]`: a text view in another process read, marked and put right.
        if let index = CommandLine.arguments.firstIndex(of: "--field"), !Store.isInstalled {
            _ = NSApplication.shared
            let code = FieldCheck.run(CommandLine.arguments.count > index + 1 ? URL(fileURLWithPath: CommandLine.arguments[index + 1]) : nil)
            Judge.shared.close()
            exit(code)
        }
        // `--menus <bundle identifier> <words> …`: what is found in the menus of a running app, read and never pressed.
        if let index = CommandLine.arguments.firstIndex(of: "--menus"), CommandLine.arguments.count > index + 1 {
            _ = NSApplication.shared
            let from = CACurrentMediaTime()
            let count = CLI.wait { await Menus.shared.look(at: CommandLine.arguments[index + 1]) }
            print("\(count) commands in \(Int((CACurrentMediaTime() - from) * 1000)) ms, trusted \(AXIsProcessTrusted())")
            for words in CommandLine.arguments[(index + 2)...] {
                let at = CACurrentMediaTime(), found = Menus.shared.find(words, limit: 4)
                print("\(words) [\(String(format: "%.1f", (CACurrentMediaTime() - at) * 1000)) ms]: " + found.map { "\($0.subtitle) ▸ \($0.title) \($0.accessory)" }.joined(separator: " | "))
            }
            exit(0)
        }
        // `--opens <files>`: the app each opens in, and the one macOS would take.
        if let index = CommandLine.arguments.firstIndex(of: "--opens") {
            _ = NSApplication.shared
            for path in CommandLine.arguments[(index + 1)...] {
                let url = URL(fileURLWithPath: path)
                print("\(url.lastPathComponent)\t\(Opener.app(for: url)?.path ?? "none")\t\(NSWorkspace.shared.urlForApplication(toOpen: url)?.path ?? "none")")
            }
            exit(0)
        }
        if CommandLine.arguments.contains("--check-page") { _ = NSApplication.shared; exit(PageCheck.run()) }
        if CommandLine.arguments.contains("--check-cards") {
            _ = NSApplication.shared
            exit(CardCheck.run())
        }
        if CommandLine.arguments.contains("--check") {
            _ = NSApplication.shared
            exit(Check.run())
        }
        if CommandLine.arguments.contains("--bench") {
            Bench.run()
            Speech.shared.close(); Embedder.shared.close(); Judge.shared.close()
            exit(0)
        }
        // A test copy would take ⌘Space and the rest from the app in use.
        guard Store.isInstalled else { fatalError("Only the installed app runs as an app; a test copy takes --query or --bench") }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signals: [DispatchSourceSignal] = []
    private var activity: NSObjectProtocol?
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Undo anything a previous run was holding when it died.
        SystemShortcuts.recover()
        Dock.recover()
        MouseAcceleration.recover()

        // Elements an app hands back (its windows, their buttons) do not
        // inherit the app element's timeout: without this, one question to a
        // busy app can hold Spotlight up for the system's default of six seconds.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)

        // `kill` should clean up the same way Quit does.
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }

        // Open at login is on by default, from the first run as an installed app.
        if Bundle.main.bundlePath.hasPrefix("/Applications/"), !Pref.launchAtLoginSet.value {
            Pref.launchAtLoginSet.value = true
            try? SMAppService.mainApp.register()
        }

        // A menu-bar app with no window open is put to sleep between events
        // by App Nap, which holds back every shortcut by about a tenth of a
        // second. Spotlight answers the keyboard, so it stays awake; idle, it
        // still costs nothing.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep], reason: "Answers keyboard shortcuts and input")

        updateStatusItem()
        Task { [weak self] in
            for await _ in Observations({ KeepAwake.shared.isOn }) { self?.updateIcon() }
        }

        Permissions.shared.watch()
        Features.shared.begin()

        // Settings open by themselves when there is something to allow, or
        // when asked for: `Spotlight --settings`.
        if !AXIsProcessTrusted() {
            Task { try? await Task.sleep(for: .seconds(0.4)); Launcher.shared.openSettings(.permissions) }
        } else if CommandLine.arguments.contains("--settings") {
            Task { try? await Task.sleep(for: .seconds(0.4)); Launcher.shared.openSettings() }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--launcher") {
            let query = CommandLine.arguments.indices.contains(index + 1) ? CommandLine.arguments[index + 1] : ""
            Task { try? await Task.sleep(for: .seconds(0.5)); Launcher.shared.open(query: query) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        defer { Embedder.shared.close(); Judge.shared.close() }
        Features.shared.stopAll()
        KeepAwake.shared.stop(quietly: true)
        SystemShortcuts.releaseAll()
        Dock.release()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening Spotlight again while it runs brings up its settings: the way
    /// in when the menu-bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        Launcher.shared.openSettings()
        return true
    }

    // MARK: Menu bar

    /// The icon opens the launcher; everything is found from there.
    func updateStatusItem() {
        if Pref.showMenuBarIcon.value {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                item.button?.target = self
                item.button?.action = #selector(openLauncher)
                item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
                statusItem = item
            }
            updateIcon()
        } else if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    @objc private func openLauncher() {
        if Pref.launcher.value { Launcher.shared.toggle() } else { Launcher.shared.openSettings() }
    }

    private func updateIcon() {
        let symbol = KeepAwake.shared.isOn ? "cup.and.saucer.fill" : "command"
        statusItem?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Spotlight")
    }
}

extension NotificationCenter {
    /// Calls `handler` for each `name` posted. Observers on the main queue
    /// are called on the main thread, which Swift cannot tell from the type.
    func observe(_ name: Notification.Name, object: Any? = nil,
                 _ handler: @escaping @MainActor (Notification) -> Void) -> NSObjectProtocol {
        addObserver(forName: name, object: object, queue: .main) { note in
            nonisolated(unsafe) let note = note
            MainActor.assumeIsolated { handler(note) }
        }
    }
}

extension Timer {
    /// A timer on the main run loop, in every mode (menus and drags too),
    /// firing at `date`, then every `interval` if one is given.
    static func onMain(at date: Date? = nil, every interval: TimeInterval = 0, tolerance: TimeInterval = 0,
                       _ block: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(fire: date ?? Date().addingTimeInterval(interval), interval: interval, repeats: interval > 0) { _ in
            MainActor.assumeIsolated { block() }
        }
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}

/// A menu item that runs a closure. AppKit sees menu items from any thread;
/// it picks them on the main one.
nonisolated final class ClosureMenuItem: NSMenuItem {
    private let run: @MainActor () -> Void

    init(title: String, action: @escaping @MainActor () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() {
        let run = self.run
        MainActor.assumeIsolated { run() }
    }
}

/// Prints what the launcher shows for each search, then exits: the real
/// model, end to end, without the window.
enum QueryTool {
    static func run(_ queries: [String]) {
        _ = NSApplication.shared
        CLI.loadCatalogs()
        CLI.wait { await Translator.learn() }
        let model = LauncherModel()
        // `--query --typed <searches>`: a key every 80 ms, as people type, and how long the answer takes after the last one.
        if queries.first == "--typed" {
            for query in queries.dropFirst() {
                model.reset(to: [RootScreen.shared])
                for end in query.indices { model.typed(String(query[...end])); if end != query.index(before: query.endIndex) { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) } }
                let from = CACurrentMediaTime()
                CLI.wait(upTo: 10) { model.pending == nil }
                print("\(Int((CACurrentMediaTime() - from) * 1000)) ms\t\(query)\t\(model.items.first.map { ($0.rich as? any RichRow)?.spoken ?? $0.title } ?? "nothing")")
            }
            return
        }
        for query in queries {
            let from = CACurrentMediaTime()
            defer { if model.items.first?.rich is TranslationRow { print("    \(Int((CACurrentMediaTime() - from) * 1000)) ms") } }
            print("» \(query)")
            model.reset(to: [RootScreen.shared])
            model.setQuery(query)
            // The fuller results, and answers waiting on rates.
            CLI.wait(upTo: 10) {
                model.pending == nil && !model.sections.contains { $0.items.contains { ($0.rich as? Answer)?.value == "…" } }
            }
            for section in model.sections {
                if let title = section.title { print("  [\(title)]") }
                for item in section.items.prefix(6) {
                    if let answer = item.rich as? Answer {
                        print("    = \(answer.value)    (\(answer.detail)) [\(answer.label)]\(answer.note.isEmpty ? "" : " " + answer.note)")
                    } else if let rich = item.rich {
                        print("    = \(rich.spoken)")
                    } else {
                        let state = item.toggle.map { $0 ? "  [on]" : "  [off]" } ?? ""
                        print("    - \(item.title)\(item.subtitle.isEmpty ? "" : " — " + item.subtitle)  \(item.accessory)\(state)")
                    }
                }
            }
        }
    }
}

/// `--emoji <file or words> …`: what a search for each finds. A file has a search a line, a tab and the emoji that would be
/// right (Tests/emoji.tsv); it ends with how often the first one was, and one of the first eight.
enum EmojiTool {
    static func run(_ asked: [String]) {
        func bare(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value != 0xFE0F && !(0x1F3FB...0x1F3FF).contains($0.value) })) }
        func find(_ text: String) -> (found: [String], took: Double) {
            let from = CACurrentMediaTime(), found = CLI.wait { await EmojiCatalog.search(text) }
            return (found.map(\.character), (CACurrentMediaTime() - from) * 1000)
        }
        print(String(format: "NOTE | the first search took %.1f ms", find("happy").took))
        for one in asked {
            guard let text = try? String(contentsOfFile: one, encoding: .utf8) else { let r = find(one); print(one, r.found.prefix(24).joined(), r.found.count); continue }
            var first = 0, eight = 0, all = 0, took: [Double] = []
            for line in text.split(separator: "\n") {
                let halves = line.split(separator: "\t"), right = Set(halves[1].map { bare(String($0)) }), r = find(String(halves[0])), at = r.found.firstIndex { right.contains(bare($0)) }
                all += 1; took.append(r.took); if at == 0 { first += 1 }; if let at, at < 8 { eight += 1 }
                if at != 0 { print("  \(halves[0]): \(at.map { "\($0 + 1)" } ?? "never") \(r.found.prefix(10).joined())") }
            }
            took.sort()
            print(String(format: "%@ | %d searches | first %.1f%% | in eight %.1f%% | median %.1f ms, worst %.1f", (one as NSString).lastPathComponent, all, 100 * Double(first) / Double(all), 100 * Double(eight) / Double(all), took[took.count / 2], took.last ?? 0))
        }
    }
}

/// What the command-line modes share.
enum CLI {
    /// Runs the main run loop until `done`, or for `seconds` at most.
    static func wait(upTo seconds: Double, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done(), Date() < deadline { RunLoop.main.run(mode: .default, before: min(deadline, Date().addingTimeInterval(0.05))) }
    }

    /// Async work, waited for on the main run loop.
    static func wait<T>(_ work: @escaping () async -> T) -> T {
        var result: T?
        Task { result = await work() }
        wait(upTo: .greatestFiniteMagnitude) { result != nil }
        return result!
    }

    /// The apps, and the files of `SPOTLIGHT_LAB_FILES`, as the launcher has them when it opens.
    static func loadCatalogs() {
        AppCatalog.shared.start()
        wait(upTo: 5) { !AppCatalog.shared.apps.isEmpty }
        if let folder = ProcessInfo.processInfo.environment["SPOTLIGHT_LAB_FILES"], !Store.isInstalled {
            Pref.store.removeVolatileDomain(forName: UserDefaults.argumentDomain)
            Pref.store.setVolatileDomain(["files.enabled": true, "files.inLauncher": true], forName: UserDefaults.argumentDomain)
            FileIndex.shared.open(Scope(folders: [folder], ignored: Pref.filesIgnored.value), in: Store.folder("Files"))
            wait(upTo: 60) { if case .ready = FileIndex.shared.state, case .ready = FileIndex.shared.contents { true } else { false } }
        }
    }
}
