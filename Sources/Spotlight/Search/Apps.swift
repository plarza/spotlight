import AppKit
import CoreServices

/// The apps the launcher can open, found in the usual folders and one folder
/// deep inside them, and kept current as apps are installed and removed.
@Observable final class AppCatalog {
    static let shared = AppCatalog()

    nonisolated struct App: Sendable {
        let path: String
        let name: String
        let bundleID: String?
        /// The App Store category it declares, by name: "Productivity".
        let category: String?
        /// Every name the app answers to: as Finder shows it, its English
        /// name, its file name.
        let names: [Fuzzy.Name]
        var id: String { "app:" + path }
    }

    private(set) var apps: [App] = [] { didSet { generation += 1 } }
    /// Counts the scans that changed the list.
    @ObservationIgnored private(set) var generation = 0
    @ObservationIgnored private var stream: FSEventStreamRef?
    /// FSEvents delivers on a queue.
    @ObservationIgnored private let events = DispatchQueue(label: "apps", qos: .utility)
    @ObservationIgnored private var rescan: Task<Void, Never>?
    @ObservationIgnored private var started = false

    nonisolated static let defaultScopes = [
        "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        "/System/Library/CoreServices/Applications", "~/Applications", "/System/Volumes/Preboot/Cryptexes/App/System/Applications",
    ]

    var scopes: [String] {
        // A film of the grid shows only what every Mac has.
        if !Store.isInstalled, let lab = ProcessInfo.processInfo.environment["SPOTLIGHT_LAB_APPS"] { return lab.split(separator: ":").map(String.init) }
        let custom = Pref.launcherAppScopes.value
        return (Self.defaultScopes + custom).map(\.expandingTilde)
    }

    func start() {
        guard !started else { return }
        started = true
        scan()
        watch()
    }

    func scan() {
        let scopes = self.scopes
        Task(priority: .userInitiated) {
            let found = await Self.find(in: scopes)
            // As Spotlight starts, apps can be searched at once. Later, one installed or updated shows with its icon drawn.
            if apps.isEmpty { apps = found }
            await Icons.prepare(found.map(\.path) + [Items.Apps.finder, Items.Apps.calculator, Items.Apps.clock, Items.Apps.calendar, Items.Apps.dictionary, Items.Apps.browser]
                       + ["txt", "pdf", "png", "jpg", "docx", "md", "swift", "json", "html", "zip", "mp3", "mov", "csv", "py", "js", "ts"].map { "/." + "x." + $0 })
            apps = found
        }
    }

    /// One rescan for each burst of changes.
    private func changed() {
        rescan?.cancel()
        rescan = Task {
            guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
            scan()
        }
    }

    @concurrent private nonisolated static func find(in scopes: [String]) async -> [App] {
        var seen: Set<String> = []
        var apps: [App] = []
        let fm = FileManager.default
        func add(_ path: String) {
            let resolved = (path as NSString).resolvingSymlinksInPath
            guard seen.insert(resolved).inserted, let app = describe(resolved) else { return }
            apps.append(app)
        }
        for scope in scopes {
            guard let entries = try? fm.contentsOfDirectory(atPath: scope) else { continue }
            for entry in entries where !entry.hasPrefix(".") {
                let path = (scope as NSString).appendingPathComponent(entry)
                if entry.hasSuffix(".app") {
                    add(path)
                } else if (try? fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeDirectory,
                          !Self.defaultScopes.contains(path) {
                    // One folder deep: "Blackmagic Design/DaVinci Resolve.app".
                    for inner in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where inner.hasSuffix(".app") {
                        add((path as NSString).appendingPathComponent(inner))
                    }
                }
            }
        }
        // Finder lives where no one looks.
        add("/System/Library/CoreServices/Finder.app")
        return apps
    }

    private nonisolated static func describe(_ path: String) -> App? {
        let url = URL(fileURLWithPath: path)
        let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        let display = FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
        var names = [display]
        for key in ["CFBundleDisplayName", "CFBundleName"] {
            if let value = info?[key] as? String, !names.contains(value) { names.append(value) }
        }
        let file = url.deletingPathExtension().lastPathComponent
        if !names.contains(file) { names.append(file) }
        let bundleID = info?["CFBundleIdentifier"] as? String
        names += otherNames[bundleID ?? ""] ?? []
        let category = (info?["LSApplicationCategoryType"] as? String).map(categoryName).flatMap(\.nonEmpty)
        return App(path: path, name: display, bundleID: bundleID, category: category, names: names.map(Fuzzy.Name.init))
    }

    /// What people call Apple's apps besides their names: "settings" is
    /// System Settings, as it was "System Preferences" before.  // aza: what people type
    private nonisolated static let otherNames: [String: [String]] = [
        "com.apple.systempreferences": ["Settings", "macOS Settings", "Mac Settings", "System Preferences", "Preferences"],  // aza: what people type
        "com.apple.finder": ["File Browser", "Explorer"],
        "com.apple.ActivityMonitor": ["Task Manager"],
        "com.apple.Terminal": ["Command Line", "Shell"],
    ]

    /// "public.app-category.developer-tools" → "Developer Tools".
    private nonisolated static func categoryName(_ type: String) -> String {
        let names = ["developer-tools": "Developer Tools", "graphics-design": "Design", "photography": "Photo & Video",
                     "video": "Photo & Video", "social-networking": "Social", "lifestyle": "Lifestyle", "music": "Music",
                     "productivity": "Productivity", "utilities": "Utilities", "business": "Productivity", "finance": "Finance",
                     "entertainment": "Entertainment", "games": "Games", "education": "Education", "news": "Reading",
                     "reference": "Reading", "books": "Reading", "health-fitness": "Health", "medical": "Health",
                     "travel": "Travel", "weather": "Weather", "sports": "Sports"]
        let key = type.replacingOccurrences(of: "public.app-category.", with: "")
        if let name = names[key] { return name }
        if key.hasSuffix("-games") { return "Games" }
        return key.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
    }

    /// Rescans when an app folder changes. Updates inside an app bundle
    /// arrive as bursts of events; one rescan follows each burst.
    private func watch() {
        let paths = scopes.filter { FileManager.default.fileExists(atPath: $0) } as CFArray
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            let catalog = Unmanaged<AppCatalog>.fromOpaque(info!).takeUnretainedValue()
            Task { @MainActor in catalog.changed() }
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, paths, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        else { return }
        FSEventStreamSetDispatchQueue(stream, events)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    func app(at path: String) -> App? { apps.first { $0.path == path } }

    /// Opens an app the way a click on its Dock icon does: launched if it is
    /// not running, brought forward if it is, and asked to open a window if
    /// it has none (Finder, System Settings).
    static func open(_ path: String) {
        let running = RunningApps.app(at: path)
        if let running, running.isHidden { running.unhide() }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration) { app, _ in
            // Spotlight is never the active app, and macOS may not let a
            // background app hand activation on: make sure it comes forward.
            guard let app = app ?? running else { return }
            Task { @MainActor in WindowActions.activate(app, window: nil) }
        }
    }
}

/// The running apps by where they are on disk, kept as apps launch and quit:
/// finding one by its path among them all, for every row, is slow.
enum RunningApps {
    private static var byPath: [String: NSRunningApplication]?
    private static var observers: [NSObjectProtocol] = []

    /// The running app at `path`, if it is running. Main thread.
    static func app(at path: String) -> NSRunningApplication? {
        apps[key(path)]
    }

    static func isRunning(_ path: String) -> Bool { app(at: path) != nil }

    private static var apps: [String: NSRunningApplication] {
        if let byPath { return byPath }
        if observers.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            observers = [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification].map {
                center.observe($0) { _ in byPath = nil }
            }
        }
        var found: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let url = app.bundleURL { found[key(url.path)] = app }
        }
        byPath = found
        return found
    }

    private static func key(_ path: String) -> String { (path as NSString).standardizingPath }
}

/// The panes of System Settings, opened directly.
nonisolated enum SettingsPanes {
    struct Pane: Sendable {
        let id: String
        let name: Fuzzy.Name
        let path: String
        var item: String { "pane:" + id }
    }

    static let all: [Pane] = {
        let folder = "/System/Library/ExtensionKit/Extensions"
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        var panes: [Pane] = []
        var names: Set<String> = []
        for entry in entries where entry.hasSuffix(".appex") {
            let path = (folder as NSString).appendingPathComponent(entry)
            guard let bundle = Bundle(path: path), let info = bundle.infoDictionary,
                  let attributes = info["EXAppExtensionAttributes"] as? [String: Any],
                  attributes["EXExtensionPointIdentifier"] as? String == "com.apple.Settings.extension.ui",
                  let settings = attributes["SettingsExtensionAttributes"] as? [String: Any],
                  settings["allowsXAppleSystemPreferencesURLScheme"] as? Bool != false,
                  let id = info["CFBundleIdentifier"] as? String
            else { continue }
            let localized = bundle.localizedInfoDictionary
            let name = localized?["CFBundleDisplayName"] as? String ?? info["CFBundleDisplayName"] as? String
                ?? info["CFBundleName"] as? String ?? entry
            guard names.insert(name).inserted else { continue }
            panes.append(Pane(id: id, name: Fuzzy.Name(name), path: path))
        }
        return panes
    }()

    /// Reading a hundred bundles takes a while: done before the launcher first opens.
    @concurrent static func warm() async { await Icons.prepare(all.map(\.path)) }

    @MainActor static func open(_ pane: Pane) {
        if let url = URL(string: "x-apple.systempreferences:\(pane.id)") { NSWorkspace.shared.open(url) }
    }
}
