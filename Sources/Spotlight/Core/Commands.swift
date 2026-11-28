import AppKit

/// Something Spotlight can do on request: from the launcher, or from a global
/// shortcut. Every feature offers its actions as commands, so each one can be
/// found by typing and bound to a key in the same way.
struct Command: Identifiable {
    let id: String
    let title: String
    /// What the command belongs to, shown beside it: "Window", "Capture".
    let group: String
    let symbol: String
    var keywords: [String] = []
    var defaultShortcut: Shortcut?
    /// The setting that must be on for the command to exist.
    var setting: String?
    var needsAccessibility = true
    /// A command that toggles shows its state in its title.
    var state: (() -> Bool)?
    let run: () -> Void

    var isAvailable: Bool {
        (setting.map(Pref.bool) ?? true) && (!needsAccessibility || Permissions.shared.accessibility)
    }

    /// The shortcut as set, or the default; nil when there is none.
    var shortcut: Shortcut? {
        guard let stored = Pref.store.string(forKey: Pref.shortcutKey(id)) else { return defaultShortcut }
        return Shortcut(rawValue: stored)
    }
}

enum Commands {
    /// Every command, in the order Settings lists them.
    static let all: [Command] = {
        var commands: [Command] = []
        commands += Launcher.commands
        commands += WindowManager.commands
        commands += SpaceSwitcher.commands
        commands += Capture.commands
        commands += KeepAwake.commands
        commands += AppCommands.commands
        return commands
    }()

    static let byID: [String: Command] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    static var available: [Command] { all.filter(\.isAvailable) }

    private static var bound: Set<String> = []

    /// Binds every available command's shortcut, and every app's.
    static func syncShortcuts() {
        var wanted: Set<String> = []
        for command in all where command.isAvailable {
            guard let shortcut = command.shortcut else { continue }
            let name = "command." + command.id
            wanted.insert(name)
            let run = command.run
            Hotkeys.shared.set(name, shortcut, press: run)
        }
        if Pref.bool(Pref.launcher), Permissions.shared.accessibility {
            for (path, raw) in AppShortcuts.all {
                guard let shortcut = Shortcut(rawValue: raw) else { continue }
                let name = "app." + path
                wanted.insert(name)
                Hotkeys.shared.set(name, shortcut) { AppShortcuts.toggle(path) }
            }
        }
        for name in bound.subtracting(wanted) { Hotkeys.shared.remove(name) }
        bound = wanted
    }
}

/// Per-app global shortcuts: press to bring the app forward, again to hide it.
enum AppShortcuts {
    private static let key = "launcher.appShortcuts"

    static var all: [String: String] { Pref.store.dictionary(forKey: key) as? [String: String] ?? [:] }

    static func shortcut(for path: String) -> Shortcut? { all[path].flatMap(Shortcut.init(rawValue:)) }

    static func set(_ shortcut: Shortcut?, for path: String) {
        var values = all
        values[path] = shortcut?.rawValue
        Pref.store.set(values, forKey: key)
    }

    static func toggle(_ path: String) {
        let url = URL(fileURLWithPath: path)
        let running = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == url.standardizedFileURL }
        if let running, running.isActive, !running.isHidden {
            running.hide()
        } else if let running {
            WindowActions.activate(running, window: nil)
        } else {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

enum AppCommands {
    static let commands: [Command] = [
        Command(id: "app.settings", title: "Spotlight Settings", group: "Spotlight", symbol: "gearshape",
                keywords: ["preferences", "config", "settings", "options"], needsAccessibility: false,
                run: { Launcher.shared.openSettings() }),
    ]
}
