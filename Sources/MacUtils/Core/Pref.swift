import Foundation

/// Every setting MacUtils stores, with its default.
enum Pref {
    static let spaces = "spaces.enabled"
    static let spacesSwipe = "spaces.swipe"
    static let spacesPrevious = "spaces.previous"
    static let spacesNext = "spaces.next"
    static func spacesNumber(_ number: Int) -> String { "spaces.number.\(number)" }

    static let switcher = "switcher.enabled"
    static let switcherShortcut = "switcher.shortcut"

    static let dockPreview = "dockPreview.enabled"
    static let dockPreviewDelay = "dockPreview.delay"
    static let dockPreviewKeepDock = "dockPreview.keepDockVisible"

    static let dockClicks = "dockClicks.enabled"

    static let quitOnClose = "quitOnClose.enabled"
    static let quitOnCloseExceptions = "quitOnClose.exceptions"

    static let greenButton = "greenButton.enabled"

    static let focusFollowsMouse = "focusFollowsMouse.enabled"
    static let focusFollowsMouseDelay = "focusFollowsMouse.delay"
    static let focusFollowsMouseRaise = "focusFollowsMouse.raise"

    static let scroll = "scroll.enabled"
    static let scrollVertical = "scroll.vertical"
    static let scrollHorizontal = "scroll.horizontal"

    static let mouseAcceleration = "mouseAcceleration.enabled"

    static let screenshot = "screenshot.enabled"
    static let screenshotShortcut = "screenshot.shortcut"
    static let screenshotLossless = "screenshot.lossless"
    static let screenshotQuality = "screenshot.quality"

    static let launchAtLoginSet = "general.launchAtLoginSet"

    static let defaults: [String: Any] = {
        var values: [String: Any] = [
            spaces: true,
            spacesSwipe: true,
            spacesPrevious: Shortcut(key: 123, [.control]).rawValue,
            spacesNext: Shortcut(key: 124, [.control]).rawValue,
            switcher: true,
            switcherShortcut: Shortcut(key: 48, [.command]).rawValue,
            dockPreview: true,
            dockPreviewDelay: 0.25,
            dockPreviewKeepDock: true,
            dockClicks: true,
            quitOnClose: true,
            quitOnCloseExceptions: [String](),
            greenButton: true,
            focusFollowsMouse: true,
            focusFollowsMouseDelay: 0.15,
            focusFollowsMouseRaise: false,
            scroll: true,
            scrollVertical: true,
            scrollHorizontal: true,
            mouseAcceleration: true,
            screenshot: true,
            screenshotShortcut: Shortcut(key: 1, [.command, .shift]).rawValue,
            screenshotLossless: true,
            screenshotQuality: 90.0,
        ]
        // ⌃1 … ⌃9, the keys macOS itself offers for "Switch to Desktop N".
        let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        for (index, key) in digits.enumerated() {
            values[spacesNumber(index + 1)] = Shortcut(key: key, [.control]).rawValue
        }
        return values
    }()

    static var store: UserDefaults { .standard }
    static func bool(_ key: String) -> Bool { store.bool(forKey: key) }
    static func double(_ key: String) -> Double { store.double(forKey: key) }
    static func shortcut(_ key: String) -> Shortcut? {
        Shortcut(rawValue: store.string(forKey: key) ?? "")
    }
    static func strings(_ key: String) -> [String] { store.stringArray(forKey: key) ?? [] }
}
