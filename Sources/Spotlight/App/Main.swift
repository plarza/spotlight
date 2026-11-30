import AppKit
import Combine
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
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--check-switcher"), CommandLine.arguments.indices.contains(index + 1) {
            SwitcherCheck.run(report: CommandLine.arguments[index + 1])
        }
        if CommandLine.arguments.contains("--window-host") {
            WindowHostTool.run()
        }
        if CommandLine.arguments.contains("--bench") {
            Bench.run()
            exit(0)
        }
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
    private var watchers: [AnyCancellable] = []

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
        if Bundle.main.bundlePath.hasPrefix("/Applications/"), !Pref.bool(Pref.launchAtLoginSet) {
            Pref.store.set(true, forKey: Pref.launchAtLoginSet)
            try? SMAppService.mainApp.register()
        }

        // A menu-bar app with no window open is put to sleep between events
        // by App Nap, which holds back every shortcut by about a tenth of a
        // second. Spotlight answers the keyboard, so it stays awake; idle, it
        // still costs nothing.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep], reason: "Answers keyboard shortcuts and input")

        updateStatusItem()
        watchers.append(KeepAwake.shared.$isOn.receive(on: DispatchQueue.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateIcon() }
        })

        Permissions.shared.watch()
        Features.shared.begin()

        // Settings open by themselves when there is something to allow, or
        // when asked for: `Spotlight --settings`.
        if !AXIsProcessTrusted() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Launcher.shared.openSettings(.permissions) }
        } else if CommandLine.arguments.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { Launcher.shared.openSettings() }
        }
        if let index = CommandLine.arguments.firstIndex(of: "--launcher") {
            let query = CommandLine.arguments.indices.contains(index + 1) ? CommandLine.arguments[index + 1] : ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { Launcher.shared.open(query: query) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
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
        if Pref.bool(Pref.showMenuBarIcon) {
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
        if Pref.bool(Pref.launcher) { Launcher.shared.toggle() } else { Launcher.shared.openSettings() }
    }

    private func updateIcon() {
        let symbol = KeepAwake.shared.isOn ? "cup.and.saucer.fill" : "command"
        statusItem?.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Spotlight")
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, action: @escaping () -> Void) {
        run = action
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}

/// Prints the launcher's results for searches, then exits.
enum QueryTool {
    static func run(_ queries: [String]) {
        _ = NSApplication.shared
        AppCatalog.shared.start()
        // The catalog fills in the background; wait for it.
        let deadline = Date().addingTimeInterval(5)
        while AppCatalog.shared.apps.isEmpty, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if Pref.bool(Pref.files), Permissions.hasFullDiskAccess { FileIndex.shared.start() }
        for _ in 0..<20 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let screen = RootScreen.shared
        screen.prepare()
        for query in queries {
            print("» \(query)")
            var latest: [ResultSection]?
            let sections = screen.results(for: query) { latest = $0 }
            // Give answers that arrive later (files, rates) a moment.
            let until = Date().addingTimeInterval(query.contains(" in ") || query.contains("$") || query.contains("€") ? 2.5 : 0.4)
            while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            var shown = latest ?? sections
            if latest == nil, sections.contains(where: { $0.items.contains { $0.answer?.value == "…" } }) {
                shown = screen.results(for: query) { _ in }
            }
            for section in shown where !section.items.isEmpty {
                if let title = section.title { print("  [\(title)]") }
                for item in section.items.prefix(6) {
                    if let answer = item.answer {
                        print("    = \(answer.value)    (\(answer.detail)) [\(answer.label)]")
                    } else {
                        let state = item.toggle.map { $0 ? "  [on]" : "  [off]" } ?? ""
                        print("    - \(item.title)\(item.subtitle.isEmpty ? "" : " — " + item.subtitle)  \(item.accessory)\(state)")
                    }
                }
            }
        }
    }
}
