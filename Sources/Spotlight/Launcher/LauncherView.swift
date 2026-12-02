import AppKit
import QuickLookThumbnailing
import SwiftUI

struct LauncherView: View {
    var model: LauncherModel
    let field: SearchFieldController

    static let width: CGFloat = 680
    static let radius: CGFloat = LauncherModel.fieldHeight / 2

    var body: some View {
        // One glass panel whose search field never moves: with nothing to
        // show it is the bar; results grow it downwards. The window is as tall
        // as the panel can get, and clear (so click-through) below it.
        VStack(spacing: 0) {
            fieldRow.frame(height: LauncherModel.fieldHeight)
            if model.showsResults {
                Divider().padding(.horizontal, 20).opacity(0.5)
                if let filters = model.screen?.filters, !filters.isEmpty {
                    Chips(model: model, filters: filters)
                }
                // Only the height animates; the rows themselves change at
                // once, never cross-fading into each other.
                // Each screen gets a list of its own, which starts where that
                // screen was left.
                content
                    .id(model.level?.id)
                    .animation(.smooth(duration: 0.16)) { $0.frame(height: model.contentHeight, alignment: .top) }
            }
        }
        .frame(width: Self.width)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .padding(LauncherModel.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// The mode's symbol, the field with the top result after it, and ⋯.
    private var fieldRow: some View {
        HStack(spacing: 10) {
            Image(systemName: model.screen?.symbol ?? "magnifyingglass")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
                .onTapGesture { if model.levels.count > 1 { model.pop() } }
            ZStack(alignment: .leading) {
                SearchField(controller: field, placeholder: model.screen?.placeholder ?? "Search")
                    .frame(height: 30)
                if let completion = model.completion {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: field.textWidth(model.query) + 6)
                        Text("— \(completion)")
                            .font(.system(size: 22))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    .allowsHitTesting(false)
                }
            }
            if model.isRecordingShortcut {
                Text("Press the new shortcut").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            if model.showsResults, (model.selected?.actions.count ?? 0) > 1 {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
                    .onTapGesture { model.showActions() }
                    .help("Actions (⌘K)")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
    }

    @ViewBuilder private var content: some View {
        switch model.layout {
        case .list:
            ResultList(model: model)
        case .split:
            HStack(spacing: 0) {
                ResultList(model: model).frame(width: 340)
                Divider().opacity(0.5)
                PreviewPane(preview: model.selected?.preview, item: model.selected)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .grid(let columns):
            ResultGrid(model: model, columns: columns)
        case .document:
            if case .definition(let entry)? = model.selected?.preview {
                DefinitionView(entry: entry)
            } else {
                EmptyState(text: model.items.isEmpty ? "No definition found" : "")
            }
        }
    }
}

/// Capsules under the field that narrow the results.
private struct Chips: View {
    var model: LauncherModel
    let filters: [String]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.self) { filter in
                    let chosen = (model.filter ?? filters.first) == filter
                    Text(filter)
                        .font(.system(size: 13))
                        .foregroundStyle(chosen ? .primary : .secondary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.primary.opacity(chosen ? 0.13 : 0.05)))
                        .contentShape(Capsule())
                        .onTapGesture { model.choose(filter: filter) }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.never)
        .frame(height: LauncherModel.chipsHeight)
    }
}

private struct EmptyState: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 13)).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: List

private struct ResultList: View {
    var model: LauncherModel
    @State private var position: ScrollPosition

    init(model: LauncherModel) {
        self.model = model
        // Where this screen was scrolled to when it was last showing.
        _position = State(initialValue: ScrollPosition(y: model.scrollOffset))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let offsets = Self.offsets(model.sections)
                    ForEach(Array(model.sections.enumerated()), id: \.offset) { sectionIndex, section in
                        if let title = section.title {
                            Text(title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .frame(height: LauncherModel.headerHeight, alignment: .bottomLeading)
                        }
                        ForEach(Array(section.items.enumerated()), id: \.offset) { itemIndex, item in
                            let index = offsets[sectionIndex] + itemIndex
                            Group {
                                if let answer = item.answer {
                                    AnswerRow(item: item, answer: answer, isSelected: index == model.selection)
                                } else {
                                    ResultRow(item: item, isSelected: index == model.selection)
                                }
                            }
                            .id(index)
                            .contentShape(Rectangle())
                            .onTapGesture { model.activate(index) }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                model.scrollOffset = offset
            }
            // One tracker for the whole list: the row under the pointer is
            // worked out from the rows' heights, which are fixed.
            .background(PointerMoves { point in
                if let index = Self.row(at: point.y + model.scrollOffset, in: model.sections) { model.hover(index) }
            })
            .onChange(of: model.selection) { _, selection in
                // The keyboard moved it: keep it in view. The pointer is
                // already on it.
                if !model.selectionFromPointer { proxy.scrollTo(selection) }
            }
            // New results start at the top.
            .onChange(of: model.query) { position.scrollTo(y: 0) }
            .onChange(of: model.filter) { position.scrollTo(y: 0) }
        }
    }

    /// The row at a height in the list's content.
    static func row(at y: CGFloat, in sections: [ResultSection]) -> Int? {
        var top: CGFloat = 6
        var index = 0
        for section in sections {
            if section.title != nil { top += LauncherModel.headerHeight }
            for item in section.items {
                let height = item.answer != nil ? LauncherModel.answerHeight : LauncherModel.rowHeight
                if y >= top, y < top + height { return index }
                top += height
                index += 1
            }
            if y < top { return nil }
        }
        return nil
    }

    static func offsets(_ sections: [ResultSection]) -> [Int] {
        var running = 0
        return sections.map { section in
            defer { running += section.items.count }
            return running
        }
    }
}

/// An icon, a name, and a grey line of what it is, as macOS's Spotlight lists
/// things. A shortcut sits on the right in a small grey capsule.
struct ResultRow: View {
    let item: Item
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            IconView(icon: item.icon, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 14.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if !item.accessory.isEmpty {
                Text(item.accessory)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.primary.opacity(0.06)))
            }
            if let on = item.toggle {
                // A setting's switch, as it is: ↩ flips it.
                Toggle("", isOn: .constant(on)).toggleStyle(.switch).controlSize(.small).labelsHidden().allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: LauncherModel.rowHeight)
        .background {
            if isSelected { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.08)) }
        }
    }
}

/// A calculation, definition or color, answered right in the list.
private struct AnswerRow: View {
    let item: Item
    let answer: Answer
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            if let color = answer.color {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(nsColor: color))
                    .frame(width: 40, height: 40)
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.primary.opacity(0.15)))
            } else {
                IconView(icon: item.icon, size: 40)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(answer.value)
                    .font(.system(size: 22, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .textSelection(.enabled)
                if !answer.detail.isEmpty {
                    Text(answer.detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .frame(height: LauncherModel.answerHeight)
        .background {
            if isSelected { RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.08)) }
        }
    }
}

// MARK: Grid

private struct ResultGrid: View {
    var model: LauncherModel
    let columns: Int
    @State private var position: ScrollPosition

    /// Where each section's cells are in the content, kept as they are laid
    /// out; not state, since nothing is drawn from it.
    @State private var geometry = Geometry()
    private nonisolated static let space = "grid"

    final class Geometry {
        var frames: [Int: CGRect] = [:]
    }

    init(model: LauncherModel, columns: Int) {
        self.model = model
        self.columns = columns
        _position = State(initialValue: ScrollPosition(y: model.scrollOffset))
    }

    /// The cell at a point in the content.
    private func cell(at point: CGPoint) -> Int? {
        guard let (section, frame) = geometry.frames.first(where: { $0.value.contains(point) }),
              model.sections.indices.contains(section) else { return nil }
        let count = model.sections[section].items.count
        let rows = (count + columns - 1) / columns
        guard rows > 0, frame.width > 0 else { return nil }
        let column = min(columns - 1, Int((point.x - frame.minX) / (frame.width / CGFloat(columns))))
        let row = min(rows - 1, Int((point.y - frame.minY) / (frame.height / CGFloat(rows))))
        let inSection = row * columns + column
        guard inSection < count else { return nil }
        return ResultList.offsets(model.sections)[section] + inSection
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let offsets = ResultList.offsets(model.sections)
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.sections.enumerated()), id: \.offset) { sectionIndex, section in
                        if let title = section.title {
                            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                                .padding(.horizontal, 10).padding(.top, 6)
                        } else if sectionIndex > 0 {
                            Divider().padding(.horizontal, 10).padding(.vertical, 6).opacity(0.6)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns), spacing: 2) {
                            ForEach(Array(section.items.enumerated()), id: \.offset) { itemIndex, item in
                                let index = offsets[sectionIndex] + itemIndex
                                GridCell(item: item, isSelected: index == model.selection)
                                    .id(index)
                                    .contentShape(Rectangle())
                                    .onTapGesture { model.activate(index) }
                            }
                        }
                        // Where each section's cells are, for the pointer.
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frame in
                            geometry.frames[sectionIndex] = frame
                        }
                    }
                }
                .padding(10)
                .coordinateSpace(.named(Self.space))
            }
            .scrollIndicators(.never)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                model.scrollOffset = offset
            }
            .background(PointerMoves { point in
                if let index = cell(at: CGPoint(x: point.x, y: point.y + model.scrollOffset)) { model.hover(index) }
            })
            .onChange(of: model.selection) { _, selection in
                if !model.selectionFromPointer { proxy.scrollTo(selection) }
            }
            .onChange(of: model.query) { position.scrollTo(y: 0) }
            .onChange(of: model.filter) { position.scrollTo(y: 0) }
        }
    }
}

private struct GridCell: View {
    let item: Item
    let isSelected: Bool

    var body: some View {
        Group {
            if case .emoji(let emoji) = item.icon {
                Text(emoji).font(.system(size: 34)).frame(height: 58)
            } else {
                // An app: its icon with its name under it.
                VStack(spacing: 6) {
                    IconView(icon: item.icon, size: 56)
                    Text(item.title).font(.system(size: 11.5)).lineLimit(1).truncationMode(.tail)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
                .frame(height: 96)
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isSelected ? AnyShapeStyle(.primary.opacity(0.12)) : AnyShapeStyle(.clear))
        }
        .help(item.title)
    }
}

// MARK: Icons

struct IconView: View {
    let icon: ItemIcon
    let size: CGFloat

    var body: some View {
        switch icon {
        case .file(let path):
            Image(nsImage: Icons.icon(for: path)).resizable().frame(width: size, height: size)
        case .symbol(let name):
            SettingsTile(symbol: name, color: .systemGray, size: size)
        case .tile(let name, let color):
            SettingsTile(symbol: name, color: color, size: size)
        case .layout(let part):
            WindowLayoutGlyph(part: part, size: size)
        case .emoji(let emoji):
            Text(emoji).font(.system(size: size * 0.82)).frame(width: size, height: size)
        case .image(let image):
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
        case .thumbnail(let url):
            SmallThumbnail(url: url, size: size)
        case .color(let color):
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(Color(nsColor: color))
                .frame(width: size * 0.86, height: size * 0.86)
                .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).strokeBorder(.primary.opacity(0.15)))
                .frame(width: size, height: size)
        case .none:
            Color.clear.frame(width: size, height: size)
        }
    }
}

/// A picture of a file in a row, made once and kept.
private struct SmallThumbnail: View {
    let url: URL
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            } else {
                Image(nsImage: Icons.icon(for: url.path)).resizable()
            }
        }
        .frame(width: size, height: size)
        .task(id: url) { image = await Thumbnails.cached(url, size: size) }
    }
}

/// File and app icons, kept for a while: asking for one is a trip to the
/// icon service. The icon service draws them, and shares what it drew with
/// every app, so a kept icon costs Spotlight little.
enum Icons {
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 400
        return cache
    }()

    static func icon(for path: String) -> NSImage {
        if let cached = cache.object(forKey: path as NSString) { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 64, height: 64)
        cache.setObject(image, forKey: path as NSString)
        return image
    }
}

// MARK: Preview

private struct PreviewPane: View {
    let preview: Preview?
    let item: Item?

    var body: some View {
        VStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            // What it is and where it came from; a file says so itself.
            if let item, !item.subtitle.isEmpty, !isFile {
                Divider().opacity(0.5)
                Text(item.subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            }
        }
    }

    private var isFile: Bool {
        if case .file = preview { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        Group {
            switch preview {
            case .text(let text):
                ScrollView {
                    // A screenful and more: drawing all of a very long text
                    // would hold up the launcher.
                    Text(text.count > 6000 ? text.prefix(6000) + "…" : text)
                        .font(.system(size: 12.5, design: text.looksLikeCode ? .monospaced : .default))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            case .image(let url):
                Thumbnail(url: url)
                    .padding(14)
            case .file(let url):
                FilePreview(url: url)
            case .color(let color, let values):
                VStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(nsColor: color))
                        .frame(width: 140, height: 140)
                        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.15)))
                    ForEach(values, id: \.self) { Text($0).font(.system(size: 13, design: .monospaced)).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .definition(let entry):
                DefinitionView(entry: entry)
            case nil:
                EmptyState(text: item == nil ? "Nothing here yet" : "")
            }
        }
    }
}

private struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
            } else if failed {
                // Moved or deleted since it was copied.
                VStack(spacing: 8) {
                    Image(systemName: "photo.badge.exclamationmark").font(.system(size: 30)).foregroundStyle(.tertiary)
                    Text(FileManager.default.fileExists(atPath: url.path) ? "No preview" : "The file is gone")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            image = nil
            failed = false
            image = await Thumbnails.image(for: url, size: CGSize(width: 400, height: 360))
            failed = image == nil
        }
    }
}

private struct FilePreview: View {
    let url: URL
    @State private var thumbnail: NSImage?

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: thumbnail ?? Icons.icon(for: url.path)).resizable().aspectRatio(contentMode: .fit)
                .frame(maxWidth: 220, maxHeight: 200)
            Text(url.lastPathComponent).font(.system(size: 14, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
            Text(url.deletingLastPathComponent().path.abbreviatingTilde).font(.system(size: 11)).foregroundStyle(.secondary)
                .lineLimit(2).multilineTextAlignment(.center).truncationMode(.middle)
            if let details = details {
                Text(details).font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) { thumbnail = await Thumbnails.image(for: url, size: CGSize(width: 440, height: 400)) }
    }

    private var details: String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]) else { return nil }
        var parts: [String] = []
        if values.isDirectory != true, let size = values.fileSize { parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        if let date = values.contentModificationDate { parts.append("Modified " + date.formatted(.relative(presentation: .named))) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Small pictures of files, made by Quick Look off the main thread.
enum Thumbnails {
    private static let small: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 200
        return cache
    }()

    /// A row-sized picture, kept for next time.
    static func cached(_ url: URL, size: CGFloat) async -> NSImage? {
        if let image = small.object(forKey: url as NSURL) { return image }
        let image = await self.image(for: url, size: CGSize(width: size, height: size))
        if let image { small.setObject(image, forKey: url as NSURL) }
        return image
    }

    static func image(for url: URL, size: CGSize) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: 2, representationTypes: .thumbnail)
        guard let thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) else { return nil }
        return thumbnail.nsImage
    }
}

// MARK: Definition

struct DefinitionView: View {
    let entry: Definitions.Entry

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(entry.word).font(.system(size: 26, weight: .bold, design: .serif))
                    if let pronunciation = entry.pronunciation {
                        Text("| \(pronunciation) |").font(.system(size: 14)).foregroundStyle(.secondary)
                    }
                }
                ForEach(Array(entry.blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .heading(let text):
                        Text(text).font(.system(size: 13, weight: .semibold)).italic().foregroundStyle(.secondary).padding(.top, 6)
                    case .sense(let number, let text):
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let number { Text(number).font(.system(size: 13, weight: .bold)).frame(width: 16, alignment: .trailing) }
                            senseText(text)
                        }
                    case .subsense(let text):
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("•").foregroundStyle(.tertiary).frame(width: 16, alignment: .trailing)
                            senseText(text)
                        }
                        .padding(.leading, 16)
                    case .section(let title, let text):
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title.uppercased()).font(.system(size: 10.5, weight: .bold)).foregroundStyle(.secondary).tracking(0.6)
                            Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
                        }
                        .padding(.top, 8)
                    }
                }
            }
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
    }

    /// The definition, then its examples after the colon, softer.
    private func senseText(_ text: String) -> some View {
        let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
        var line = AttributedString(parts[0] + (parts.count > 1 ? ":" : ""))
        line.font = .system(size: 14)
        if parts.count > 1 {
            var example = AttributedString(" " + parts[1].trimmed)
            example.font = .system(size: 13.5).italic()
            example.foregroundColor = .secondary
            line += example
        }
        return Text(line).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Actions

private extension String {
    var looksLikeCode: Bool {
        let markers = ["{", "}", ";", "=>", "func ", "def ", "const ", "import ", "</", "  "]
        return markers.filter { contains($0) }.count >= 2
    }
}

/// The icon for anything that is not an app or a file, the way System
/// Settings draws its panes: a white glyph on a tile of solid colour, a touch
/// lighter at the top.
struct SettingsTile: View {
    let symbol: String
    let color: NSColor
    let size: CGFloat

    var body: some View {
        let tint = Color(nsColor: color)
        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
            .fill(LinearGradient(colors: [tint.mix(with: .white, by: 0.18), tint], startPoint: .top, endPoint: .bottom))
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white))
            .frame(width: size * 0.94, height: size * 0.94)
            .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
            .frame(width: size, height: size)
    }
}

/// Where a window command puts the window, drawn on a blue tile: a screen,
/// and the part of it the window fills.
private struct WindowLayoutGlyph: View {
    let part: CGRect
    let size: CGFloat

    var body: some View {
        let tint = Color(nsColor: .systemBlue)
        let width = size * 0.6, height = size * 0.44
        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
            .fill(LinearGradient(colors: [tint.mix(with: .white, by: 0.18), tint], startPoint: .top, endPoint: .bottom))
            .overlay {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(.white, lineWidth: 1.5)
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(.white)
                        .frame(width: max(2, (width - 5) * part.width), height: max(2, (height - 5) * part.height))
                        .offset(x: 2.5 + (width - 5) * part.minX, y: 2.5 + (height - 5) * part.minY)
                }
                .frame(width: width, height: height)
            }
            .frame(width: size * 0.94, height: size * 0.94)
            .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
            .frame(width: size, height: size)
    }
}
