import AppKit
import AzaSystem
import SwiftUI
import UniformTypeIdentifiers

/// The README's pictures, on invented things: no app, file, clip, window or setting of whoever makes them is in them.
enum Showcase {
    /// A window nobody has, as large as one on a Mac.
    enum Made: Int, CaseIterable {
        case trip, bread, month, budget, mail, tides

        var title: String { ["Lisbon in spring", "Slow bread", "March", "Kitchen budget", "Inbox", "Tide tables"][rawValue] }
        var place: String { ["", "https://example.com/slow-bread", "", "", "", "https://example.com/tides"][rawValue] }
        var app: (name: String, path: String) {
            switch self {
            case .trip: ("Notes", "/System/Applications/Notes.app")
            case .bread, .tides: ("Safari", "/System/Cryptexes/App/System/Applications/Safari.app")
            case .month: ("Calendar", "/System/Applications/Calendar.app")
            case .budget: ("TextEdit", "/System/Applications/TextEdit.app")
            case .mail: ("Mail", "/System/Applications/Mail.app")
            }
        }

        var picture: CGImage? {
            let made = ImageRenderer(content: MadeWindow(what: self).frame(width: 1200, height: 800).environment(\.colorScheme, .light))
            made.scale = 2
            return made.cgImage
        }
    }

    static func files() -> Screen { SampleFiles() }

    static func everything() -> Screen { SampleEverything() }

    /// A letter with mistakes in it, one of them pointed at.
    static func spelling() -> NSBitmapImageRep? {
        let model = Bubble.Model(), there = Mistake(range: NSRange(location: 0, length: 5), word: "there", instead: ["they're", "their"])
        model.mark = Proofreader.Mark(mistake: there, range: there.range, place: nil); model.isShown = true
        let panel = OverlayPanel { SpellingLetter(model: model) }
        panel.setFrame(NSRect(origin: Unseen.origin, size: CGSize(width: 600, height: 276)), display: false)
        Unseen.open(panel)
        for _ in 0..<32 { RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 64)); panel.contentView?.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush() }
        defer { panel.orderOut(nil) }
        return Unseen.picture(of: panel)
    }

    /// ⌘Tab, on them.
    static func switcher() -> NSBitmapImageRep? {
        let stage = CardStage(), panel = OverlayPanel { CardStageView(stage: stage) }
        let entries = Made.allCases.map { one in CardStage.Entry(id: one.rawValue, window: AppWindow(id: CGWindowID(one.rawValue + 1), pid: 0, title: one.title, hiddenSpace: nil, element: nil), icon: NSWorkspace.shared.icon(forFile: one.app.path), title: one.title) }
        let grid = CardGrid(columns: 3, scale: 1.25), size = CardStage.slabSize(entries.count, grid), room = CGSize(width: size.width + 40, height: size.height + 40)
        panel.setFrame(NSRect(origin: Unseen.origin, size: room), display: false)
        Unseen.open(panel)
        stage.set(entries, grid: grid, slab: CGRect(x: 20, y: 20, width: size.width, height: size.height), moving: false)
        stage.previews.pretend(Dictionary(uniqueKeysWithValues: Made.allCases.compactMap { one in one.picture.map { (CGWindowID(one.rawValue + 1), $0) } }))
        stage.selected = 1
        for _ in 0..<32 { RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 64)); panel.contentView?.layoutSubtreeIfNeeded(); panel.displayIfNeeded(); CATransaction.flush() }
        defer { panel.orderOut(nil) }
        return Unseen.picture(of: panel)
    }

    /// Looked at by Rewind as if they had been worked in this morning.
    static func remember(ago: TimeInterval? = nil) {
        Pref.rewind.value = true
        CLI.wait { await Rewind.shared.forgetAll() }
        var time = Calendar.current.startOfDay(for: .now).addingTimeInterval(-86400 + 9.5 * 3600)
        if let ago { time = .now.addingTimeInterval(-ago) }
        for (n, one) in Made.allCases.enumerated() {
            guard let whole = one.picture else { continue }
            let small = whole.fitted(to: 1200), place = one.place
            do {
                _ = CLI.wait { await Rewind.shared.take(small, whole: { whole }, window: CGWindowID(n + 1), points: CGSize(width: 1200, height: 800), app: one.app.name, path: one.app.path, title: one.title, at: time) { place } }
            }
            time.addTimeInterval(1500)
        }
    }

    /// Search everything as it looks once there are things.
    private final class SampleEverything: Screen {
        let title = "Search everything", placeholder = "Describe what you’re looking for", symbol = "sparkle.magnifyingglass", initialQuery = "wifi at the hotel", layout = ScreenLayout.split
        let filters = ["All", "Documents", "Images", "Code", "Clipboard", "Rewind", "Dictation"]
        func results(for query: String, filter: String?) -> [ResultSection] {
            func one(_ title: String, _ about: String, _ icon: ItemIcon, _ text: String) -> Item {
                Item(id: title, title: title, subtitle: about, icon: icon, actions: [LauncherAction("Open", symbol: "arrow.up.forward.square") { .stay }], learns: false, preview: .text(text))
            }
            let page = ItemIcon.image(NSWorkspace.shared.icon(for: .rtf))
            return [ResultSection(title: nil, items: [
                one("Lisbon.rtf", "~/Documents/Travel", page, "Lisbon\n\nRoom 14, second floor. Breakfast until 10.\n\nNetwork: Pensao-Guest\nPassword: azulejo-seven\n\nThe tram stop is at the end of the street. Buy the day ticket, it covers the ferry too."),
                one("Reception closes at 11 pm", "Copied from Mail", .tile("doc.on.clipboard", .systemBlue), ""),
                one("The internet drops out upstairs", "Dictated in Notes", .tile("waveform", .systemIndigo), ""),
                one("Packing list.rtf", "~/Documents/Travel", page, "")])]
        }
    }

    /// File search as it looks once there are files.
    private final class SampleFiles: Screen {
        let title = "Search files", placeholder = "Files", symbol = "folder", initialQuery = "lease"
        let filters = ["All", "Folders", "Documents", "Images", "PDFs", "Code"]
        func results(for query: String, filter: String?) -> [ResultSection] {
            func file(_ name: String, _ folder: String, _ type: UTType) -> Item {
                Item(id: name, title: name, subtitle: folder, icon: .image(NSWorkspace.shared.icon(for: type)), actions: [LauncherAction("Open", symbol: "arrow.up.forward.square") { .stay }, LauncherAction("Copy path", symbol: "doc.on.doc") { .stay }], learns: false)
            }
            func said(_ name: String, _ folder: String, _ line: String) -> Item {
                Item(id: name, title: name, actions: [LauncherAction("Open", symbol: "arrow.up.forward.square") { .stay }], learns: false, rich: FoundRow(path: (folder as NSString).appendingPathComponent(name).expandingTilde, line: line, typed: "lease"))
            }
            return [ResultSection(title: "Names", items: [file("Lease", "~/Documents/Flat · Yesterday, 16:20", .folder), file("Lease agreement.pdf", "~/Documents/Flat · 3 March", .pdf), file("Lease renewal.rtf", "~/Documents/Flat · 12 February", .rtf)]),
                    ResultSection(title: "Text", items: [said("Moving checklist.rtf", "~/Documents", "Ask for two signed copies of the lease before the 14th"), said("Notes from March.rtf", "~/Documents/Archive", "The new lease runs for eighteen months from April")])]
        }
    }
}

private struct SpellingLetter: View {
    let model: Bubble.Model
    /// A `*` before a word marks it.
    private static let lines = ["Hi Priya,", "I think *there going to be a bit late, so we could", "start *definately by seven. Can you *sent me the", "address again?"]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Self.lines, id: \.self) { line in
                HStack(spacing: 6) {
                    ForEach(Array(line.split(separator: " ").enumerated()), id: \.offset) { _, word in
                        let marked = word.hasPrefix("*")
                        Text(marked ? word.dropFirst() : word)
                            .overlay(alignment: .bottom) { if marked { Capsule().fill(Color.orange).frame(height: 2).offset(y: 2) } }
                            .overlay(alignment: .topLeading) { if word == "*there" { BubbleView(model: model, pick: { _, _ in }, ignore: { _ in }).frame(width: BubbleView.size(model.mark!).width, height: BubbleView.size(model.mark!).height).offset(x: -8, y: -40) } }
                    }
                }
                .zIndex(line.contains("*there") ? 1 : 0).padding(.bottom, line.hasPrefix("Hi") ? 24 : 0)
            }
        }
        .font(.system(size: 20)).foregroundStyle(Color.ink).environment(\.colorScheme, .dark)  // aza: an invented window
        .padding(30).frame(width: 560, height: 236, alignment: .leading)
        .background(Color(white: 0.13), in: .rect(cornerRadius: 16, style: .continuous))  // aza: an invented window
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct MadeWindow: View {
    let what: Showcase.Made

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.8)).frame(width: 15, height: 15) }  // aza: an invented window
                Text(what.title).font(.system(size: 18, weight: .semibold)).padding(.leading, 14)  // aza: an invented window
                Spacer()
            }
            .padding(.horizontal, 20).frame(height: 54).background(Color(white: 0.94))  // aza: an invented window
            page.padding(48).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .foregroundStyle(.black).background(.white)
    }

    private func head(_ text: String) -> some View { Text(text).font(.system(size: 46, weight: .bold)) }  // aza: an invented window
    private func line(_ text: String) -> some View { Text(text).font(.system(size: 25)) }  // aza: an invented window

    @ViewBuilder private var page: some View {
        switch what {
        case .trip:
            VStack(alignment: .leading, spacing: 22) {
                head("Lisbon in spring")
                ForEach(["Train from the airport takes twenty minutes", "Hotel near Rossio station, checked in after three", "Tram 28 early, before the queues", "Lunch at the market on Saturday", "Day trip to Sintra, bring good shoes", "Tile museum if it rains"], id: \.self) { one in HStack(spacing: 16) { Circle().strokeBorder(.orange, lineWidth: 3).frame(width: 24, height: 24); line(one) } }  // aza: an invented window
            }
        case .bread:
            VStack(alignment: .leading, spacing: 24) {
                RoundedRectangle(cornerRadius: 16).fill(LinearGradient(colors: [Color(red: 0.85, green: 0.62, blue: 0.36), Color(red: 0.55, green: 0.33, blue: 0.17)], startPoint: .topLeading, endPoint: .bottomTrailing)).frame(height: 250)  // aza: an invented window
                head("Slow bread")
                line("500 g flour, 350 g water, 10 g salt and a spoon of starter.")
                line("Mix in the evening and leave it covered until morning. Fold it four times, shape it, and bake at 240 degrees in a heavy pot with the lid on.")
            }
        case .month:
            VStack(alignment: .leading, spacing: 20) {
                head("March")
                Grid(horizontalSpacing: 6, verticalSpacing: 6) { ForEach(0..<5, id: \.self) { week in GridRow { ForEach(0..<7, id: \.self) { day in
                    let n = week * 7 + day + 1
                    VStack(alignment: .leading, spacing: 6) {
                        Text(n <= 31 ? "\(n)" : "").font(.system(size: 20, weight: .medium))  // aza: an invented window
                        if let plan = [4: ("Dentist", Color.blue), 10: ("Choir", .purple), 14: ("Lisbon", .orange), 15: ("Lisbon", .orange), 16: ("Lisbon", .orange), 24: ("Choir", .purple), 27: ("Dinner", .green)][n] {
                            Text(plan.0).font(.system(size: 17)).padding(.horizontal, 8).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4).background(plan.1.opacity(0.25), in: .rect(cornerRadius: 6))  // aza: an invented window
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Color(white: 0.965))  // aza: an invented window
                } } } }
            }
        case .budget:
            VStack(alignment: .leading, spacing: 18) {
                head("Kitchen budget")
                ForEach([("Cupboards", "2,400"), ("Worktop, oak", "860"), ("Tiles and grout", "310"), ("Plumber, two days", "720"), ("Paint", "95"), ("Left over", "615")], id: \.0) { one in
                    HStack { line(one.0); Spacer(); line(one.1).monospacedDigit() }
                    Divider()
                }
            }
        case .mail:
            VStack(alignment: .leading, spacing: 0) {
                ForEach([("Choir committee", "Rehearsal moves to the small hall"), ("Priya", "Photos from the weekend"), ("Library", "Your book is ready to collect"), ("Tom", "Can you bring the ladder on Sunday?"), ("Garden society", "Seed swap on the 22nd")], id: \.0) { one in
                    VStack(alignment: .leading, spacing: 6) { Text(one.0).font(.system(size: 26, weight: .semibold)); line(one.1).foregroundStyle(.gray) }.padding(.vertical, 20)  // aza: an invented window
                    Divider()
                }
            }
        case .tides:
            VStack(alignment: .leading, spacing: 24) {
                head("Tide tables")
                Canvas { context, size in
                    var path = Path(); path.move(to: CGPoint(x: 0, y: size.height))
                    for x in stride(from: 0.0, through: size.width, by: 4) { path.addLine(to: CGPoint(x: x, y: size.height * (0.5 - 0.38 * sin(x / size.width * 12.5)))) }
                    path.addLine(to: CGPoint(x: size.width, y: size.height)); path.closeSubpath()
                    context.fill(path, with: .linearGradient(Gradient(colors: [.blue.opacity(0.75), .cyan.opacity(0.25)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))  // aza: an invented window
                }.frame(height: 330)
                line("High water 06:12 and 18:40, low water 00:05 and 12:27.")
                line("The harbour empties twice a day. By six the boats lean on their keels.")
            }
        }
    }
}
