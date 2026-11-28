import AppKit

/// Removes an app with what it leaves behind: caches, preferences,
/// containers, saved state, logs. Everything goes to the Trash, so a mistake
/// can be put back.
enum Uninstaller {
    struct Leftover: Identifiable {
        let url: URL
        let size: Int64
        /// The app itself, which always goes.
        let isApp: Bool
        var id: String { url.path }
    }

    /// Folders apps leave things in, under ~/Library and /Library.
    private static let places = [
        "Application Support", "Caches", "Preferences", "Containers", "Group Containers", "Saved Application State",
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

    /// The app and everything found that belongs to it, largest first.
    static func leftovers(of appPath: String) -> [Leftover] {
        let app = URL(fileURLWithPath: appPath)
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]
        guard let bundleID = info?["CFBundleIdentifier"] as? String else { return [Leftover(url: app, size: size(of: app), isApp: true)] }
        let name = app.deletingPathExtension().lastPathComponent
        let bundleName = info?["CFBundleName"] as? String
        // What a leftover may be called: the bundle id (and its team-prefixed
        // group form), or the app's name.
        let ids = [bundleID.lowercased()]
        let names = Set([name, bundleName].compactMap { $0?.lowercased() }.filter { $0.count >= 3 })
        let fm = FileManager.default
        var found: [Leftover] = [Leftover(url: app, size: size(of: app), isApp: true)]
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
                    found.append(Leftover(url: url, size: size(of: url), isApp: false))
                }
            }
        }
        return [found[0]] + found.dropFirst().sorted { $0.size > $1.size }
    }

    /// Quits the app if it runs, then moves everything to the Trash.
    static func uninstall(_ appPath: String, items: [Leftover], done: @escaping (Int, Int64) -> Void) {
        let url = URL(fileURLWithPath: appPath).standardizedFileURL
        for app in NSWorkspace.shared.runningApplications where app.bundleURL?.standardizedFileURL == url { app.terminate() }
        DispatchQueue.global(qos: .userInitiated).async {
            // Give it a moment to quit.
            for _ in 0..<30 where NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.standardizedFileURL == url }) {
                Thread.sleep(forTimeInterval: 0.1)
            }
            var removed = 0
            var bytes: Int64 = 0
            for item in items {
                if (try? FileManager.default.trashItem(at: item.url, resultingItemURL: nil)) != nil {
                    removed += 1
                    bytes += item.size
                }
            }
            DispatchQueue.main.async { done(removed, bytes) }
        }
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
