@_exported import Files
import Foundation

/// Spotlight's own folder, for what is too big or too structured for the
/// defaults: the launcher's memory, clipboard history, the file index.
nonisolated enum Store {
    static let isInstalled = Bundle.main.bundleIdentifier == "network.aza.spotlight"

    static let folder: URL = {
        // Any copy but the installed app keeps to a folder it is given: a test can't reach what is yours.
        let url: URL
        if isInstalled {
            url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Spotlight", isDirectory: true)
        } else if let lab = ProcessInfo.processInfo.environment["SPOTLIGHT_LAB"] {
            url = URL(fileURLWithPath: lab, isDirectory: true)
        } else {
            fatalError("A copy that isn't the app needs SPOTLIGHT_LAB, a folder of its own")
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func url(_ name: String) -> URL { folder.appendingPathComponent(name) }

    static func folder(_ name: String) -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func load<T: Decodable>(_ type: T.Type, from name: String) -> T? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        if let value = try? JSONDecoder().decode(type, from: data) { return value }
        // Damaged: put aside, not written over by the empty one that takes its place.
        try? FileManager.default.moveItem(at: url(name), to: url(name + ".damaged"))
        return nil
    }

    /// Encoded and written off the main thread, atomically, in the order
    /// saved.
    static func save<T: Encodable & Sendable>(_ value: T, to name: String) {
        let target = url(name)
        Task.immediate { await writer.write(value, to: target) }
    }

    private static let writer = Writer()

    private actor Writer {
        func write<T: Encodable & Sendable>(_ value: T, to url: URL) {
            guard let data = try? JSONEncoder().encode(value) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}

nonisolated extension String {
    var expandingTilde: String { (self as NSString).expandingTildeInPath }
    var abbreviatingTilde: String { (self as NSString).abbreviatingWithTildeInPath }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
