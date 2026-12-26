import AppKit
import Carbon.HIToolbox
import UniformTypeIdentifiers

/// The launcher's rows, with the actions each kind of thing offers.
enum Items {
    // MARK: Apps

    static func app(_ app: AppCatalog.App) -> Item {
        let url = URL(fileURLWithPath: app.path)
        let memory = LauncherMemory.shared
        let running = RunningApps.app(at: app.path)
        var actions = [
            LauncherAction("Open", symbol: "arrow.up.forward.app") {
                AppCatalog.open(app.path)
                return .close
            },
            LauncherAction("Show in Finder", symbol: "folder", key: .command(kVK_Return)) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                return .close
            },
        ]
        actions += entryActions(app.id, name: app.name, path: app.path)
        if let running {
            actions += [
                LauncherAction("Quit", symbol: "xmark.circle", key: .command(kVK_ANSI_Q, .control)) { running.terminate(); return .refresh },
                LauncherAction("Restart", symbol: "arrow.clockwise", key: .command(kVK_ANSI_R)) { restart(running, url); return .close },
                LauncherAction("Force quit", symbol: "bolt.circle", key: .command(kVK_ANSI_Q, [.control, .option]), destructive: true) {
                    running.forceTerminate(); return .refresh },
            ]
        }
        if Pref.uninstaller.value, Uninstaller.canUninstall(app.path) {
            actions.append(LauncherAction("Uninstall…", symbol: "trash", key: .command(kVK_Delete), destructive: true) {
                .push(UninstallScreen(app: app)) })
        }
        var details = ["Application"]
        if running != nil { details.append("Running") }
        if let alias = memory.alias(app.id) { details.append("“\(alias)”") }
        let shortcut = AppShortcuts.shortcut(for: app.path)?.description ?? ""
        var item = Item(id: app.id, title: app.name, subtitle: details.joined(separator: " · "), icon: .file(app.path),
                        accessory: shortcut, actions: actions)
        item.drag = .files([url])
        return item
    }

    private static func restart(_ app: NSRunningApplication, _ url: URL) {
        app.terminate()
        Task {
            for _ in 0..<50 where !app.isTerminated { try? await Task.sleep(for: .milliseconds(100)) }
            guard app.isTerminated else { return }
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// What every findable entry offers: favorites, aliases, shortcuts,
    /// hiding, forgetting.
    private static func entryActions(_ id: String, name: String, path: String?) -> [LauncherAction] {
        let memory = LauncherMemory.shared
        var actions = [
            LauncherAction(memory.isFavorite(id) ? "Remove from favourites" : "Add to favourites", symbol: memory.isFavorite(id) ? "star.slash" : "star",
                           key: .command(kVK_ANSI_F, .shift)) {
                memory.toggleFavorite(id)
                return .refresh
            },
            LauncherAction(memory.alias(id) == nil ? "Set alias…" : "Change alias…", symbol: "character.cursor.ibeam", key: .command(kVK_ANSI_A, .shift)) {
                .push(AliasScreen(id: id, name: name))
            },
        ]
        if memory.isFavorite(id) {
            actions += [
                LauncherAction("Move favourite up", symbol: "arrow.up", key: .command(kVK_UpArrow, .option)) { memory.moveFavorite(id, by: -1); return .refresh },
                LauncherAction("Move favourite down", symbol: "arrow.down", key: .command(kVK_DownArrow, .option)) { memory.moveFavorite(id, by: 1); return .refresh },
            ]
        }
        if let path {
            actions.append(LauncherAction(AppShortcuts.shortcut(for: path) == nil ? "Set shortcut…" : "Change shortcut…", symbol: "command",
                                          key: .command(kVK_ANSI_K, .shift)) { .push(ShortcutScreen(target: .app(path), name: name)) })
            actions.append(LauncherAction("Copy path", symbol: "doc.on.doc", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(path); return .close })
        }
        actions.append(LauncherAction("Hide from search", symbol: "eye.slash", key: .command(kVK_ANSI_H, .shift)) {
            memory.setHidden(true, id)
            RootScreen.shared.prepare()
            return .refresh
        })
        if memory.hasLearned(id) {
            actions.append(LauncherAction("Reset ranking", symbol: "arrow.counterclockwise") { memory.forget(id); return .refresh })
        }
        return actions
    }

    static func appVerb(_ kind: String, _ app: AppCatalog.App) -> Item? {
        let url = URL(fileURLWithPath: app.path)
        let running = RunningApps.app(at: app.path)
        let (title, symbol, action): (String, String, () -> Outcome)
        switch kind {
        case "quit":
            guard let running else { return nil }
            (title, symbol, action) = ("Quit \(app.name)", "xmark.circle", { running.terminate(); return .close })
        case "forceQuit":
            guard let running else { return nil }
            (title, symbol, action) = ("Force Quit \(app.name)", "bolt.circle", { running.forceTerminate(); return .close })
        case "restart":
            guard let running else { return nil }
            (title, symbol, action) = ("Restart \(app.name)", "arrow.clockwise", { restart(running, url); return .close })
        case "hide":
            guard let running else { return nil }
            (title, symbol, action) = ("Hide \(app.name)", "eye.slash", { running.hide(); return .close })
        case "uninstall":
            guard Uninstaller.canUninstall(app.path) else { return nil }
            (title, symbol, action) = ("Uninstall \(app.name)…", "trash", { .push(UninstallScreen(app: app)) })
        case "reveal":
            (title, symbol, action) = ("Show \(app.name) in Finder", "folder", { NSWorkspace.shared.activateFileViewerSelecting([url]); return .close })
        default:
            return nil
        }
        return Item(id: "verb:\(kind):\(app.path)", title: title, subtitle: "Application · " + app.path.abbreviatingTilde, icon: .file(app.path),
                    actions: [LauncherAction(title, symbol: symbol, perform: action)], learns: false)
    }

    /// One verb for several apps: "Quit Slack, Zoom and Discord".
    static func appVerb(_ kind: String, _ apps: [AppCatalog.App]) -> Item? {
        if apps.count == 1 { return appVerb(kind, apps[0]) }
        let items = apps.compactMap { appVerb(kind, $0) }
        guard !items.isEmpty, let first = items.first?.primary else { return nil }
        let names = apps.filter { app in items.contains { $0.id.hasSuffix(":" + app.path) } }.map(\.name)
        let verb: String
        switch kind {
        case "quit": verb = "Quit"
        case "forceQuit": verb = "Force quit"
        case "restart": verb = "Restart"
        case "hide": verb = "Hide"
        default: return nil
        }
        let joined = names.count > 4 ? "\(names.count) Apps" : ListFormatter.localizedString(byJoining: names)
        let title = "\(verb) \(joined)"
        let actions = items.compactMap(\.primary)
        return Item(id: "verb:\(kind):" + apps.map(\.path).joined(separator: "|"), title: title,
                    subtitle: names.count > 4 ? names.joined(separator: ", ") : "\(names.count) apps",
                    icon: .file(apps[0].path), actions: [LauncherAction(title, symbol: first.symbol) {
            for action in actions { _ = action.perform() }
            return .close
        }], learns: false)
    }

    // MARK: System Settings and commands

    static func pane(_ pane: SettingsPanes.Pane) -> Item {
        Item(id: pane.item, title: pane.name.text, subtitle: "System Settings", icon: .file(pane.path),
             actions: [LauncherAction("Open", symbol: "gearshape") { SettingsPanes.open(pane); return .close }]
                + entryActions(pane.item, name: pane.name.text, path: nil))
    }

    static func command(_ command: Command) -> Item {
        let id = "command:" + command.id
        var title = command.title
        if let state = command.state {
            let on = state()
            if command.id.hasPrefix("toggle.") { title = (on ? "Turn Off " : "Turn On ") + command.title }
            else if command.id == "awake.toggle", on { title = "Stop keeping awake" }
        }
        // A command that opens a launcher screen keeps the launcher open.
        let opensScreen = (command.group == "Launcher" && command.id != "launcher.open") || command.id == "app.settings"
        var actions = [LauncherAction(title, symbol: command.symbol) {
            if opensScreen {
                command.run()
                return .stay
            }
            // Gone first: window commands act on the window in front.
            Launcher.shared.close()
            command.run()
            if let state = command.state, command.id.hasPrefix("toggle.") {
                Toast.show("\(command.title) \(state() ? "on" : "off")", symbol: command.symbol)
            }
            return .stay
        }]
        actions.append(LauncherAction(command.shortcut == nil ? "Set shortcut…" : "Change shortcut…", symbol: "command",
                                      key: .command(kVK_ANSI_K, .shift)) { .push(ShortcutScreen(target: .command(command.id), name: command.title)) })
        actions += entryActions(id, name: command.title, path: nil).filter { $0.title != "Copy path" }
        var details = [command.group]
        if let alias = LauncherMemory.shared.alias(id) { details.append("“\(alias)”") }
        return Item(id: id, title: title, subtitle: details.joined(separator: " · "), icon: icon(command),
                    accessory: command.shortcut?.description ?? "", actions: actions)
    }

    /// A command's picture: where a window command puts the window, or its
    /// symbol in its group's colour.
    static func icon(_ command: Command) -> ItemIcon {
        let placement = command.id.hasPrefix("window.") ? WindowManager.Placement(rawValue: String(command.id.dropFirst(7))) : nil
        return placement?.spec.glyph.map(ItemIcon.layout) ?? .tile(command.symbol, tint(command.group))
    }

    /// Each group of commands has a colour, the way macOS colours actions.
    static func tint(_ group: String) -> NSColor {
        switch group {
        case "Window": return .systemBlue
        case "Space": return .systemIndigo
        case "Capture": return .systemOrange
        case "Launcher": return .systemPurple
        case "System": return .systemBrown
        case "Setting": return .systemGray
        default: return .systemTeal
        }
    }

    /// Apple's own app icons, for answers of their kind.
    enum Apps {
        static let calculator = "/System/Applications/Calculator.app"
        static let clock = "/System/Applications/Clock.app"
        static let calendar = "/System/Applications/Calendar.app"
        static let dictionary = "/System/Applications/Dictionary.app"
        static let finder = "/System/Library/CoreServices/Finder.app"
        /// The browser links open in. Asked once a minute at most: asking
        /// Launch Services every keystroke adds up.
        static var browser: String {
            if isPlain { return "/System/Cryptexes/App/System/Applications/Safari.app" }
            if let cached = cachedBrowser, Date().timeIntervalSince(cached.at) < 60 { return cached.path }
            let path = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://apple.com")!)?.path ?? "/Applications/Safari.app"
            cachedBrowser = (path, Date())
            return path
        }
        /// Safari in place of the browser chosen, for the README's pictures.
        static var isPlain = false
        private static var cachedBrowser: (path: String, at: Date)?
    }

    // MARK: Answers

    static func calculation(_ result: Calculator.Result) -> Item {
        var item = Item(id: "answer:calc", title: result.value,
             icon: .file(result.label == "Time zone" ? Apps.clock : result.label == "Date" ? Apps.calendar : Apps.calculator),
             actions: result.isPending ? [] : [
                LauncherAction("Copy answer", symbol: "doc.on.doc") { Paste.copy(result.value); return .close },
                LauncherAction("Copy number", symbol: "number", key: .command(kVK_Return)) { Paste.copy(result.plain); return .close },
                LauncherAction("Paste answer", symbol: "doc.on.clipboard", key: .command(kVK_Return, .shift)) { Paste.text(result.value); return .close },
             ], learns: false, rich: Answer(value: result.value, detail: result.question, label: result.label, unit: result.unit, note: result.note,
                                                icon: result.label == "Time zone" ? Apps.clock : result.label == "Date" ? Apps.calendar : Apps.calculator))
        if !result.isPending { item.drag = .text(result.value) }
        return item
    }

    static func color(_ color: ColorValue) -> Item {
        let values = [color.hex, color.rgb, color.hsl]
        var item = Item(id: "answer:color", title: color.hex, actions: [
            LauncherAction("Copy HEX", symbol: "number") { Paste.copy(color.hex); return .close },
            LauncherAction("Copy RGB", symbol: "paintpalette", key: .command(kVK_Return)) { Paste.copy(color.rgb); return .close },
            LauncherAction("Copy HSL", symbol: "paintpalette", key: .command(kVK_Return, .shift)) { Paste.copy(color.hsl); return .close },
        ], learns: false, rich: Answer(value: color.hex, detail: values.dropFirst().joined(separator: "   ·   "), label: "Colour", color: color.color),
           preview: .color(color.color, values))
        item.drag = .text(color.hex)
        return item
    }

    /// `close`: a word spelled much like what was typed. A line each, since there may be six.
    static func definition(_ page: Definitions.Page, close: Bool = false) -> Item {
        Item(id: "answer:define:\(page.word)", title: page.word, subtitle: close ? page.summary : "", icon: .file(Apps.dictionary), actions: [
            LauncherAction("Show definition", symbol: "character.book.closed") { .push(DefinitionScreen(word: page.word)) },
            LauncherAction("Copy word", symbol: "textformat", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(page.word); return .close },
            LauncherAction("Copy definition", symbol: "doc.on.doc", key: .command(kVK_Return)) { Paste.copy(page.plain); return .close },
            LauncherAction("Open in Dictionary", symbol: "book", key: .command(kVK_ANSI_D)) { Definitions.openInDictionary(page.word); return .close },
        ], learns: false, rich: close ? nil : DefinitionRow(page: page), preview: .definition(page))
    }

    /// `answer`: nil while it is being translated.
    static func translation(_ wish: Translator.Wish, _ answer: Translator.Answer?) -> Item {
        let id = "answer:translate"
        switch answer {
        case .text(let text, let from):
            var item = Item(id: id, title: text, actions: [
                LauncherAction("Copy translation", symbol: "doc.on.doc") { Paste.copy(text); return .close },
                LauncherAction("Paste translation", symbol: "doc.on.clipboard", key: .command(kVK_Return)) { Paste.text(text); return .close },
                LauncherAction("Say it", symbol: "speaker.wave.2", key: .command(kVK_ANSI_S)) { Voice.say(text, in: wish.to); return .stay },
                LauncherAction("Copy original", symbol: "text.quote", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(wish.text); return .close },
            ], learns: false, rich: TranslationRow(text: text, asked: wish.text, from: from, to: wish.to))
            item.drag = .text(text)
            return item
        case .missing:
            return Item(id: id, title: "\(Translator.name(wish.to)) isn’t downloaded", subtitle: "Add it under Translation Languages in System Settings", icon: .tile("character.bubble", .systemBlue), actions: [LauncherAction("Open Language & Region", symbol: "gearshape") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension")!); return .close
            }], learns: false)
        case .failed: return note("Couldn’t translate “\(wish.text)”", symbol: "character.bubble")
        case nil: return Item(id: id, title: "Translating…", actions: [], learns: false, rich: TranslationRow(text: nil, asked: wish.text, from: nil, to: wish.to))
        }
    }

    // MARK: Emoji, clips and files

    static func emoji(_ emoji: EmojiCatalog.Emoji) -> Item {
        let character = emoji.preferred
        var item = Item(id: "emoji:" + emoji.character, title: emoji.name.capitalizedFirst, icon: .emoji(character), accessory: "",
                    actions: [
                        LauncherAction("Paste emoji", symbol: "face.smiling") {
                            EmojiCatalog.Usage.shared.used(emoji.character)
                            Paste.text(character)
                            return .close
                        },
                        LauncherAction("Copy emoji", symbol: "doc.on.doc", key: .command(kVK_Return)) {
                            EmojiCatalog.Usage.shared.used(emoji.character)
                            Paste.copy(character)
                            return .close
                        },
                        LauncherAction("Copy name", symbol: "textformat", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(emoji.name); return .close },
                    ], learns: false)
        item.drag = .text(character)
        return item
    }

    /// Today, asked for once a minute: rows by the thousand ask.
    private static var day: Date {
        if let (day, at) = today, at.timeIntervalSinceNow > -60 { return day }
        let day = Calendar.current.startOfDay(for: .now)
        today = (day, .now)
        return day
    }
    private static var today: (day: Date, at: Date)?

    /// A clip's row, kept until something about it changes: there may be thousands.
    static func clip(_ clip: ClipboardHistory.Clip) -> Item {
        let state = ClipState(date: clip.date, pinned: clip.pinned, read: clip.recognized != nil, day: day)
        if let (known, item) = clips[clip.id], known == state { return item }
        if clips.count > ClipboardHistory.shared.count + 256 { clips.removeAll() }
        let item = makeClip(clip)
        clips[clip.id] = (state, item)
        return item
    }

    private struct ClipState: Equatable { let date: Date, pinned: Bool, read: Bool, day: Date }
    private static var clips: [UUID: (ClipState, Item)] = [:]

    private static func makeClip(_ clip: ClipboardHistory.Clip) -> Item {
        let history = ClipboardHistory.shared
        let icon: ItemIcon
        let preview: Preview
        switch clip.kind {
        case .text: icon = .tile("text.alignleft", clip.pinned ? .systemOrange : .systemGray); preview = .clip(clip)
        case .link: icon = .tile("link", .systemBlue); preview = .text(clip.text ?? "")
        case .color:
            let value = ColorValue.parse(clip.text ?? "")
            icon = value.map { .color($0.color) } ?? .symbol("paintpalette")
            preview = value.map { .color($0.color, [$0.hex, $0.rgb, $0.hsl]) } ?? .text(clip.text ?? "")
        case .image:
            icon = history.imageURL(clip).map(ItemIcon.thumbnail) ?? .symbol("photo")
            preview = history.imageURL(clip).map(Preview.image) ?? .text("")
        case .files:
            // A picture of the file, as Finder shows it; a copied picture
            // file (a screenshot) is previewed as the picture itself.
            let url = (clip.files?.first).map(URL.init(fileURLWithPath:))
            icon = url.map(ItemIcon.thumbnail) ?? .symbol("doc")
            if let url, clip.files?.count == 1, ClipboardHistory.isPicture(url.path) {
                preview = .image(url)
            } else {
                preview = url.map(Preview.file) ?? .text("")
            }
        }
        let kind = ["text": "Text", "link": "Link", "color": "Colour", "image": "Image", "files": "File"][clip.kind.rawValue] ?? ""
        let from = clip.appName.map { "\(kind) from \($0)" } ?? kind
        let subtitle = "\(from) · \(when(clip.date))"
        var actions = [
            LauncherAction("Paste", symbol: "doc.on.clipboard") {
                history.copy(clip)
                Paste.paste()
                return .close
            },
            LauncherAction("Copy", symbol: "doc.on.doc", key: .command(kVK_Return)) { history.copy(clip); return .close },
        ]
        if clip.kind == .text || clip.kind == .link {
            actions.append(LauncherAction("Paste as plain text", symbol: "textformat", key: .command(kVK_Return, .option)) {
                Paste.text(history.fullText(clip) ?? "")
                return .close
            })
        }
        if clip.kind == .link, let text = clip.text, let url = URL(string: text) {
            actions.append(LauncherAction("Open link", symbol: "safari", key: .command(kVK_ANSI_O)) { NSWorkspace.shared.open(url); return .close })
        }
        if clip.kind == .image, let recognized = clip.recognized {
            actions.append(LauncherAction("Copy text in image", symbol: "text.viewfinder", key: .command(kVK_ANSI_T, .shift)) {
                Paste.copy(recognized); return .close })
        }
        if let url = history.imageURL(clip) {
            actions.append(LauncherAction("Show in Finder", symbol: "folder", key: .command(kVK_ANSI_F, .option)) {
                NSWorkspace.shared.activateFileViewerSelecting([url]); return .close })
        }
        actions += [
            LauncherAction(clip.pinned ? "Unpin" : "Pin", symbol: clip.pinned ? "pin.slash" : "pin", key: .command(kVK_ANSI_P)) {
                history.togglePin(clip); return .refresh },
            LauncherAction("Delete", symbol: "trash", key: .command(kVK_Delete), destructive: true) { history.delete(clip); return .refresh },
            LauncherAction("Delete all unpinned", symbol: "trash.slash", key: .command(kVK_Delete, .shift), destructive: true) {
                history.clear(); return .refresh },
        ]
        var item = Item(id: "clip:" + clip.id.uuidString, title: clip.title, subtitle: subtitle, icon: icon,
                    actions: actions, learns: false, preview: preview)
        item.isProse = clip.kind == .text
        item.drag = switch clip.kind {
        case .image: history.imageURL(clip).map { .files([$0]) }
        case .files: clip.files.map { .files($0.map(URL.init(fileURLWithPath:))) }
        default: history.fullText(clip).map(Drag.text)
        }
        return item
    }

    static func file(_ path: String, modified: Date? = nil) -> Item {
        let url = URL(fileURLWithPath: path)
        let memory = LauncherMemory.shared
        let id = "file:" + path
        var actions = [
            LauncherAction("Open", symbol: "arrow.up.forward.square") { NSWorkspace.shared.open(url); return .close },
            LauncherAction("Show in Finder", symbol: "folder", key: .command(kVK_Return)) {
                NSWorkspace.shared.activateFileViewerSelecting([url]); return .close },
            openWith(url),
            LauncherAction("Copy path", symbol: "doc.on.doc", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(path); return .close },
            LauncherAction("Copy name", symbol: "textformat") { Paste.copy(url.lastPathComponent); return .close },
            LauncherAction("Copy file", symbol: "doc.on.clipboard", key: .command(kVK_ANSI_C, .option)) {
                Paste.board.clearContents()
                Paste.board.writeObjects([url as NSURL])
                return .close
            },
            LauncherAction("Quick Look", symbol: "eye", key: .command(kVK_ANSI_Y)) {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/bin/qlmanage")
                task.arguments = ["-p", path]
                task.standardOutput = FileHandle.nullDevice
                task.standardError = FileHandle.nullDevice
                try? task.run()
                return .stay
            },
            LauncherAction(memory.isFavorite(id) ? "Remove from favourites" : "Add to favourites", symbol: "star", key: .command(kVK_ANSI_F, .shift)) {
                memory.toggleFavorite(id); return .refresh },
        ]
        actions.append(LauncherAction("Move to Trash", symbol: "trash", key: .command(kVK_Delete), destructive: true) {
            try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
            return .refresh
        })
        // Where it is, then when it changed: two files of one name are told apart by their folders.
        var details = [url.deletingLastPathComponent().path.abbreviatingTilde]
        if let modified { details.append(when(modified)) }
        var item = Item(id: id, title: url.lastPathComponent, subtitle: details.joined(separator: " · "), icon: picture(path), actions: actions,
                        learns: false, preview: .file(url))
        item.drag = .files([url])
        return item
    }

    private static let shown: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "gif", "webp", "avif", "tiff", "tif", "bmp", "svg", "icns", "psd", "dng", "raw", "cr2", "cr3", "nef", "arw", "pdf", "mp4", "mov", "m4v", "webm", "mkv", "avi"]
    /// What a file is known by: itself, where it can be seen, or its kind.
    static func picture(_ path: String) -> ItemIcon { shown.contains((path as NSString).pathExtension.lowercased()) ? .thumbnail(URL(fileURLWithPath: path)) : .file(path) }

    /// The apps that open it, the usual one first.
    private static func openWith(_ url: URL) -> LauncherAction {
        var action = LauncherAction("Open with", symbol: "square.grid.2x2") { .stay }
        action.inside = {
            let space = NSWorkspace.shared, usual = space.urlForApplication(toOpen: url), apps = [usual].compactMap(\.self) + space.urlsForApplications(toOpen: url).filter { $0 != usual }
            var seen: Set<String> = []
            return apps.filter { FileManager.default.isExecutableFile(atPath: $0.path) && seen.insert($0.lastPathComponent).inserted }.prefix(16).map { app in
                var one = LauncherAction(FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""), symbol: "app") {
                    space.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()); return .close
                }
                let icon = space.icon(forFile: app.path)
                icon.size = NSSize(width: 16, height: 16)
                one.picture = icon
                return one
            }
        }
        return action
    }

    static func line(_ hit: FileIndex.Line, typed: String) -> Item {
        var item = file(hit.path, modified: hit.modified)
        item.rich = FoundRow(path: hit.path, line: hit.line, typed: typed)
        if let at = item.actions.firstIndex(where: { $0.title == "Copy name" }) { item.actions.insert(LauncherAction("Copy line", symbol: "text.quote") { Paste.copy(hit.line.trimmed); return .close }, at: at) }
        return item
    }

    /// A file found by what it's about, with the part of it that is.
    static func related(_ found: Recall.Found, typed: String) -> Item {
        var item = file(found.key)
        // A picture says it all itself.
        if found.source.isSeen { return item }
        item.rich = FoundRow(path: found.key, line: found.part.split(whereSeparator: \.isNewline).joined(separator: " "), typed: typed)
        return item
    }

    /// "10:41", "Yesterday, 10:41", "Tuesday, 10:41", "3 March", "3 March 2024".
    static func when(_ date: Date) -> String {
        let calendar = Calendar.current, time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(date) { return time }
        if calendar.isDateInYesterday(date) { return "Yesterday, " + time }
        if date < .now, date.timeIntervalSinceNow > -6 * 86400 { return date.formatted(.dateTime.weekday(.wide)) + ", " + time }
        let year = calendar.isDate(date, equalTo: .now, toGranularity: .year)
        return date.formatted(year ? .dateTime.day().month(.wide) : .dateTime.day().month(.wide).year())
    }

    /// The day a list by date puts it under.
    static func day(of date: Date) -> String {
        let calendar = Calendar.current, today = calendar.startOfDay(for: .now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today, week = calendar.date(byAdding: .day, value: -7, to: today) ?? today
        return date >= today ? "Today" : date >= yesterday ? "Yesterday" : date >= week ? "Last 7 days" : "Earlier"
    }

    // MARK: Small parts

    static func note(_ text: String, symbol: String) -> Item {
        Item(id: "note:" + text, title: text, icon: .symbol(symbol), actions: [], learns: false)
    }

    /// Shown until the first results of a search off the main thread.
    static let searching = ResultSection(title: nil, items: [note("Searching…", symbol: "magnifyingglass")])

    static func more(_ title: String, symbol: String, _ open: @escaping () -> Outcome) -> Item {
        Item(id: "more:" + title, title: title, icon: .symbol(symbol), accessory: "", actions: [LauncherAction("Open", symbol: "arrow.right", perform: open)],
             learns: false)
    }
}

extension String {
    nonisolated var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
