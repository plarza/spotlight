import AppKit
import UniformTypeIdentifiers

/// Every setting in one file: the defaults Spotlight keeps (settings and
/// shortcuts) and what the launcher remembers. Clipboard history and the
/// file index are left out; one is private, the other is rebuilt.
enum Backup {
    private struct Archive: Codable {
        var version = 1
        var created = Date()
        var settings: [String: Value]
        var launcher: LauncherMemory.State?
    }

    /// A settings value of the kinds Spotlight stores.
    private enum Value: Codable {
        case bool(Bool), number(Double), string(String), strings([String]), table([String: String])

        init?(_ any: Any) {
            switch any {
            case let value as Bool where CFGetTypeID(any as CFTypeRef) == CFBooleanGetTypeID(): self = .bool(value)
            case let value as NSNumber: self = .number(value.doubleValue)
            case let value as String: self = .string(value)
            case let value as [String]: self = .strings(value)
            case let value as [String: String]: self = .table(value)
            default: return nil
            }
        }

        var object: Any {
            switch self {
            case .bool(let v): return v
            case .number(let v): return v == v.rounded() && abs(v) < 1e9 ? NSNumber(value: Int(v)) : NSNumber(value: v)
            case .string(let v): return v
            case .strings(let v): return v
            case .table(let v): return v
            }
        }
    }

    /// The keys a backup carries: every setting with a default, every
    /// shortcut, the per-app shortcuts.
    private static func isSetting(_ key: String) -> Bool {
        Pref.all.contains { $0.key == key } || key.hasPrefix("shortcut.") || key == "launcher.appShortcuts"
    }

    /// Writes every setting to a file in Downloads. Returns the file.
    static func export() -> URL? {
        var settings: [String: Value] = [:]
        for (key, value) in Pref.store.dictionaryRepresentation() where isSetting(key) {
            if let value = Value(value) { settings[key] = value }
        }
        let archive = Archive(settings: settings, launcher: LauncherMemory.shared.state)
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let url = folder.appendingPathComponent("Spotlight Settings \(Date().formatted(.iso8601.year().month().day())).json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(archive), (try? data.write(to: url, options: .atomic)) != nil else { return nil }
        return url
    }

    /// Exported settings in Downloads, Desktop and Documents, newest first.
    static func candidates() -> [URL] {
        let fm = FileManager.default
        let folders: [FileManager.SearchPathDirectory] = [.downloadsDirectory, .desktopDirectory, .documentDirectory]
        var found: [(URL, Date)] = []
        for folder in folders {
            guard let base = fm.urls(for: folder, in: .userDomainMask).first,
                  let names = try? fm.contentsOfDirectory(atPath: base.path) else { continue }
            for name in names where name.hasPrefix("Spotlight Settings") && name.hasSuffix(".json") {
                let url = base.appendingPathComponent(name)
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                found.append((url, date))
            }
        }
        return found.sorted { $0.1 > $1.1 }.map(\.0)
    }

    /// Replaces the settings with a file's. Returns what happened.
    static func importFile(_ url: URL) -> (text: String, problem: String?) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url), let archive = try? decoder.decode(Archive.self, from: data) else {
            let wrong = "That file doesn’t hold Spotlight’s settings"
            return (wrong, wrong)
        }
        // Settings not in the file go back to their defaults.
        for key in Pref.store.dictionaryRepresentation().keys where isSetting(key) && archive.settings[key] == nil {
            Pref.store.removeObject(forKey: key)
        }
        for (key, value) in archive.settings where isSetting(key) { Pref.store.set(value.object, forKey: key) }
        if let launcher = archive.launcher {
            LauncherMemory.shared.replace(with: launcher)
            RootScreen.shared.prepare()
        }
        return ("Imported \(archive.settings.count) settings", nil)
    }
}
