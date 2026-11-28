// Builds Resources/emoji.tsv from Unicode's emoji-test.txt and the CLDR
// English annotations, keeping only the emoji this Mac's emoji font draws as
// one picture.
//
//   swift Scripts/gen-emoji.swift emoji-test.txt annotations.json annotationsDerived.json > Resources/emoji.tsv
//
// Sources:
//   https://unicode.org/Public/emoji/latest/emoji-test.txt
//   https://cdn.jsdelivr.net/npm/cldr-annotations-full/annotations/en/annotations.json
//   https://cdn.jsdelivr.net/npm/cldr-annotations-derived-full/annotationsDerived/en/annotations.json
//
// One line per emoji: emoji, group, name, keywords (space separated), and
// for an emoji that takes a skin tone its five toned forms (space separated).
import CoreText
import Foundation

let args = CommandLine.arguments
guard args.count == 4 else { fatalError("usage: gen-emoji emoji-test.txt annotations.json derived.json") }
let test = try String(contentsOfFile: args[1], encoding: .utf8)

func annotations(_ path: String, _ key: String) throws -> [String: [String]] {
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]
    let entries = ((json[key] as! [String: Any])["annotations"] as! [String: [String: [String]]])
    return entries.mapValues { $0["default"] ?? [] }
}
var keywords = try annotations(args[2], "annotations")
keywords.merge(try annotations(args[3], "annotationsDerived")) { a, _ in a }

let font = CTFontCreateWithName("AppleColorEmoji" as CFString, 32, nil)
/// Whether the font draws the sequence as a single glyph.
func drawable(_ emoji: String) -> Bool {
    let attributed = NSAttributedString(string: emoji, attributes: [kCTFontAttributeName as NSAttributedString.Key: font])
    let line = CTLineCreateWithAttributedString(attributed)
    guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], runs.count == 1 else { return false }
    let run = runs[0]
    guard CTRunGetGlyphCount(run) == 1 else { return false }
    let attributes = CTRunGetAttributes(run) as NSDictionary
    let used = attributes[kCTFontAttributeName] as! CTFont
    return (CTFontCopyPostScriptName(used) as String) == "AppleColorEmoji"
}

let tones: [Character] = ["\u{1F3FB}", "\u{1F3FC}", "\u{1F3FD}", "\u{1F3FE}", "\u{1F3FF}"].map { Character($0) }
let toneScalars = Set(tones.flatMap { $0.unicodeScalars })

struct Entry { let emoji: String; let group: String; let name: String; var toned: [String] = [] }
var entries: [Entry] = []
var index: [String: Int] = [:]
var group = ""
for line in test.split(separator: "\n", omittingEmptySubsequences: true) {
    if line.hasPrefix("# group: ") { group = String(line.dropFirst(9)); continue }
    guard !line.hasPrefix("#"), line.contains("; fully-qualified"), group != "Component",
          let hash = line.range(of: "# ") else { continue }
    let rest = line[hash.upperBound...]
    // "😀 E1.0 grinning face"
    let parts = rest.split(separator: " ", maxSplits: 2)
    guard parts.count == 3 else { continue }
    let emoji = String(parts[0]), name = String(parts[2])
    let scalars = emoji.unicodeScalars
    let toneCount = scalars.filter { toneScalars.contains($0) }.count
    if toneCount > 0 {
        // A toned form: attach it to its base, if it carries one tone
        // (or the same tone throughout).
        let base = String(String.UnicodeScalarView(scalars.filter { !toneScalars.contains($0) }))
        let used = Set(scalars.filter { toneScalars.contains($0) })
        guard used.count == 1, let at = index[base] ?? index[base + "\u{FE0F}"] else { continue }
        guard drawable(emoji) else { continue }
        entries[at].toned.append(emoji)
        continue
    }
    guard drawable(emoji) else { continue }
    index[emoji] = entries.count
    entries.append(Entry(emoji: emoji, group: group, name: name))
}

var out = ""
for entry in entries {
    let words = (keywords[entry.emoji] ?? keywords[entry.emoji.replacingOccurrences(of: "\u{FE0F}", with: "")] ?? [])
        .filter { $0.lowercased() != entry.name.lowercased() }
        .map { $0.replacingOccurrences(of: " ", with: "_") }
    let toned = entry.toned.count == 5 ? entry.toned.joined(separator: " ") : ""
    out += "\(entry.emoji)\t\(entry.group)\t\(entry.name)\t\(words.joined(separator: " "))\t\(toned)\n"
}
FileHandle.standardOutput.write(out.data(using: .utf8)!)
