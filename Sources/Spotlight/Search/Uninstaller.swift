import AppKit

/// Removes an app with what it leaves behind: caches, preferences,
/// containers, saved state, logs. Everything goes to the Trash, so a mistake
/// can be put back.
nonisolated enum Uninstaller {
    struct Leftover: Identifiable, Sendable {
        let url: URL
        /// Nil until it is measured.
        var size: Int64?
        /// The app itself, which always goes.
        let isApp: Bool
        var id: String { url.path }
    }

    /// Folders apps leave things in, under ~/Library and /Library.
    private static let places = [
        "Application Support", "Caches", "Preferences", "Containers", "Group Containers", "Saved Application State",  // aza: macOS's own folder
        "HTTPStorages", "WebKit", "Logs", "Cookies", "LaunchAgents", "Application Scripts", "Preferences/ByHost",
        "Caches/com.apple.helpd/Generated", "Application Support/CrashReporter",
    ]

    /// Never touched, whatever their name.
    private static let protected: Set<String> = [
        "com.apple", "Apple", "MobileSync", "CloudDocs", "Keychains", "Accounts", "Mail", "Safari", "iCloud",
    ]

    static func canUninstall(_ path: String) -> Bool {
        !path.hasPrefix("/System/")
    }

    @concurrent static func measured(_ url: URL) async -> Int64 { size(of: url) }

    /// The app and everything found that belongs to it.
    @concurrent static func leftovers(of appPath: String) async -> [Leftover] {
        let app = URL(fileURLWithPath: appPath)
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        guard let bundleID = info?["CFBundleIdentifier"] as? String else { return [Leftover(url: app, isApp: true)] }
        let name = app.deletingPathExtension().lastPathComponent
        let bundleName = info?["CFBundleName"] as? String
        // What a leftover may be called: the bundle id (and its team-prefixed
        // group form), or the app's name.
        let ids = [bundleID.lowercased()]
        let names = Set([name, bundleName].compactMap { $0?.lowercased() }.filter { $0.count >= 3 })
        let fm = FileManager.default
        var found: [Leftover] = [Leftover(url: app, isApp: true)]
        var seen: Set<String> = [app.path]
        for library in [fm.homeDirectoryForCurrentUser.appendingPathComponent("Library"), URL(fileURLWithPath: "/Library")] {
            for place in places {
                let folder = library.appendingPathComponent(place)
                guard let entries = try? fm.contentsOfDirectory(atPath: folder.path) else { continue }
                for entry in entries {
                    let lower = entry.lowercased()
                    let stem = (lower as NSString).deletingPathExtension
                    guard !protected.contains(where: { entry.hasPrefix($0) }) || ids.contains(where: { lower.hasPrefix($0) }) else { continue }
                    let matches = ids.contains { id in
                        stem == id || lower.hasPrefix(id + ".") || stem.hasSuffix("." + id) || lower == id + ".plist"
                            || lower.hasPrefix(id + "_")
                    } || names.contains(stem)
                    guard matches else { continue }
                    let url = folder.appendingPathComponent(entry)
                    guard seen.insert(url.path).inserted else { continue }
                    found.append(Leftover(url: url, isApp: false))
                }
            }
        }
        return found
    }

    /// Quits the app if it runs, then moves everything to the Trash.
    /// Returns how many items went, and their size.
    @MainActor static func uninstall(_ appPath: String, items: [Leftover]) async -> (Int, Int64) {
        let url = URL(fileURLWithPath: appPath).standardizedFileURL
        func running() -> [NSRunningApplication] {
            NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.standardizedFileURL == url }
        }
        running().forEach { $0.terminate() }
        // Give it a moment to quit.
        for _ in 0..<30 where !running().isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        return await trash(items)
    }

    @concurrent private static func trash(_ items: [Leftover]) async -> (Int, Int64) {
        var removed = 0
        var bytes: Int64 = 0
        for item in items where (try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)) != nil {
            removed += 1
            bytes += item.size ?? 0
        }
        return (removed, bytes)
    }

    static func size(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isDirectoryKey]
        guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return 0 }
        if values.isDirectory != true { return Int64(values.totalFileAllocatedSize ?? 0) }
        var total: Int64 = 0
        let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey], options: [], errorHandler: nil)
        while let item = enumerator?.nextObject() as? URL {
            total += Int64((try? item.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
