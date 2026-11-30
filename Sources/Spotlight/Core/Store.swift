import Foundation

/// Spotlight's own folder, for what is too big or too structured for the
/// defaults: the launcher's memory, clipboard history, the file index.
nonisolated enum Store {
    static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = base.appendingPathComponent("Spotlight", isDirectory: true)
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
        return try? JSONDecoder().decode(type, from: data)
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
    /// Lowercased, without accents: the form text is compared in.
    var folded: String { folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }

    var expandingTilde: String { (self as NSString).expandingTildeInPath }
    var abbreviatingTilde: String { (self as NSString).abbreviatingWithTildeInPath }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
