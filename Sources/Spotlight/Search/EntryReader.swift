import Foundation

/// Reads a dictionary entry's XML into its parts.
///
/// Apple's dictionaries come from a few publishers but mark their parts with the same classes: `hw` the word, `ph` how
/// it is said, `gramb` or `se1` a part of speech, `semb`, `se2`, `msDict` or `msThes` a sense, `df` a definition,
/// `trans` a translation, `ex` an example, `synList` synonyms. An entry with none of them is read as a title and text.
nonisolated enum EntryReader {
    static func read(_ xml: String, source: String) -> Definitions.Entry? {
        guard let body = Tree.parse(xml) else { return nil }
        var entry = Definitions.Entry(source: source)
        if let head = body.first("hw") { entry.word = head.text(without: ["gp"]).trimmedDots }
        if let head = body.first("x_xh0") { entry.pronunciation = head.first("ph")?.text().trimmed.nonEmpty }
        for block in body.all(["gramb", "se1"]) {
            var group = Definitions.Group()
            if let part = block.first(["ps", "pos"]) { group.part = part.text().trimmed }
            // Forms and grammar stand before the senses.
            var notes: [String] = []
            for node in block.all(["infg", "gg", "gr"], outside: senses.union(["eg", "exg"])) {
                let text = node.text(without: ["gp", "prx", "pr"]).squeezed.trimmingCharacters(in: CharacterSet(charactersIn: ", ;"))
                    .replacing("; ", with: " ")
                if !text.isEmpty { notes.append(text) }
            }
            group.note = notes.joined(separator: ", ")
            group.senses = block.all(senses).map(sense).filter { !$0.isEmpty }
            // Said once for all its senses: "noun, formal". Shown with the first.
            let shared = labelled(block, outside: senses.union(["eg", "exg", "infg", "gg"]))
            if !shared.isEmpty, !group.senses.isEmpty { group.senses[0].labels = shared + group.senses[0].labels.filter { !shared.contains($0) } }
            if group.senses.isEmpty, let see = block.first(["xrg", "xr"]) {
                group.senses = [Definitions.Sense(text: see.text().squeezed)]
            }
            if !group.senses.isEmpty { entry.groups.append(group) }
        }
        for block in body.all(["etym", "subEntryBlock", "note"], outside: senses) {
            let title = block.first("ty_label")?.text().trimmed ?? ""
            let text = block.text(without: ["x_xoLblBlk"]).squeezed
            entry.sections.append(Definitions.Section(title: title.isEmpty ? "Note" : title.capitalized,
                                                      text: text.hasPrefix(title) ? String(text.dropFirst(title.count)).trimmed : text))
        }
        if entry.isEmpty {
            // No structure known here: its title, and the rest as text.
            let title = body.named(["h1", "h2"])?.text().squeezed
            if entry.word.isEmpty { entry.word = title ?? "" }
            var text = body.text().squeezed
            if let title, text.hasPrefix(title) { text = String(text.dropFirst(title.count)).trimmed }
            guard !text.isEmpty else { return nil }
            entry.groups = [Definitions.Group(senses: [Definitions.Sense(text: text)])]
            entry.sections = []
        }
        return entry
    }

    private static let senses: Set<String> = ["semb", "se2", "msDict", "msThes"]
    private static let examples: Set<String> = ["exg", "eg"]
    private static let labels: Set<String> = ["lev", "reg", "la", "ge", "sj", "fld", "gg", "f"]

    private static func sense(_ node: Tree) -> Definitions.Sense {
        var sense = Definitions.Sense()
        let own = senses.union(examples)
        if let number = node.first("sn", outside: own) {
            sense.number = number.text().trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "•▸ "))
        }
        sense.labels = labelled(node, outside: own.union(["trans", "df", "synList"]))
        sense.hint = node.first("ind", outside: own)?.text().squeezed ?? ""
        if let definition = node.first("df", outside: own) {
            sense.text = definition.text().squeezed
        } else {
            let given = node.all(["trg"], outside: own).map { $0.text(without: ["ind", "lg", "sn"]).squeezed.trimmingCharacters(in: CharacterSet(charactersIn: "; ")) }
                .filter { !$0.isEmpty }
            sense.text = given.joined(separator: "; ")
            if sense.text.isEmpty, let same = node.first("synList", outside: own) {
                sense.text = same.text().squeezed.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            }
            if sense.text.isEmpty, let see = node.first(["xrg", "xr"], outside: own) { sense.text = see.text().squeezed }
        }
        for example in node.all(examples, outside: senses) {
            let text = example.all(["ex"]).map { $0.text(without: ["lbl"]).squeezed }.filter { !$0.isEmpty }.joined(separator: " ")
            guard !text.isEmpty else { continue }
            sense.examples.append(Definitions.Example(text: text, translation: example.all(["trans"]).map { $0.text().squeezed }.joined(separator: " / ")))
        }
        // Its own senses. The first of a numbered block with no number of its own is what the number is about.
        var inner = node.all(senses).map(self.sense).filter { !$0.isEmpty }
        if sense.text.isEmpty, !inner.isEmpty, inner[0].number.isEmpty {
            var main = inner.removeFirst()
            main.number = sense.number
            main.labels = sense.labels + main.labels
            main.senses += inner
            return main
        }
        sense.senses = inner
        return sense
    }

    private static func labelled(_ node: Tree, outside: Set<String>) -> [String] {
        var found: [String] = []
        for label in node.all(labels, outside: outside) {
            let text = label.text(without: ["gp"]).squeezed.trimmingCharacters(in: CharacterSet(charactersIn: ",;: "))
            if !text.isEmpty, !found.contains(text) { found.append(text) }
        }
        return found
    }

    /// The elements of an entry.
    final class Tree {
        let name: String
        let classes: [Substring]
        var children: [Child] = []

        enum Child { case text(String), node(Tree) }

        init(_ name: String, _ classes: String) { self.name = name; self.classes = classes.split(separator: " ") }

        func has(_ wanted: Set<String>) -> Bool { classes.contains { wanted.contains(String($0)) } }

        /// The nearest elements down with one of these classes, not looking inside those `outside`.
        func all(_ wanted: Set<String>, outside: Set<String> = []) -> [Tree] {
            var found: [Tree] = []
            for case .node(let child) in children {
                if child.has(wanted) { found.append(child) } else if !child.has(outside) { found += child.all(wanted, outside: outside) }
            }
            return found
        }

        func first(_ wanted: Set<String>, outside: Set<String> = []) -> Tree? {
            for case .node(let child) in children {
                if child.has(wanted) { return child }
                if !child.has(outside), let found = child.first(wanted, outside: outside) { return found }
            }
            return nil
        }

        func first(_ wanted: String, outside: Set<String> = []) -> Tree? { first([wanted], outside: outside) }

        func named(_ names: Set<String>) -> Tree? {
            if names.contains(name) { return self }
            for case .node(let child) in children { if let found = child.named(names) { return found } }
            return nil
        }

        func text(without left: Set<String> = []) -> String {
            children.map { child in
                switch child {
                case .text(let text): text
                case .node(let node): node.has(left) ? "" : node.text(without: left) + (["p", "div", "li", "h1", "h2"].contains(node.name) ? " " : "")
                }
            }.joined()
        }

        static func parse(_ xml: String) -> Tree? {
            let builder = Builder(), parser = XMLParser(data: Data(xml.utf8))
            parser.delegate = builder
            return parser.parse() ? builder.body : nil
        }

        private final class Builder: NSObject, XMLParserDelegate {
            var stack = [Tree("", "")]
            var body: Tree?

            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
                let node = Tree(name, attributes["class"] ?? "")
                stack[stack.count - 1].children.append(.node(node))
                stack.append(node)
                if name == "body" { body = node }
            }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { stack.removeLast() }
            func parser(_ parser: XMLParser, foundCharacters text: String) { stack[stack.count - 1].children.append(.text(text)) }
        }
    }
}

private nonisolated extension Definitions.Sense {
    var isEmpty: Bool { text.isEmpty && senses.isEmpty && examples.isEmpty }
}

nonisolated extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
    /// Runs of spaces and line breaks as one space, none at the ends.
    var squeezed: String {
        split(whereSeparator: \.isWhitespace).joined(separator: " ").replacing("❬", with: "(").replacing("❭", with: ")")
    }
    fileprivate var trimmedDots: String { squeezed.trimmingCharacters(in: CharacterSet(charactersIn: "· ")) }
}
