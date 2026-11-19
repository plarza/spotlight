import AppKit
import ServiceManagement
import SwiftUI

@main
struct MacUtilsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    init() {
        Pref.store.register(defaults: Pref.defaults)
    }

    var body: some Scene {
        MenuBarExtra("MacUtils", systemImage: "command") {
            MenuItems()
        }

        Window("MacUtils", id: "settings") {
            SettingsView()
        }
        .windowResizability(.contentSize)
        .restorationBehavior(.disabled)
        // Settings opens by itself when there is something to grant, or when
        // asked for: `MacUtils --settings`.
        .defaultLaunchBehavior(
            AXIsProcessTrusted() && !CommandLine.arguments.contains("--settings") ? .suppressed : .presented)
    }
}

private struct MenuItems: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var permissions = Permissions.shared

    var body: some View {
        if !permissions.accessibility {
            // Without it, almost nothing runs: say so where it is seen.
            Button("Grant Accessibility…") { permissions.requestAccessibility() }
            Divider()
        }
        Button("Settings…") {
            openWindow(id: "settings")
            NSApp.activate()
        }
        .keyboardShortcut(",")
        Divider()
        Button("Quit MacUtils") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var signals: [DispatchSourceSignal] = []
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Undo anything a previous run was holding when it died.
        SystemShortcuts.recover()
        Dock.recover()
        MouseAcceleration.recover()

        // Elements an app hands back (its windows, their buttons) do not
        // inherit the app element's timeout: without this, one question to a
        // busy app can hold MacUtils up for the system's default of six seconds.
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
        // second. MacUtils answers the keyboard, so it stays awake; idle, it
        // still costs nothing.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep], reason: "Answers keyboard shortcuts and input")

        Permissions.shared.watch()
        Features.shared.begin()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Features.shared.stopAll()
        SystemShortcuts.releaseAll()
        Dock.release()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening MacUtils again while it runs brings up Settings: the way in
    /// when the menu-bar icon is hidden behind the notch.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        NSApp.activate()
        return true
    }
}
