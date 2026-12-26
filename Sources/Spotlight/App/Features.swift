import AppKit

/// One of the things Spotlight does in the background. A feature runs while
/// its setting is on and the permissions it needs are granted; one that is
/// off holds nothing: no tap, no timer, no index, no memory.
protocol Feature: AnyObject {
    /// The setting that turns it on.
    var setting: Pref.Key<Bool> { get }
    var needsAccessibility: Bool { get }
    func start()
    func stop()
    /// A setting changed while the feature was running.
    func refresh()
}

extension Feature {
    var needsAccessibility: Bool { true }
    func refresh() {}
}

final class Features {
    static let shared = Features()

    let all: [Feature] = [
        Launcher.shared, ClipboardHistory.shared, FileIndex.shared, Snippets.shared, Dictation.shared, RewindFeature.shared, RecallFeature.shared, Proofreader.shared,
        SpaceSwitcher.shared, AppSwitcher.shared, DockPreview.shared, DockClicks.shared, QuitOnClose.shared,
        GreenButton.shared, FocusFollowsMouse.shared, ScrollInverter.shared, MouseAcceleration.shared, MusicGuard.shared,
    ]
    private var running: Set<ObjectIdentifier> = []
    private var observer: NSObjectProtocol?
    /// The settings and permission the features were last brought in line
    /// with. macOS reports every write to the app's defaults, most of them
    /// not settings at all.
    private var last: (settings: NSDictionary, accessibility: Bool)?

    /// Brings every feature in line with the settings, now and whenever a
    /// setting or permission changes.
    func begin() {
        observer = NotificationCenter.default.observe(UserDefaults.didChangeNotification) { [weak self] _ in self?.sync() }
        sync()
    }

    /// The settings that matter: every one with a default, and shortcuts.
    private func snapshot() -> NSDictionary {
        var values: [String: Any] = [:]
        for key in Pref.all.map(\.key) { values[key] = Pref.store.object(forKey: key) ?? NSNull() }
        for command in Commands.all {
            let key = Pref.shortcutKey(command.id)
            values[key] = Pref.store.object(forKey: key) ?? NSNull()
        }
        values[Pref.shortcutKey(AppSwitcher.commandID)] = Pref.store.object(forKey: Pref.shortcutKey(AppSwitcher.commandID)) ?? NSNull()
        values["apps"] = AppShortcuts.all
        return NSDictionary(dictionary: values)
    }

    func sync() {
        let settings = snapshot()
        let accessibility = Permissions.shared.accessibility
        if let last, last.settings == settings, last.accessibility == accessibility { return }
        let menuBarChanged = last.map { ($0.settings[Pref.showMenuBarIcon.key] as? Bool) != (settings[Pref.showMenuBarIcon.key] as? Bool) } ?? false
        last = (settings, accessibility)
        for feature in all {
            let id = ObjectIdentifier(feature)
            let wanted = feature.setting.value && (!feature.needsAccessibility || accessibility)
            if wanted, !running.contains(id) {
                running.insert(id)
                feature.start()
            } else if !wanted, running.contains(id) {
                running.remove(id)
                feature.stop()
            } else if wanted {
                feature.refresh()
            }
        }
        Commands.syncShortcuts()
        if menuBarChanged { (NSApp.delegate as? AppDelegate)?.updateStatusItem() }
    }

    func stopAll() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        for feature in all where running.contains(ObjectIdentifier(feature)) { feature.stop() }
        running.removeAll()
        last = nil
    }
}
