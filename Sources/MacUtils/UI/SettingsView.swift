import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case spaces = "Spaces"
        case switcher = "App Switcher"
        case dock = "Dock"
        case windows = "Windows"
        case mouse = "Mouse"
        case screenshot = "Screenshot"
        case general = "General"

        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .spaces: return "rectangle.split.3x1"
            case .switcher: return "square.on.square"
            case .dock: return "dock.rectangle"
            case .windows: return "macwindow"
            case .mouse: return "computermouse"
            case .screenshot: return "camera.viewfinder"
            case .general: return "gearshape"
            }
        }
    }

    @State private var pane: Pane? = AXIsProcessTrusted() ? .spaces : .general

    var body: some View {
        NavigationSplitView {
            List(selection: $pane) {
                Section {
                    ForEach(Pane.allCases.filter { $0 != .general }) { pane in
                        Label(pane.rawValue, systemImage: pane.symbol).tag(pane)
                    }
                }
                Section {
                    Label(Pane.general.rawValue, systemImage: Pane.general.symbol).tag(Pane.general)
                }
            }
            .navigationSplitViewColumnWidth(190)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch pane ?? .general {
                case .spaces: SpacesPane()
                case .switcher: SwitcherPane()
                case .dock: DockPane()
                case .windows: WindowsPane()
                case .mouse: MousePane()
                case .screenshot: ScreenshotPane()
                case .general: GeneralPane()
                }
            }
            .formStyle(.grouped)
            .navigationTitle((pane ?? .general).rawValue)
        }
        .frame(width: 700, height: 500)
    }
}

// MARK: Panes

private struct SpacesPane: View {
    @AppStorage(Pref.spaces) private var enabled = true
    @AppStorage(Pref.spacesSwipe) private var swipe = true

    var body: some View {
        Form {
            Section {
                Toggle("Instant Space switching", isOn: $enabled)
            } footer: {
                Text("Changes Spaces with no slide animation.")
            }
            Group {
                Section {
                    Toggle("Trackpad swipes", isOn: $swipe)
                } footer: {
                    Text("Three- and four-finger swipes between Spaces switch instantly too.")
                }
                Section("Shortcuts") {
                    ShortcutField("Previous Space", key: Pref.spacesPrevious)
                    ShortcutField("Next Space", key: Pref.spacesNext)
                    ForEach(1...9, id: \.self) { number in
                        ShortcutField("Space \(number)", key: Pref.spacesNumber(number))
                    }
                }
            }
            .disabled(!enabled)
        }
    }
}

private struct SwitcherPane: View {
    @AppStorage(Pref.switcher) private var enabled = true

    var body: some View {
        Form {
            Section {
                Toggle("App switcher", isOn: $enabled)
            } footer: {
                Text("Switches between every window on every Space, most recently used first, with a live preview of each. Apps with no window come last; Finder appears only when it has a window open.")
            }
            Section {
                ShortcutField("Switch windows", key: Pref.switcherShortcut, needsModifier: true)
            } footer: {
                Text("Hold the modifier and press the key to move forward, with ⇧ to move back. Let go to switch, or press ⎋ to cancel. The ✕ on a card closes that window, or quits an app that has none.")
            }
            .disabled(!enabled)
        }
    }
}

private struct DockPane: View {
    @AppStorage(Pref.dockPreview) private var preview = true
    @AppStorage(Pref.dockPreviewDelay) private var delay = 0.25
    @AppStorage(Pref.dockPreviewKeepDock) private var keepDock = true
    @AppStorage(Pref.dockClicks) private var clicks = true

    var body: some View {
        Form {
            Section {
                Toggle("Dock preview", isOn: $preview)
                Group {
                    DurationSlider(title: "Show after", value: $delay, range: 0.1...1)
                    Toggle("Keep the Dock visible while previewing", isOn: $keepDock)
                }
                .disabled(!preview)
            } footer: {
                Text("Hover a Dock icon to see that app's windows, from every Space. Click one to go to it; its ✕ closes it.")
            }
            Section {
                Toggle("Dock clicks", isOn: $clicks)
            } footer: {
                Text("Clicking the Dock icon of the app in front hides it.")
            }
        }
    }
}

private struct WindowsPane: View {
    @AppStorage(Pref.quitOnClose) private var quitOnClose = true
    @AppStorage(Pref.greenButton) private var greenButton = true
    @AppStorage(Pref.focusFollowsMouse) private var focus = true
    @AppStorage(Pref.focusFollowsMouseDelay) private var focusDelay = 0.15
    @AppStorage(Pref.focusFollowsMouseRaise) private var raise = false

    var body: some View {
        Form {
            Section {
                Toggle("Quit on close", isOn: $quitOnClose)
                ExceptionList().disabled(!quitOnClose)
            } footer: {
                Text("Closing an app's last window quits the app. Apps listed here keep running.")
            }
            Section {
                Toggle("Green-button maximize", isOn: $greenButton)
            } footer: {
                Text("The green button fills the screen instead of going full screen; click it again to put the window back. Hold a modifier for the usual behavior.")
            }
            Section {
                Toggle("Focus follows mouse", isOn: $focus)
                Group {
                    DurationSlider(title: "Focus after", value: $focusDelay, range: 0.05...1)
                    Toggle("Bring the window to the front", isOn: $raise)
                }
                .disabled(!focus)
            } footer: {
                Text("The window under the pointer gets the keyboard.")
            }
        }
    }
}

private struct MousePane: View {
    @AppStorage(Pref.scroll) private var scroll = true
    @AppStorage(Pref.scrollVertical) private var vertical = true
    @AppStorage(Pref.scrollHorizontal) private var horizontal = true
    @AppStorage(Pref.mouseAcceleration) private var acceleration = true

    var body: some View {
        Form {
            Section {
                Toggle("Invert mouse scrolling", isOn: $scroll)
                Group {
                    Toggle("Vertical", isOn: $vertical)
                    Toggle("Horizontal", isOn: $horizontal)
                }
                .disabled(!scroll)
            } footer: {
                Text("Reverses the mouse wheel only. The trackpad keeps the direction set in System Settings.")
            }
            Section {
                Toggle("Disable mouse acceleration", isOn: $acceleration)
            } footer: {
                Text("The pointer moves the same distance however fast the mouse moves. The trackpad is not affected.")
            }
        }
    }
}

private struct ScreenshotPane: View {
    @AppStorage(Pref.screenshot) private var enabled = true
    @AppStorage(Pref.screenshotLossless) private var lossless = true
    @AppStorage(Pref.screenshotQuality) private var quality = 90.0

    var body: some View {
        Form {
            Section {
                Toggle("Area screenshot", isOn: $enabled)
            } footer: {
                Text("Drag out an area. It is saved as a WebP and copied to the clipboard. ⎋ cancels.")
            }
            Group {
                Section {
                    ShortcutField("Take screenshot", key: Pref.screenshotShortcut)
                }
                Section {
                    Picker("Compression", selection: $lossless) {
                        Text("Lossless").tag(true)
                        Text("Lossy").tag(false)
                    }
                    if !lossless {
                        LabeledContent("Quality") {
                            HStack {
                                Slider(value: $quality, in: 50...100, step: 5)
                                Text("\(Int(quality))").monospacedDigit().frame(width: 28, alignment: .trailing)
                            }
                        }
                    }
                    LabeledContent("Saves to") {
                        Text((Screenshot.folder.path as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("Screenshots go to the folder macOS saves its own to. Change it in the Screenshot app's Options (⌘⇧5).")
                }
            }
            .disabled(!enabled)
        }
    }
}

private struct GeneralPane: View {
    @ObservedObject private var permissions = Permissions.shared
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { wanted in
                        try? wanted ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }))
            }
            .onAppear { launchAtLogin = SMAppService.mainApp.status == .enabled }
            Section {
                PermissionRow(
                    title: "Accessibility", detail: "Needed by everything except screenshots and mouse acceleration.",
                    granted: permissions.accessibility, grant: permissions.requestAccessibility)
                PermissionRow(
                    title: "Screen Recording", detail: "Needed for window previews and screenshots.",
                    granted: permissions.screenRecording, grant: permissions.requestScreenRecording)
                if !permissions.screenRecording {
                    LabeledContent("Screen Recording takes effect after a relaunch.") {
                        Button("Relaunch", action: Permissions.relaunch)
                    }
                    .font(.callout)
                }
            } header: {
                Text("Permissions")
            }
            Section {
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")
            }
        }
    }
}

// MARK: Parts

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let grant: () -> Void

    var body: some View {
        LabeledContent {
            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.green)
            } else {
                Button("Grant…", action: grant)
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }
}

/// A slider for a short delay, labelled in seconds.
private struct DurationSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range)
                Text(String(format: "%.2f s", value)).monospacedDigit().frame(width: 48, alignment: .trailing)
            }
        }
    }
}

/// The apps that quit on close leaves running.
private struct ExceptionList: View {
    @State private var apps = Pref.strings(Pref.quitOnCloseExceptions)

    var body: some View {
        ForEach(apps, id: \.self) { id in
            LabeledContent {
                Button { save(apps.filter { $0 != id }) } label: { Image(systemName: "minus.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.tertiary)
                    .help("Remove")
            } label: {
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                HStack(spacing: 8) {
                    if let url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
                    }
                    Text(url.map { FileManager.default.displayName(atPath: $0.path) } ?? id)
                }
            }
        }
        Button("Add App…", action: add)
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        save(apps + ids.filter { !apps.contains($0) })
    }

    private func save(_ ids: [String]) {
        apps = ids
        Pref.store.set(ids, forKey: Pref.quitOnCloseExceptions)
    }
}
