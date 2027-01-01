import AppKit
import AzaSystem
import Carbon.HIToolbox
import SwiftUI

/// What was on screen, by what it said or what it was about.
final class RewindScreen: Screen {
    let title = "Rewind"
    let placeholder = "Search Rewind"
    let symbol = "arrow.counterclockwise"
    let layout = ScreenLayout.split
    let initialQuery: String
    private var found: (query: String, visits: [Visit])?
    private var shown: [ResultSection] = []
    /// When each of the rows was, for the line of time over them.
    private(set) var times: [String: Date] = [:]

    init(query: String = "") { initialQuery = query }

    func results(for query: String, filter: String?) -> [ResultSection] {
        guard Pref.rewind.value else { return [ResultSection(title: nil, items: [Items.note("Rewind is off in Settings", symbol: symbol)])] }
        guard let found, found.query == query.trimmed else { return shown.isEmpty ? [Items.searching] : shown }
        times = Dictionary(found.visits.map { (Self.id($0), $0.end) }) { a, _ in a }
        if found.visits.isEmpty {
            shown = [ResultSection(title: nil, items: [Items.note(query.trimmed.isEmpty ? "Nothing recorded yet" : "No results", symbol: symbol)])]
        } else if query.trimmed.isEmpty {
            // By day, newest first.
            shown = []
            for visit in found.visits {
                let day = Self.day(visit.end)
                if shown.last?.title != day { shown.append(ResultSection(title: day, items: [])) }
                shown[shown.count - 1].items.append(row(visit, ""))
            }
        } else { shown = [ResultSection(title: nil, items: found.visits.map { row($0, query.trimmed) })] }
        return shown
    }

    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? {
        guard Pref.rewind.value else { return nil }
        let text = query.trimmed, visits = await Rewind.shared.find(text)
        guard !Task.isCancelled else { return nil }
        found = (text, visits)
        return results(for: query, filter: filter)
    }

    func dismissed() { Task { await Rewind.shared.done() }; Moments.clear() }

    private static func id(_ visit: Visit) -> String { "rewind:\(visit.frame)" }
    private static func day(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date.timeIntervalSinceNow > -6 * 86400 ? .dateTime.weekday(.wide) : .dateTime.day().month(.wide))
    }

    private func row(_ visit: Visit, _ words: String) -> Item { Self.item(visit, words) { [weak self] in self?.found?.visits.removeAll { $0.id == visit.id } } }

    static func item(_ visit: Visit, _ words: String, deleted: @escaping () -> Void = {}) -> Item {
        let stayed = visit.end.timeIntervalSince(visit.start), url = Self.url(visit.place)
        let details = [visit.app, Items.when(visit.end), stayed >= 60 ? Duration.seconds(stayed).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1)) : ""].filter { !$0.isEmpty }
        var actions: [LauncherAction] = []
        if let url {
            actions.append(LauncherAction(url.isFileURL ? "Open file" : "Open page", symbol: "arrow.up.forward") { if url.isFileURL { Opener.open(url) } else { NSWorkspace.shared.open(url) }; return .close })
            actions.append(LauncherAction(url.isFileURL ? "Copy path" : "Copy link", symbol: "link", key: .command(kVK_ANSI_C, .shift)) { Paste.copy(url.isFileURL ? url.path : url.absoluteString); return .close })
        } else { actions.append(LauncherAction("Open \(visit.app)", symbol: "arrow.up.forward.app") { AppCatalog.open(visit.path); return .close }) }
        actions += [
            LauncherAction("Copy text", symbol: "doc.on.doc", key: .command(kVK_Return)) { Task { Paste.copy(await Rewind.shared.lines(visit.frame).map(\.text).joined(separator: "\n")) }; return .close },
            LauncherAction("Copy image", symbol: "photo", key: .command(kVK_Return, .shift)) {
                Task { if let image = await Rewind.shared.picture(visit.frame) { Paste.board.clearContents(); Paste.board.writeObjects([NSImage(cgImage: image, size: .zero)]) } }; return .close
            },
            LauncherAction("Delete", symbol: "trash", key: .command(kVK_Delete), destructive: true) {
                deleted()
                Task { await Rewind.shared.forget([visit.id]) }; return .refresh
            },
            LauncherAction("Delete last hour…", symbol: "clock.badge.xmark", destructive: true) {
                .push(AskScreen(title: "Delete the last hour of Rewind?", yes: "Delete", symbol: "clock.badge.xmark") { Task { await Rewind.shared.forget(since: .now.addingTimeInterval(-3600)); Launcher.shared.model.search() } })
            },
        ]
        let name = visit.title.trimmed.nonEmpty ?? url?.host() ?? visit.app
        return Item(id: Self.id(visit), title: name, subtitle: details.joined(separator: " · "), icon: visit.path.isEmpty ? .symbol("macwindow") : .file(visit.path), actions: actions, learns: false,
                    preview: .moment(visit.frame, words))
    }

    private static func url(_ place: String) -> URL? {
        guard !place.isEmpty, let url = place.hasPrefix("/") ? URL(fileURLWithPath: place) : URL(string: place), let scheme = url.scheme, ["http", "https", "file"].contains(scheme) else { return nil }
        return url.isFileURL && !FileManager.default.fileExists(atPath: url.path) ? nil : url
    }
}

/// The pictures shown lately, so stepping back finds them there.
enum Moments {
    struct Moment { let image: CGImage?, lines: [Line] }
    private static var kept: [Int64: Moment] = [:], order: [Int64] = []
    static func ready(_ frame: Int64) -> Moment? { kept[frame] }
    static func get(_ frame: Int64) async -> Moment {
        if let known = kept[frame] { return known }
        async let image = Rewind.shared.picture(frame), lines = Rewind.shared.lines(frame)
        let made = Moment(image: await image, lines: await lines)
        if kept[frame] == nil { order.append(frame) }
        kept[frame] = made
        if order.count > 16 { kept[order.removeFirst()] = nil }
        return made
    }
    static func clear() { kept = [:]; order = [] }
}

/// A window as it was, with what was searched for marked where it stood.
struct MomentPreview: View {
    let frame: Int64, words: String
    @State private var made: (frame: Int64, moment: Moments.Moment)?

    var body: some View {
        let moment = made.flatMap { $0.frame == frame ? $0.moment : nil } ?? Moments.ready(frame)
        VStack(spacing: 10) {
            if let moment {
                let hits = Self.hits(moment.lines, words)
                if let image = moment.image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .overlay { GeometryReader { room in
                            ForEach(hits.indices, id: \.self) { n in
                                let box = hits[n].box
                                RoundedRectangle(cornerRadius: Space.x2, style: .continuous).fill(Color.found.opacity(0.5)).blendMode(.multiply)
                                    .frame(width: box.width * room.size.width + 4, height: box.height * room.size.height + 2).offset(x: box.minX * room.size.width - 2, y: box.minY * room.size.height - 1)
                            }
                        } }
                        .clipShape(RoundedRectangle(cornerRadius: Corner.small, style: .continuous)).overlay(RoundedRectangle(cornerRadius: Corner.small, style: .continuous).strokeBorder(.primary.opacity(0.12)))
                }
                // The words themselves: those found first, large enough to read.
                ScrollView {
                    Text((hits.isEmpty ? moment.lines : hits).prefix(64).map(\.text).joined(separator: "\n")).type(.note).foregroundStyle(.primary.opacity(0.8)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
            }
        }
        .padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: frame) { made = (frame, await Moments.get(frame)) }
    }

    private static func hits(_ lines: [Line], _ words: String) -> [Line] {
        let wanted = Everything.words(words).filter { $0.count > 1 }.map { " " + $0 }
        guard !wanted.isEmpty else { return [] }
        return lines.filter { line in let text = " " + String(line.text.folded.map { $0.isLetter || $0.isNumber ? $0 : " " }); return wanted.contains { text.contains($0) } }
    }
}

/// When each thing found was, from the first to now; the chosen one stands out, and a press goes to the nearest.
struct TimeStrip: View {
    var model: LauncherModel
    let screen: RewindScreen

    var body: some View {
        let times = model.items.map { screen.times[$0.id] }, first = times.compactMap(\.self).min() ?? .now, last = max(times.compactMap(\.self).max() ?? .now, first.addingTimeInterval(60)), whole = last.timeIntervalSince(first)
        GeometryReader { room in
            let width = room.size.width - 16
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Corner.small, style: .continuous).fill(.primary.opacity(0.06))
                Canvas { context, size in
                    for time in times { if let time { context.fill(Path(roundedRect: CGRect(x: 8 + time.timeIntervalSince(first) / whole * width - 1, y: 7, width: 2, height: size.height - 14), cornerRadius: 1), with: .color(.primary.opacity(0.3))) } }
                }
                if times.indices.contains(model.selection), let now = times[model.selection] {
                    Capsule().fill(Appearance.shared.tint).frame(width: 4, height: room.size.height - 6).offset(x: 8 + now.timeIntervalSince(first) / whole * width - 2).motion(.touch, value: model.selection)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let at = first.addingTimeInterval((drag.location.x - 8) / width * whole)
                if let near = times.indices.filter({ times[$0] != nil }).min(by: { abs(times[$0]!.timeIntervalSince(at)) < abs(times[$1]!.timeIntervalSince(at)) }) { model.go(to: near) }
            })
        }
        .frame(height: 26).padding(.horizontal, 16).frame(height: LauncherModel.chipsHeight).accessibilityHidden(true)
    }
}
