import Foundation

/// Every setting Spotlight stores, with its default. Shortcuts are not here:
/// each command's shortcut lives under `Pref.shortcutKey(command id)`.
enum Pref {
    // Launcher
    static let launcher = "launcher.enabled"
    static let launcherShowRecent = "launcher.showRecent"
    static let launcherSearchEngine = "launcher.searchEngine"
    static let launcherAppScopes = "launcher.appScopes"

    // Search tools
    static let clipboard = "clipboard.enabled"
    static let clipboardLimit = "clipboard.limit"
    static let clipboardDays = "clipboard.days"
    static let clipboardIgnoredApps = "clipboard.ignoredApps"
    static let clipboardRecognizeText = "clipboard.recognizeText"
    static let calculator = "calculator.enabled"
    static let calculatorRates = "calculator.rates"
    static let dictionary = "dictionary.enabled"
    static let emoji = "emoji.enabled"
    static let emojiSkinTone = "emoji.skinTone"
    static let files = "files.enabled"
    static let filesScopes = "files.scopes"
    static let filesIgnored = "files.ignored"
    static let filesInLauncher = "files.inLauncher"
    static let uninstaller = "uninstaller.enabled"

    // Spaces
    static let spaces = "spaces.enabled"
    static let spacesSwipe = "spaces.swipe"

    // Windows
    static let switcher = "switcher.enabled"
    static let dockPreview = "dockPreview.enabled"
    static let dockPreviewDelay = "dockPreview.delay"
    static let dockPreviewKeepDock = "dockPreview.keepDockVisible"
    static let dockClicks = "dockClicks.enabled"
    static let quitOnClose = "quitOnClose.enabled"
    static let quitOnCloseExceptions = "quitOnClose.exceptions"
    static let windowManagement = "windows.enabled"
    static let windowGap = "windows.gap"
    static let greenButton = "greenButton.enabled"
    static let focusFollowsMouse = "focusFollowsMouse.enabled"
    static let focusFollowsMouseDelay = "focusFollowsMouse.delay"
    static let focusFollowsMouseRaise = "focusFollowsMouse.raise"

    // Mouse
    static let scroll = "scroll.enabled"
    static let scrollVertical = "scroll.vertical"
    static let scrollHorizontal = "scroll.horizontal"
    static let mouseAcceleration = "mouseAcceleration.enabled"

    // Capture
    static let screenshot = "screenshot.enabled"
    static let screenshotQuality = "screenshot.quality"
    static let captureText = "captureText.enabled"
    static let colorPicker = "colorPicker.enabled"
    static let colorFormat = "colorPicker.format"

    // Keep awake
    static let keepAwakeDisplay = "keepAwake.display"
    static let blockMusic = "music.block"

    static let launchAtLoginSet = "general.launchAtLoginSet"
    static let showMenuBarIcon = "general.menuBarIcon"

    static func shortcutKey(_ command: String) -> String { "shortcut.\(command)" }

    static let defaults: [String: Any] = [
        launcher: true,
        launcherShowRecent: true,
        launcherSearchEngine: "google",
        launcherAppScopes: [String](),
        clipboard: true,
        clipboardLimit: 1000,
        clipboardDays: 30,
        clipboardIgnoredApps: [String](),
        clipboardRecognizeText: true,
        calculator: true,
        calculatorRates: true,
        dictionary: true,
        emoji: true,
        emojiSkinTone: 0,
        files: true,
        filesScopes: ["~", "/Applications"],
        filesIgnored: ["~/Library", "~/go/pkg", "node_modules", ".build", "DerivedData", "Pods", "__pycache__", "target", "venv",
                       "site-packages", "bower_components", ".gradle"],
        filesInLauncher: true,
        uninstaller: true,
        spaces: true,
        spacesSwipe: true,
        switcher: true,
        dockPreview: true,
        dockPreviewDelay: 0.25,
        dockPreviewKeepDock: true,
        dockClicks: true,
        quitOnClose: true,
        quitOnCloseExceptions: [String](),
        windowManagement: true,
        windowGap: 0.0,
        greenButton: true,
        focusFollowsMouse: true,
        focusFollowsMouseDelay: 0.15,
        focusFollowsMouseRaise: false,
        scroll: true,
        scrollVertical: true,
        scrollHorizontal: true,
        mouseAcceleration: true,
        screenshot: true,
        screenshotQuality: 101.0,
        captureText: true,
        colorPicker: true,
        colorFormat: "hex",
        keepAwakeDisplay: true,
        blockMusic: true,
        showMenuBarIcon: true,
    ]

    static var store: UserDefaults { .standard }
    static func bool(_ key: String) -> Bool { store.bool(forKey: key) }
    static func double(_ key: String) -> Double { store.double(forKey: key) }
    static func int(_ key: String) -> Int { store.integer(forKey: key) }
    static func string(_ key: String) -> String { store.string(forKey: key) ?? "" }
    static func strings(_ key: String) -> [String] { store.stringArray(forKey: key) ?? [] }
}
