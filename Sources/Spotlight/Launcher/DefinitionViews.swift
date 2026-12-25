import SwiftUI

/// A word in the results, set as a dictionary sets it: the word, how it is said and what it is; its first senses,
/// numbered; an example with its translation under it.
nonisolated struct DefinitionRow: RichRow {
    let page: Definitions.Page

    var spoken: String {
        ([page.word, page.first.first?.groups.first?.part ?? ""] + shown.map { ($0.sense.labels + [$0.sense.text]).joined(separator: ", ") })
            .filter { !$0.isEmpty }.joined(separator: ". ")
    }

    /// A sense shown, with its part of speech where that changes.
    private struct Line { let part: String?; let number: String; let sense: Definitions.Sense }

    private static let most = 3

    private var groups: [Definitions.Group] { page.first.flatMap(\.groups) }
    private var count: Int { groups.reduce(0) { $0 + $1.senses.count } }

    /// Senses with text of their own, or the first of those under them.
    private var shown: [Line] {
        var lines: [Line] = [], number = 0
        for (n, group) in groups.enumerated() {
            // Counted from one again only under another part of speech.
            let isNew = n > 0 && !group.part.isEmpty && group.part != groups[n - 1].part
            if isNew { number = 0 }
            for (m, sense) in group.senses.enumerated() where lines.count < Self.most {
                let told = sense.text.isEmpty ? sense.senses.first ?? sense : sense
                number += 1
                lines.append(Line(part: isNew && m == 0 ? group.part : nil, number: count > 1 ? "\(number)" : "", sense: told))
            }
        }
        return lines
    }

    /// What Return has more of.
    private var rest: String? {
        let more = count - shown.count
        guard more > 0 else { return nil }
        // Parts of speech none of the senses above has.
        var had = 0, seen: Set<String> = [], parts: [String] = []
        for group in groups {
            if had < shown.count { seen.insert(group.part) } else if !group.part.isEmpty, seen.insert(group.part).inserted { parts.append(group.part) }
            had += group.senses.count
        }
        return "\(more) more \(more == 1 ? "sense" : "senses")" + (parts.isEmpty ? "" : ", also as " + ListFormatter.localizedString(byJoining: parts)) + "  ↩"
    }

    @MainActor var body: some View {
        let shown = shown
        HStack(alignment: .top, spacing: 12) {
            IconView(icon: .file(Items.Apps.dictionary), size: 32)
            VStack(alignment: .leading, spacing: 6) {
                DefinitionTitle(word: page.word, pronunciation: page.first.first?.pronunciation, part: groups.first?.part ?? "", size: 24)
                ForEach(Array(shown.enumerated()), id: \.offset) { n, line in
                    if let part = line.part, !part.isEmpty { Text(part).font(.system(size: 13)).italic().foregroundStyle(.primary.opacity(0.7)) }
                    SenseText(number: line.number, sense: line.sense, examples: n == 0 || shown.count < 3 ? 1 : 0, lines: shown.count == 1 ? 4 : 2)
                }
                if let rest { Text(rest).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.6)) }
            }
        }
        .padding(.vertical, 10)
    }
}

/// The word, how it is said, and what part of speech it is, on one line.
private struct DefinitionTitle: View {
    let word: String, pronunciation: String?, part: String
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(word).font(.system(size: size, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.6).layoutPriority(1)
            if let pronunciation { Text("/\(pronunciation)/").font(.system(size: 14)).foregroundStyle(.primary.opacity(0.7)).lineLimit(1) }
            if !part.isEmpty { Text(part).font(.system(size: 14)).italic().foregroundStyle(.primary.opacity(0.7)).lineLimit(1) }
        }
    }
}

/// One sense: its number, quiet labels, the meaning, and examples set apart.
private struct SenseText: View {
    let number: String
    let sense: Definitions.Sense
    var examples = Int.max
    var lines: Int?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !number.isEmpty {
                Text(number).font(.system(size: 13, weight: .semibold)).monospacedDigit().foregroundStyle(.primary.opacity(0.6)).frame(minWidth: 12, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 3) {
                if !meaning.characters.isEmpty { Text(meaning).lineLimit(lines).fixedSize(horizontal: false, vertical: true) }
                ForEach(Array(sense.examples.prefix(examples).enumerated()), id: \.offset) { _, example in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(example.text).foregroundStyle(.primary.opacity(0.7))
                        if !example.translation.isEmpty { Text(example.translation) }
                    }
                    .font(.system(size: 13)).lineLimit(lines == nil ? nil : 1)
                    .padding(.leading, 12)
                }
            }
        }
    }

    private var meaning: AttributedString {
        var line = AttributedString()
        let quiet = [sense.labels.joined(separator: ", "), sense.hint].filter { !$0.isEmpty }.joined(separator: " · ")
        if !quiet.isEmpty {
            line = AttributedString(quiet + "  ")
            line.font = .system(size: 13)
            line.foregroundColor = .primary.opacity(0.7)
        }
        var text = AttributedString(sense.text)
        text.font = .system(size: 15)
        // What stands in brackets says when a word fits; it isn't the word.
        for note in sense.text.ranges(of: /\([^()]*\)/) {
            guard let range = Range(note, in: text) else { continue }
            text[range].font = .system(size: 13)
            text[range].foregroundColor = .primary.opacity(0.7)
        }
        return line + text
    }
}

/// All a page has: every entry of every dictionary, the first dictionary's first.
struct DefinitionView: View {
    private let lines: [Line]

    init(page: Definitions.Page) { lines = Self.lines(page) }

    /// One line after another, not nested: a lazy list needs each to have a number of its own, and "run" has hundreds.
    private enum Line {
        case source(String, first: Bool), word(Definitions.Entry), group(Definitions.Group)
        case sense(Definitions.Sense, number: String, inset: CGFloat), section(Definitions.Section)
    }

    private static func lines(_ page: Definitions.Page) -> [Line] {
        var lines: [Line] = []
        func add(_ sense: Definitions.Sense, _ inset: CGFloat) {
            lines.append(.sense(sense, number: sense.number.isEmpty && inset > 0 ? "•" : sense.number, inset: inset))
            for sub in sense.senses { add(sub, inset + 20) }
        }
        for (n, entry) in page.entries.enumerated() {
            if n == 0 || page.entries[n - 1].source != entry.source { lines.append(.source(entry.source, first: n == 0)) }
            lines.append(.word(entry))
            for group in entry.groups {
                if !group.part.isEmpty || !group.note.isEmpty { lines.append(.group(group)) }
                for sense in group.senses { add(sense, 0) }
            }
            lines += entry.sections.map(Line.section)
        }
        return lines
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(Array(lines.enumerated()), id: \.offset) { view($0.element) }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.never)
    }

    @ViewBuilder private func view(_ line: Line) -> some View {
        switch line {
        case .source(let name, let first):
            VStack(alignment: .leading, spacing: 12) {
                if !first { Divider() }
                Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.7))
            }
            .padding(.top, first ? 0 : 12)
        case .word(let entry):
            DefinitionTitle(word: entry.word, pronunciation: entry.pronunciation, part: "", size: 26)
        case .group(let group):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(group.part).font(.system(size: 14, weight: .semibold)).italic()
                Text(group.note).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.7))
            }
            .padding(.top, 4)
        case .sense(let sense, let number, let inset):
            SenseText(number: number, sense: sense).padding(.leading, inset)
        case .section(let section):
            VStack(alignment: .leading, spacing: 3) {
                Text(section.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(.primary.opacity(0.7))
                Text(section.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 8)
        }
    }
}
