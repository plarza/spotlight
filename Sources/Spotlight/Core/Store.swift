import Foundation

/// Spotlight's own folder, for what is too big or too structured for the
/// defaults: the launcher's memory, clipboard history, the file index.
enum Store {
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

    /// Written off the main thread, atomically.
    static func save<T: Encodable>(_ value: T, to name: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let target = url(name)
        queue.async { try? data.write(to: target, options: .atomic) }
    }

    static let queue = DispatchQueue(label: "store", qos: .utility)
}

/// Coalesces bursts of work into one run after things go quiet.
final class Debouncer {
    private let delay: TimeInterval
    private let queue: DispatchQueue
    private var work: DispatchWorkItem?

    init(_ delay: TimeInterval, queue: DispatchQueue = .main) {
        self.delay = delay
        self.queue = queue
    }

    func callAsFunction(_ action: @escaping () -> Void) {
        work?.cancel()
        let item = DispatchWorkItem(block: action)
        work = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func cancel() {
        work?.cancel()
        work = nil
    }
}

extension String {
    /// Lowercased, without accents: the form text is compared in.
    var folded: String { folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) }

    var expandingTilde: String { (self as NSString).expandingTildeInPath }
    var abbreviatingTilde: String { (self as NSString).abbreviatingWithTildeInPath }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
