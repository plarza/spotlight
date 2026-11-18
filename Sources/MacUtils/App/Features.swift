import AppKit

/// One of the things MacUtils does. A feature runs while its setting is on and
/// the permissions it needs are granted.
protocol Feature: AnyObject {
    /// The setting that turns it on.
    var setting: String { get }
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
        SpaceSwitcher.shared, AppSwitcher.shared, DockPreview.shared, DockClicks.shared, QuitOnClose.shared,
        GreenButton.shared, FocusFollowsMouse.shared, ScrollInverter.shared, MouseAcceleration.shared,
        Screenshot.shared,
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
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.sync() }
        sync()
    }

    func sync() {
        let settings = NSDictionary(dictionary: Dictionary(
            uniqueKeysWithValues: Pref.defaults.keys.map { ($0, Pref.store.object(forKey: $0) ?? NSNull()) }))
        let accessibility = Permissions.shared.accessibility
        if let last, last.settings == settings, last.accessibility == accessibility { return }
        last = (settings, accessibility)
        for feature in all {
            let id = ObjectIdentifier(feature)
            let wanted = Pref.bool(feature.setting) && (!feature.needsAccessibility || Permissions.shared.accessibility)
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
    }

    func stopAll() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        for feature in all where running.contains(ObjectIdentifier(feature)) { feature.stop() }
        running.removeAll()
        last = nil
    }
}
