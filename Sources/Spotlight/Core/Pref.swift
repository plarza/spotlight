import Foundation

/// Every setting Spotlight stores, each with what it is until changed.
/// Shortcuts are not here: each command's shortcut lives under
/// `Pref.shortcutKey(command id)`.
nonisolated enum Pref {
    /// A setting's key in the defaults, and its value until changed.
    struct Key<Value: Sendable>: Registered {
        let key: String
        let initial: Value

        init(_ key: String, _ initial: Value) {
            self.key = key
            self.initial = initial
        }

        var value: Value {
            get { store.object(forKey: key) as? Value ?? initial }
            nonmutating set { store.set(newValue, forKey: key) }
        }

        var initialObject: Any { initial }
    }

    protocol Registered: Sendable {
        var key: String { get }
        var initialObject: Any { get }
    }

    // Launcher
    static let launcher = Key("launcher.enabled", true)
    static let launcherShowRecent = Key("launcher.showRecent", true)
    static let launcherSearchEngine = Key("launcher.searchEngine", "google")
    static let launcherAppScopes = Key("launcher.appScopes", [String]())

    // Search tools
    static let clipboard = Key("clipboard.enabled", true)
    static let clipboardLimit = Key("clipboard.limit", 1000)
    static let clipboardDays = Key("clipboard.days", 30)
    static let clipboardIgnoredApps = Key("clipboard.ignoredApps", [String]())
    static let clipboardRecognizeText = Key("clipboard.recognizeText", true)
    static let calculator = Key("calculator.enabled", true)
    static let calculatorRates = Key("calculator.rates", true)
    static let dictionary = Key("dictionary.enabled", true)
    static let translate = Key("translate.enabled", true)
    static let recall = Key("recall.enabled", true)
    /// Off until he asks for it: it marks what is written in other apps.
    static let spelling = Key("spelling.enabled", false)
    static let spellingKnown = Key("spelling.known", [String]())
    static let spellingIgnored = Key("spelling.ignored", [String]())
    static let agenda = Key("agenda.enabled", true)
    static let emoji = Key("emoji.enabled", true)
    static let emojiSkinTone = Key("emoji.skinTone", 0)
    static let files = Key("files.enabled", true)
    static let filesScopes = Key("files.scopes", ["~", "/Applications"])
    static let filesIgnored = Key("files.ignored", ["~/Library", "~/go/pkg", "node_modules", ".build", "DerivedData", "Pods",
                                                    "__pycache__", "target", "venv", "site-packages", "bower_components", ".gradle"])
    static let filesInLauncher = Key("files.inLauncher", true)
    static let uninstaller = Key("uninstaller.enabled", true)
    static let menus = Key("menus.enabled", true)
    static let selection = Key("selection.enabled", true)
    static let snippets = Key("snippets.enabled", true)

    // Rewind: off until he asks for it.
    static let rewind = Key("rewind.enabled", false)
    /// In gigabytes.
    static let rewindRoom = Key("rewind.room", 8)
    static let rewindIgnored = Key("rewind.ignored", ["com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop", "me.proton.pass.electron", "me.proton.pass.catalyst", "com.apple.Passwords",
                                                      "com.apple.keychainaccess", "com.dashlane.Dashlane", "org.keepassxc.keepassxc", "com.apple.systempreferences"])

    // Dictation
    static let dictation = Key("dictation.enabled", true)
    static let dictationKey = Key("dictation.key", "fn")
    static let dictationMicrophone = Key("dictation.microphone", "")
    /// A speech model's id in Resources/models.json.
    static let dictationModel = Key("dictation.model", "parakeet-unified-en-0.6b")
    /// Empty: as it's heard.
    static let dictationLanguage = Key("dictation.language", "")
    /// How many are kept, 0 for none, and for how many days, 0 for always.
    static let dictationKeep = Key("dictation.keep", 256)
    static let dictationDays = Key("dictation.days", 0)
    static let dictationSound = Key("dictation.sound", false)
    static let dictationTidy = Key("dictation.tidy", true)
    static let dictationWords = Key("dictation.words", [String]())

    // Spaces
    static let spaces = Key("spaces.enabled", true)
    static let spacesSwipe = Key("spaces.swipe", true)

    // Windows
    static let switcher = Key("switcher.enabled", true)
    static let dockPreview = Key("dockPreview.enabled", true)
    static let dockPreviewDelay = Key("dockPreview.delay", 0.25)
    static let dockPreviewKeepDock = Key("dockPreview.keepDockVisible", true)
    static let dockClicks = Key("dockClicks.enabled", true)
    static let quitOnClose = Key("quitOnClose.enabled", true)
    static let quitOnCloseExceptions = Key("quitOnClose.exceptions", [String]())
    static let windowManagement = Key("windows.enabled", true)
    static let windowGap = Key("windows.gap", 0.0)
    static let greenButton = Key("greenButton.enabled", true)
    static let focusFollowsMouse = Key("focusFollowsMouse.enabled", true)
    static let focusFollowsMouseDelay = Key("focusFollowsMouse.delay", 0.15)
    static let focusFollowsMouseRaise = Key("focusFollowsMouse.raise", false)

    // Mouse
    static let scroll = Key("scroll.enabled", true)
    static let scrollVertical = Key("scroll.vertical", true)
    static let scrollHorizontal = Key("scroll.horizontal", true)
    static let mouseAcceleration = Key("mouseAcceleration.enabled", true)

    // Capture
    static let screenshot = Key("screenshot.enabled", true)
    static let screenshotQuality = Key("screenshot.quality", 101.0)
    static let captureText = Key("captureText.enabled", true)
    static let colorPicker = Key("colorPicker.enabled", true)
    static let colorFormat = Key("colorPicker.format", "hex")

    // Keep awake
    static let keepAwakeDisplay = Key("keepAwake.display", true)
    static let blockMusic = Key("music.block", true)

    static let launchAtLoginSet = Key("general.launchAtLoginSet", false)
    static let showMenuBarIcon = Key("general.menuBarIcon", true)

    static func shortcutKey(_ command: String) -> String { "shortcut.\(command)" }

    /// Every setting with a default: registered at launch, carried by a
    /// backup, and watched for changes.
    static let all: [any Registered] = [
        launcher, launcherShowRecent, launcherSearchEngine, launcherAppScopes, clipboard, clipboardLimit, clipboardDays, clipboardIgnoredApps,
        clipboardRecognizeText, calculator, calculatorRates, dictionary, translate, recall, spelling, spellingKnown, spellingIgnored, agenda, emoji, emojiSkinTone, files, filesScopes, filesIgnored,
        filesInLauncher, uninstaller, menus, selection, snippets, dictation, dictationKey, dictationMicrophone, dictationModel, dictationLanguage, dictationKeep, dictationDays, dictationSound, dictationTidy, dictationWords, rewind, rewindRoom, rewindIgnored, spaces, spacesSwipe, switcher, dockPreview, dockPreviewDelay, dockPreviewKeepDock, dockClicks,
        quitOnClose, quitOnCloseExceptions, windowManagement, windowGap, greenButton, focusFollowsMouse, focusFollowsMouseDelay,
        focusFollowsMouseRaise, scroll, scrollVertical, scrollHorizontal, mouseAcceleration, screenshot, screenshotQuality,
        captureText, colorPicker, colorFormat, keepAwakeDisplay, blockMusic, showMenuBarIcon,
    ]

    static var defaults: [String: Any] { Dictionary(uniqueKeysWithValues: all.map { ($0.key, $0.initialObject) }) }

    nonisolated(unsafe) static let store = Store.isInstalled ? UserDefaults.standard : UserDefaults(suiteName: "network.aza.spotlight.lab")!
    static func string(_ key: String) -> String { store.string(forKey: key) ?? "" }
}
