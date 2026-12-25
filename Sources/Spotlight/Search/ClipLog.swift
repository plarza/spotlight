import Files
import Foundation
import Synchronization

/// Clipboard history on the disk: a file each change is added to, one line of JSON with its checksum. A copy costs
/// writing that copy alone. A line cut short by a crash is left out when it is read again.
///
/// It is `Clipboard/clips.log` in Spotlight's folder, beside the pictures and the very long texts, readable by you
/// alone and not encrypted beyond what FileVault does for the whole disk. Deleting a clip writes the file again
/// without it at once, so its text doesn't stay behind.
nonisolated final class ClipLog: Sendable {
    typealias Clip = ClipboardHistory.Clip

    private struct Line: Codable { var clip: Clip?, gone: UUID? }
    private struct State { var handle: FileHandle?, lines = 0, live: [UUID: Clip] = [:], whole = true }

    private let file: URL
    private let queue = DispatchQueue(label: "clips", qos: .utility)
    /// Touched on `queue`.
    private let state = Mutex(State())
    /// Lines that no longer count before the file is written again.
    private static let slack = 64

    init(_ folder: URL) {
        file = folder.appendingPathComponent("clips.log")
        chmod(folder.path, 0o700)
    }

    var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// Every clip, newest first.
    func load() -> [Clip] {
        queue.sync {
            state.withLock { state in
                state = State()
                guard let data = try? Data(contentsOf: file) else { return [] }
                let decoder = JSONDecoder()
                for line in data.split(separator: 10) {
                    state.lines += 1
                    guard let space = line.firstIndex(of: 32), let sum = UInt32(String(decoding: line[..<space], as: UTF8.self), radix: 16),
                          case let body = Data(line[(space + 1)...]), Checksum.of(body) == sum, let one = try? decoder.decode(Line.self, from: body) else {
                        state.whole = false
                        continue
                    }
                    if let clip = one.clip { state.live[clip.id] = clip } else if let gone = one.gone { state.live[gone] = nil }
                }
                if !state.whole || data.last != 10 || state.lines > state.live.count { rewrite(&state) }
                return state.live.values.sorted { $0.date > $1.date }
            }
        }
    }

    /// A clip that is new or changed.
    func put(_ clip: Clip) {
        queue.async { [self] in
            state.withLock { state in
                state.live[clip.id] = clip
                append(Line(clip: clip), &state)
            }
        }
    }

    /// Clips past the limits: gone at once from the history, and from the file within a few copies.
    func expire(_ ids: [UUID]) {
        queue.async { [self] in
            state.withLock { state in
                for id in ids { state.live[id] = nil; append(Line(gone: id), &state) }
            }
            // What is past the limits may stay in the old file for the eight days it is there to go back to.
            let old = file.deletingLastPathComponent().appendingPathComponent("history.json")
            if let date = (try? FileManager.default.attributesOfItem(atPath: old.path))?[.modificationDate] as? Date, date.timeIntervalSinceNow < -8 * 86400 { forgetOld() }
        }
    }

    /// Clips you deleted: the file is written again without them now.
    func remove(_ ids: [UUID]) {
        queue.async { [self] in
            state.withLock { state in
                for id in ids { state.live[id] = nil }
                rewrite(&state)
            }
            forgetOld()
        }
    }

    /// Takes a whole history, the first time.
    func fill(_ clips: [Clip]) -> Bool {
        queue.sync {
            state.withLock { state in
                state.live = Dictionary(clips.map { ($0.id, $0) }) { first, _ in first }
                return rewrite(&state)
            }
        }
    }

    /// Waits for what was asked so far.
    func settle() { queue.sync {} }

    /// The history of the app before this one stays for going back to it, until something is deleted here: then it
    /// would be the one place the deleted clip still is.
    private func forgetOld() { try? FileManager.default.removeItem(at: file.deletingLastPathComponent().appendingPathComponent("history.json")) }

    private static func bytes(_ line: Line) -> Data {
        guard let body = try? JSONEncoder().encode(line) else { return Data() }
        return Data((String(Checksum.of(body), radix: 16) + " ").utf8) + body + [10]
    }

    private func append(_ line: Line, _ state: inout State) {
        if state.lines - state.live.count >= Self.slack || !state.whole { rewrite(&state); return }
        do {
            if state.handle == nil {
                if !exists { FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
                state.handle = try FileHandle(forWritingTo: file)
                try state.handle?.seekToEnd()
            }
            try state.handle?.write(contentsOf: Self.bytes(line))
            state.lines += 1
        } catch {
            // The disk is full, or the folder went: all of it is written with the next change.
            state.whole = false
            state.handle = nil
        }
    }

    @discardableResult private func rewrite(_ state: inout State) -> Bool {
        state.handle = nil
        do {
            let clips = state.live.values.sorted { $0.date < $1.date }
            try Safely.write(file) { out in for clip in clips { try out.write(Self.bytes(Line(clip: clip))) } }
            state.lines = clips.count
            state.whole = true
        } catch { state.whole = false }
        return state.whole
    }
}

/// The text of clips, folded once as they come, so a search looks through bytes.
nonisolated final class ClipText: Sendable {
    private struct Folded { let read: Bool; let bytes: [UInt8] }
    private let folded = Mutex<[UUID: Folded]>([:])
    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]

    /// The clips with the text in them, in the words of their picture, or in the name of the app they are from.
    func matching(_ clips: [ClipboardHistory.Clip], _ query: String) -> [ClipboardHistory.Clip] {
        let wanted = Array(query.folding(options: Self.options, locale: nil).utf8)
        return folded.withLock { folded in
            if folded.count > clips.count + 64 { let ids = Set(clips.map(\.id)); folded = folded.filter { ids.contains($0.key) } }
            return clips.filter { clip in
                var known = folded[clip.id]
                if known == nil || known!.read != (clip.recognized != nil) {
                    let text = [clip.text, clip.recognized, clip.appName].compactMap(\.self).joined(separator: "\0")
                    known = Folded(read: clip.recognized != nil, bytes: Array(text.folding(options: Self.options, locale: nil).utf8))
                    folded[clip.id] = known
                }
                return known!.bytes.withUnsafeBytes { memmem($0.baseAddress, $0.count, wanted, wanted.count) != nil }
            }
        }
    }
}
