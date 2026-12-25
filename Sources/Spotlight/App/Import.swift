import Foundation

/// Brings over what the app before this one kept in another form, once. Settings, shortcuts, aliases, favorites, what
/// the launcher learned and emoji use are read where they were. Deleted in a later version.
nonisolated enum Import {
    /// The clipboard history. Nothing old is changed before the new file is whole, so it can be cut off anywhere and
    /// starts again; the pictures and long texts stay where they are.
    static func clips(from folder: URL, into log: ClipLog) {
        guard !log.exists, let data = try? Data(contentsOf: folder.appendingPathComponent("history.json")) else { return }
        _ = log.fill(read(data))
    }

    /// Every clip that can be read, also from a file cut short or damaged in places.
    static func read(_ data: Data) -> [ClipboardHistory.Clip] {
        let decoder = JSONDecoder()
        if let all = try? decoder.decode([ClipboardHistory.Clip].self, from: data) { return all }
        // One object at a time: from each brace that opens one to the brace that closes it.
        var clips: [ClipboardHistory.Clip] = [], depth = 0, start = 0, quoted = false, escaped = false
        for (i, byte) in data.enumerated() {
            if quoted {
                if escaped { escaped = false } else if byte == 0x5C { escaped = true } else if byte == 0x22 { quoted = false }
            } else if byte == 0x22 { quoted = true } else if byte == 0x7B {
                if depth == 0 { start = i }
                depth += 1
            } else if byte == 0x7D, depth > 0 {
                depth -= 1
                if depth == 0, let clip = try? decoder.decode(ClipboardHistory.Clip.self, from: data[data.startIndex + start...data.startIndex + i]) { clips.append(clip) }
            }
        }
        return clips
    }

    /// The old file index: made again in another form.
    static func tidy(_ folder: URL) {
        for name in ["files.idx", "contents.idx", "contents.candidates", "files.idx.building", "contents.idx.building"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
