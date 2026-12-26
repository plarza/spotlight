import AppKit
import Carbon.HIToolbox
import Synchronization
import Vision

/// Everything that was in the window in front, to be searched and gone back to. While he works it looks every other second;
/// where nothing has changed that is the end of it. Else only what changed is read, on the Neural Engine, and the picture goes
/// on the window's strand of film. All of it stays in a folder only he can open, and in the room he gives it.
///
/// It doesn't ask apps for their text: that makes the app work, a browser most of all. It reads what could be seen, once.
actor Rewind {
    static let shared = Rewind()

    private let folder: URL
    private var archive: Archive?, film: Film?
    private var loop: Task<Void, Never>?

    /// What is known of a window from the last look.
    private struct Seen {
        var small: [UInt8], width: Int, height: Int, lines: [Line]
        var visit: Int64 = 0, said: Set<String> = [], title = "", place = ""
        var last: Date, whole: Int64?, stored = Date.distantPast
    }
    private var seen: [CGWindowID: Seen] = [:]

    init(_ folder: URL = Store.folder("Rewind")) { self.folder = folder; chmod(folder.path, 0o700) }

    private func open() -> (Archive, Film)? {
        if let archive, let film { return (archive, film) }
        guard let archive = Archive(folder) else { return nil }
        let film = Film(folder)
        (self.archive, self.film) = (archive, film)
        return (archive, film)
    }

    // MARK: Looking

    func start() {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled {
                let from = ContinuousClock.now
                let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
                // Away for a minute: nothing on screen is being looked at.
                if idle < 64 { await look() } else if idle > 256 { film?.rest(); seen.removeAll() }
                // Never more than a sixteenth of the time (but the first look, which waits for macOS to make the reader ready), and less still on a battery that is being saved.
                let took = ContinuousClock.now - from, least = Duration.seconds(ProcessInfo.processInfo.isLowPowerModeEnabled ? 8 : 2)
                try? await Task.sleep(for: min(max(least, took * 16), .seconds(16)), tolerance: .milliseconds(512))
            }
        }
    }
    func stop() { loop?.cancel(); loop = nil; seen.removeAll(); film?.rest(); archive = nil; film = nil }

    private nonisolated(unsafe) static let secret = /(?i)\bincognito\b|private browsing|\binprivate\b|private window/

    private func look() async {
        guard CGPreflightScreenCaptureAccess(), !IsSecureEventInputEnabled(), (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true else { return }
        let front = await MainActor.run { () -> (pid_t, String, String, String)? in
            guard !Overlay.isPresenting, let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier, !Pref.rewindIgnored.value.contains(id) else { return nil }
            return (app.processIdentifier, app.localizedName ?? id, app.bundleURL?.path ?? "", id)
        }
        guard let (pid, name, path, _) = front, let window = WindowServer.windows(onScreenOnly: true).first(where: { $0.pid == pid && $0.bounds.width >= 240 && $0.bounds.height >= 160 }) else { return }
        let title = window.title ?? ""
        if title.contains(Self.secret) { return }
        // At a pixel a point to see whether anything changed; with all of them only to read what did.
        guard let first = WindowServer.capture(window.id) else { return }
        await take(first, whole: { WindowServer.capture(window.id, whole: true) }, window: window.id, points: window.bounds.size, app: name, path: path, title: title, at: .now) { Self.place(pid, window.id) }
    }

    /// The page or file a window shows; nil for one that isn't to be kept.
    private static func place(_ pid: pid_t, _ id: CGWindowID) -> String? {
        let app = AXUIElement.application(pid, timeout: 0.1)
        guard let window = app.element(kAXFocusedWindowAttribute) else { return "" }
        if let title = window.title, title.contains(secret) { return nil }
        if let place: String = window.value(kAXDocumentAttribute), !place.isEmpty { return place }
        // A browser's page is a few steps in.
        var next = [window], asked = 0
        while !next.isEmpty, asked < 128 {
            let element = next.removeFirst(); asked += 1
            if element.role == "AXWebArea" { return (element.value(kAXURLAttribute) as URL?)?.absoluteString ?? "" }
            next += element.value(kAXChildrenAttribute) as [AXUIElement]? ?? []
        }
        return ""
    }

    /// One look at a window: compared, read and kept. What it cost is told for a check.
    @discardableResult func take(_ first: CGImage, whole: @Sendable () -> CGImage?, window: CGWindowID, points: CGSize, app: String, path: String, title: String, at: Date, place: @Sendable () -> String?) async -> String {
        guard let (archive, film) = open(), let (small, width, height) = Self.small(first) else { return "nothing" }
        var known = seen[window].flatMap { $0.width == width && $0.height == height ? $0 : nil }
        // Back after five minutes elsewhere: a stay of its own, not one that went on all the while.
        if let last = known?.last, at.timeIntervalSince(last) > 300 { known = nil }
        let changed = known.map { Self.changed($0.small, small, width, height) } ?? Changed(area: CGRect(x: 0, y: 0, width: 1, height: 1), share: 1)
        // A cursor, a clock, a spinner: he is still where he was.
        if let changed, let one = known, changed.share < 0.0015, one.title == title { archive.stay(one.visit, until: at); known?.last = at; seen[window]?.last = at; return "same" }
        guard let changed else { if let one = known { archive.stay(one.visit, until: at) }; return "same" }

        guard let image = whole() else { return "nothing" }
        // Most of it new: all of it is read. Else what changed, and what else stood there is known.
        let isWhole = changed.share > 0.5 || known == nil, area = isWhole ? CGRect(x: 0, y: 0, width: 1, height: 1) : changed.area
        let fresh = await Self.read(image, area)
        var lines = isWhole ? fresh : (known?.lines ?? []).filter { !area.intersects($0.box) } + fresh
        lines.sort { abs($0.box.midY - $1.box.midY) > 0.006 ? $0.box.midY < $1.box.midY : $0.box.minX < $1.box.minX }

        guard let place = place() else { return "private" }
        var now = known ?? Seen(small: small, width: width, height: height, lines: [], last: at, whole: nil)
        // Another page, or back after a while: another stay.
        let isNew = now.visit == 0 || now.title != title || now.place != place
        if isNew { now.visit = archive.begin(app: app, path: path, title: title, place: place, at: at); now.said = []; (now.title, now.place) = (title, place) }
        let new = lines.map(\.text).filter { now.said.insert($0.folded).inserted }
        (now.small, now.lines, now.last) = (small, lines, at)
        defer { seen[window] = now; if seen.count > 8, let oldest = seen.min(by: { $0.value.last < $1.value.last }) { seen[oldest.key] = nil } }
        archive.stay(now.visit, until: at)
        // A film playing changes for ever and says nothing: one picture a minute of that.
        if new.isEmpty, !isNew, at.timeIntervalSince(now.stored) < 64 { return "no words" }
        let picture = film.add(image, window: window, points: points)
        if picture?.isKey == true { now.whole = nil }
        let id = archive.add(visit: now.visit, at: at, picture: picture, whole: now.whole, lines: lines, new: new.joined(separator: "\n"), title: title)
        if picture?.isKey == true { now.whole = id }
        now.stored = at
        prune()
        return isWhole ? "read" : "read \(Int(changed.share * 100))%"
    }

    /// A small grey one, to compare: 512 across.
    private static func small(_ image: CGImage) -> ([UInt8], Int, Int)? {
        let width = 512, height = max(Int(Double(image.height) / Double(image.width) * 512) & ~7, 8)
        var out = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(data: &out, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (out, width, height)
    }

    private struct Changed { let area: CGRect, share: Double }
    /// Which tiles of eight are different, and the part of the window they lie in.
    private static func changed(_ a: [UInt8], _ b: [UInt8], _ width: Int, _ height: Int) -> Changed? {
        let across = width / 8, down = height / 8
        var (left, top, right, bottom, count) = (across, down, -1, -1, 0)
        a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in
            for y in 0..<down { for x in 0..<across {
                var sum: Int32 = 0
                for row in 0..<8 { let at = (y * 8 + row) * width + x * 8; for k in 0..<8 { sum &+= abs(Int32(a[at + k]) - Int32(b[at + k])) } }
                if sum > 128 { count += 1; left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y) }
            } }
        } }
        guard count > 0 else { return nil }
        // With a tile's room around it, so no letter is cut.
        let area = CGRect(x: Double(max(left - 2, 0)) / Double(across), y: Double(max(top - 2, 0)) / Double(down), width: Double(min(right + 3, across) - max(left - 2, 0)) / Double(across), height: Double(min(bottom + 3, down) - max(top - 2, 0)) / Double(down))
        return Changed(area: area, share: max(Double(count) / Double(across * down), Double(area.width * area.height) > 0.5 ? 0.51 : 0))
    }

    private static let languages: [Locale.Language] = {
        let known = RecognizeTextRequest().supportedRecognitionLanguages, own = Locale.preferredLanguages.map { Locale.Language(identifier: $0).languageCode }
        let found = own.compactMap { code in known.first { $0.languageCode == code } }
        return found.isEmpty ? [Locale.Language(identifier: "en-US")] : found
    }()

    private static func read(_ image: CGImage, _ area: CGRect) async -> [Line] {
        let part = CGRect(x: area.minX * CGFloat(image.width), y: area.minY * CGFloat(image.height), width: area.width * CGFloat(image.width), height: area.height * CGFloat(image.height)).integral
        guard part.width > 16, part.height > 16, let cut = image.cropping(to: part) else { return [] }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate; request.usesLanguageCorrection = false; request.recognitionLanguages = languages
        guard let found = try? await request.perform(on: cut) else { return [] }
        return found.compactMap { one in
            guard let text = one.topCandidates(1).first?.string.trimmed, text.count > 1 else { return nil }
            // Vision counts from the bottom left.
            let box = one.boundingBox.cgRect
            return Line(text: text, box: CGRect(x: area.minX + box.minX * area.width, y: area.minY + (1 - box.maxY) * area.height, width: box.width * area.width, height: box.height * area.height))
        }
    }

    // MARK: Room

    private var checked = Date.distantPast
    /// What the folder holds, in bytes.
    var size: Int { ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) } }

    /// Within its room: the oldest pictures go first, then, if the words alone are too many, the oldest of those.
    private func prune(now: Bool = false) {
        guard now || Date.now.timeIntervalSince(checked) > 256, let archive, let film else { return }
        checked = .now
        let most = Pref.rewindRoom.value << 30
        var have = size
        while have > most, let oldest = film.files.first, film.files.count > 1 {
            film.remove(oldest); archive.lost(oldest); have = size
        }
        if have > most { film.erase(archive.forget(visits: archive.oldest(max(archive.count.visits / 8, 1)))); archive.tidy() }
    }

    // MARK: Asked

    func find(_ text: String) async -> [Visit] {
        guard let (archive, _) = open() else { return [] }
        if text.isEmpty { return archive.recent(256) }
        let near = Pref.recall.value && Embedder.model.isThere ? await Recall.shared.find(text, in: [.rewind], least: 0.4).compactMap { Int64($0.key) } : []
        return archive.find(text, limit: 64, meant: near.isEmpty ? nil : near)
    }
    /// Only where the very words stood.
    func said(_ text: String, limit: Int) -> [Visit] { open()?.0.find(text, limit: limit, exactly: true) ?? [] }
    func visits(_ ids: [Int64]) -> [Visit] { ids.isEmpty ? [] : open()?.0.visits(ids) ?? [] }
    /// Stays that ended a while ago, to be read for what they were about.
    func stays() -> [Recall.Thing] {
        guard let (archive, _) = open() else { return [] }
        return archive.stays(before: .now.addingTimeInterval(-300), limit: 1 << 14).map { one in Recall.Thing(source: .rewind, key: "\(one.id)", stamp: "\(Int(one.stop))", title: one.title) { _ in await Rewind.shared.words(of: one.id) } }
    }
    func words(of visit: Int64) -> String { open()?.0.words(of: visit) ?? "" }
    func lines(_ frame: Int64) -> [Line] { open()?.0.lines(frame) ?? [] }
    func picture(_ frame: Int64) -> CGImage? { guard let run = open()?.0.run(to: frame) else { return nil }; return Film.show(run, in: folder) }
    func forget(_ visits: [Int64]) { guard let (archive, film) = open() else { return }; Task { await Recall.shared.forget(.rewind, visits.map { "\($0)" }) }; film.erase(archive.forget(visits: visits)); seen.removeAll(); archive.tidy() }
    func forget(since date: Date) { guard let (archive, _) = open() else { return }; forget(archive.since(date)) }
    func forgetAll() {
        let was = loop != nil
        Task { await Recall.shared.forget(.rewind, Array(await Recall.shared.known(.rewind).keys)) }
        stop()
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { try? FileManager.default.removeItem(at: file) }
        if was { start() }
    }
    func done() { archive?.forgetMeanings() }
    var count: (visits: Int, frames: Int) { open()?.0.count ?? (0, 0) }
}

/// Keeps `Rewind` going while its setting is on.
final class RewindFeature: Feature {
    static let shared = RewindFeature()
    let setting = Pref.rewind
    /// Until then it doesn't look.
    private(set) var pausedUntil: Date?
    private var back: Task<Void, Never>?

    func start() { Task { await Rewind.shared.start() } }
    func stop() { back?.cancel(); pausedUntil = nil; Task { await Rewind.shared.stop() } }

    func pause() {
        if pausedUntil != nil { back?.cancel(); pausedUntil = nil; start(); return Toast.show("Rewind resumed", symbol: "arrow.counterclockwise") }
        pausedUntil = .now.addingTimeInterval(3600)
        Task { await Rewind.shared.stop() }
        back = Task { guard (try? await Task.sleep(for: .seconds(3600))) != nil else { return }; pausedUntil = nil; start() }
        Toast.show("Rewind paused for 1 hour", symbol: "pause")
    }

    static let commands: [Command] = [
        Command(id: "rewind.open", title: "Rewind", group: "Launcher", symbol: "arrow.counterclockwise", keywords: ["recall", "history", "seen", "timeline", "earlier"], setting: Pref.rewind, needsAccessibility: false,
                run: { Launcher.shared.open(RewindScreen()) }),
        Command(id: "rewind.pause", title: "Pause Rewind for 1 hour", group: "Launcher", symbol: "pause", keywords: ["stop recording", "resume rewind"], setting: Pref.rewind, needsAccessibility: false,
                state: { shared.pausedUntil != nil }, run: { shared.pause() }),
    ]
}
