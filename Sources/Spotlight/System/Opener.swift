import AppKit
import UniformTypeIdentifiers

/// Opens a file in the app it should open in: the one chosen for it, as in Finder, and where nobody chose, one that suits it.
///
/// macOS guesses for kinds nobody chose an app for, and guesses badly: a test browser in a cache folder for .css, a video player
/// for TypeScript, as .ts was a film first, and nothing at all for .lock. It also loses a choice when another app gives the same
/// ending a kind of its own. So a choice counts for the ending, and text that no app claims as its own goes to the app chosen for text.
enum Opener {
    /// What was chosen in Finder ("Change All…"), by kind and by ending.
    struct Choices {
        var kinds: [String: String] = [:], endings: [String: String] = [:]

        init(_ handlers: [[String: Any]]) {
            for one in handlers {
                guard let app = ["LSHandlerRoleAll", "LSHandlerRoleEditor", "LSHandlerRoleViewer"].lazy.compactMap({ one[$0] as? String }).first(where: { $0 != "-" }) else { continue }
                if let kind = one["LSHandlerContentType"] as? String { kinds[kind.lowercased()] = app }
                if let ending = one["LSHandlerContentTag"] as? String, one["LSHandlerContentTagClass"] as? String == "public.filename-extension" { endings[ending.lowercased()] = app }
            }
        }

        static func read() -> Choices {
            let file = NSHomeDirectory() + "/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist"
            let all = (try? Data(contentsOf: URL(fileURLWithPath: file))).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? [String: Any]
            return Choices(all?["LSHandlers"] as? [[String: Any]] ?? [])
        }
    }

    /// The app a file opens in; nil if there is none.
    static func app(for url: URL, _ choices: Choices = .read()) -> URL? {
        let space = NSWorkspace.shared, guess = space.urlForApplication(toOpen: url)
        // Chosen for this one file.
        if getxattr(url.path, "com.apple.LaunchServices.OpenWith", nil, 0, 0, 0) > 0, let guess { return guess }
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue, !space.isFilePackage(atPath: url.path) { return guess }
        func installed(_ id: String?) -> URL? { id.flatMap(space.urlForApplication(withBundleIdentifier:)) }

        let ending = url.pathExtension.lowercased(), kind = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        let kinds = [kind].compactMap(\.self) + (ending.isEmpty ? [] : UTType.types(tag: ending, tagClass: .filenameExtension, conformingTo: nil))
        if let chosen = installed(choices.endings[ending]) ?? kinds.lazy.compactMap({ installed(choices.kinds[$0.identifier.lowercased()]) }).first { return chosen }

        // Preserve the system handler for documents, including structured text such as calendars.
        // A transport stream and TypeScript share an extension. Only the latter is plain text.
        if let guess, isProper(guess), kind?.identifier != "public.mpeg-2-transport-stream" { return guess }
        if !kinds.contains(where: { $0.conforms(to: .image) }), isText(url, kinds) {
            if let text = installed(choices.kinds["public.plain-text"]) ?? space.urlForApplication(toOpen: .plainText) { return text }
        }
        return guess
    }

    /// Opens it and brings it to the front. What nothing opens is shown in Finder, never nothing at all.
    static func open(_ url: URL, in app: URL? = nil) {
        guard let app = app ?? Self.app(for: url) else { return show(url, url.pathExtension.isEmpty ? "No app opens this file" : "No app opens .\(url.pathExtension) files") }
        let settings = NSWorkspace.OpenConfiguration()
        settings.activates = true
        Task {
            do {
                let running = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: settings)
                // Spotlight is never the app in front, so macOS may not let it hand that on.
                if running.activationPolicy == .regular { WindowActions.activate(running, window: nil) }
            } catch { show(url, "\(app.deletingPathExtension().lastPathComponent) couldn’t open it") }
        }
    }

    private static func show(_ url: URL, _ why: String) {
        Toast.show(why, symbol: "doc.questionmark")
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Where apps are kept, not in a cache, a build or a download.
    private static func isProper(_ app: URL) -> Bool {
        ["/Applications/", "/System/", NSHomeDirectory() + "/Applications/"].contains { app.path.hasPrefix($0) }
    }

    /// By what is in it: an ending may say anything.
    private static func isText(_ url: URL, _ kinds: [UTType]) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let start = try? file.read(upToCount: 1 << 12) ?? Data() else { return false }
        if start.isEmpty { return kinds.allSatisfy { $0.isDynamic || $0.conforms(to: .text) } }
        guard !start.contains(0) else { return false }
        // A letter may be cut in two at the end.
        return (0..<4).contains { String(validating: start.dropLast($0), as: UTF8.self) != nil }
    }
}
