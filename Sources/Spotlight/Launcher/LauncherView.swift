import AppKit
import AzaSystem
import QuickLookThumbnailing
import SwiftUI

struct LauncherView: View {
    var model: LauncherModel
    let field: SearchFieldController

    @Environment(\.colorScheme) private var scheme

    /// Set for the README's pictures.
    static var isPicture = false
    static let width: CGFloat = 680
    static let sidebar: CGFloat = 184
    static let radius: CGFloat = LauncherModel.fieldHeight / 2

    var body: some View {
        // One glass panel whose search field never moves: with nothing to
        // show it is the bar; results grow it downwards. The window is as tall
        // as the panel can get, and clear (so click-through) below it.
        VStack(spacing: 0) {
            fieldRow.frame(height: LauncherModel.fieldHeight)
            if model.showsResults {
                Divider().padding(.horizontal, 20).opacity(0.5)
                // Only the height animates; the rows themselves change at
                // once, never cross-fading into each other.
                // Each screen gets a list of its own, which starts where that
                // screen was left.
                // The height is the panel's, not the screen's: going from one screen to another moves it too.
                // The list has its full size at once and the panel opens over it, so a row chosen is never scrolled for a
                // height that is still on its way.
                // The chips are in it too: outside, their coming and going moved its edge over the first row.
                let filters = model.layout == .sidebar ? [] : model.screen?.filters ?? [], rewind = model.screen as? RewindScreen, height = model.contentHeight + (filters.isEmpty && rewind == nil ? 0 : LauncherModel.chipsHeight)
                VStack(spacing: 0) {
                    if !filters.isEmpty { Chips(model: model, filters: filters) }
                    if let rewind { TimeStrip(model: model, screen: rewind) }
                    VStack(spacing: 0) { content.id(model.level?.id) }.frame(height: model.contentHeight, alignment: .top)
                }
                .frame(height: height, alignment: .top)
                .transaction { $0.animation = nil }
                .modifier(PanelHeight(height: height))
                .motion(.move, value: height)
            }
        }
        .frame(width: Self.width)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        // Glass alone lets a busy wallpaper through to the small text and the highlight.
        .background(Color(white: scheme == .dark ? 0.26 : 0.93).opacity(0.55), in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))  // aza: glass over any wallpaper, measured for the panel
        .modifier(PanelGlass())
        .padding(LauncherModel.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// The mode's symbol, the field with the top result after it, and ⋯.
    private var fieldRow: some View {
        HStack(spacing: 10) {
            Button { if model.levels.count > 1 { model.pop() } } label: {
                Image(systemName: model.screen?.symbol ?? "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))  // aza: the search field's symbol
                    .foregroundStyle(.primary.opacity(0.7))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.levels.count > 1 ? "Back" : "")
            .accessibilityLabel("Back").accessibilityHidden(model.levels.count < 2)
            ZStack(alignment: .leading) {
                SearchField(controller: field, placeholder: model.screen?.placeholder ?? "Search")
                    .frame(height: 30)
                if let completion = model.completion {
                    HStack(spacing: 0) {
                        Color.clear.frame(width: field.textWidth(model.query) + 6)
                        Text("— \(completion)")
                            .font(.system(size: 22))  // aza: the search field
                            .foregroundStyle(.primary.opacity(0.55))
                            .lineLimit(1)
                    }
                    .allowsHitTesting(false)
                }
            }
            if model.isRecordingShortcut {
                Text("Press the new shortcut").type(.note).foregroundStyle(.primary.opacity(0.7))
            }
            ActionsButton(model: model)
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
                ChosenPreview(model: model).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .sidebar:
            HStack(spacing: 0) {
                Sidebar(model: model).frame(width: Self.sidebar)
                Divider().opacity(0.5)
                ResultList(model: model).frame(maxWidth: .infinity)
            }
        case .editor:
            if let snippet = model.screen as? SnippetScreen { SnippetEditor(model: model, screen: snippet) }
        case .grid(let columns):
            ResultGrid(model: model, columns: columns)
        case .document:
            if case .definition(let entry)? = model.selected?.preview {
                DefinitionView(page: entry)
            } else {
                EmptyState(text: model.items.isEmpty && !model.isWaiting ? "No definition found" : "")
            }
        }
    }
}

/// A panel's glass. Drawn into a picture there is none, and what lies on it would come out black: a plain ground stands in.
struct PanelGlass: ViewModifier {
    var radius: CGFloat = LauncherView.radius
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if LauncherView.isPicture { content.background(Color(white: 0.15), in: shape).overlay(shape.strokeBorder(.white.opacity(0.14))) } else { content.glassEffect(.regular, in: shape) }  // aza: the README's pictures are dark
    }
}

/// The height of what is under the field, on its way from one to another.
private struct PanelHeight: ViewModifier, Animatable {
    var height: CGFloat
    nonisolated var animatableData: CGFloat { get { height } set { height = newValue } }
    func body(content: Content) -> some View { content.frame(height: height, alignment: .top).clipped() }
}

// What follows the selection, each on its own: moving it draws these and two rows, not the whole panel.

private struct ActionsButton: View {
    var model: LauncherModel

    var body: some View {
        if model.showsResults, (model.selected?.actions.count ?? 0) > 1 {
            if LauncherView.isPicture {
                Image(systemName: "ellipsis").frame(width: 28, height: 28).background(Color.primary.opacity(0.125), in: .circle)
            } else {
                Button("Actions", systemImage: "ellipsis") { model.showActions() }
                    .labelStyle(.iconOnly).buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.extraLarge)
                    .help("Actions (⌘K)")
            }
        }
    }
}

private struct ChosenPreview: View {
    var model: LauncherModel
    var body: some View { PreviewPane(preview: model.selected?.preview, item: model.selected) }
}

/// A row's press and what VoiceOver hears of it. It doesn't look at the selection, or moving that would draw every row there is.
private struct Selectable: ViewModifier {
    var model: LauncherModel
    let index: Int
    @Environment(\.accessibilityVoiceOverEnabled) private var speaks

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .onTapGesture { model.activate(index) }
            .accessibilityAddTraits(speaks && index == model.selection ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.activate(index) }
    }
}

/// The one highlight there is, where the selection is.
private struct Chosen: View {
    var model: LauncherModel
    var radius: CGFloat = 10

    var body: some View {
        let index = model.selection
        // A note can't be chosen.
        if model.plan.frames.indices.contains(index), model.items.indices.contains(index), !model.items[index].actions.isEmpty {
            let frame = model.plan.frames[index]
            Highlight(radius: radius).frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
        }
    }
}

/// Scrolls the list to the selection when the keyboard moved it. The pointer is already on it.
private struct Follow: View {
    var model: LauncherModel
    let proxy: ScrollViewProxy
    @Binding var position: ScrollPosition

    var body: some View {
        Color.clear.onChange(of: model.selection) { _, selection in
            guard !model.selectionFromPointer else { return }
            // All the way up at the first one, so the title over it shows too.
            if selection < (model.layout.isGrid ? model.columns : 1) { position.scrollTo(y: 0) } else { proxy.scrollTo(selection) }
        }
    }
}

/// Capsules under the field that narrow the results.
private struct Chips: View {
    var model: LauncherModel
    let filters: [String]

    var body: some View {
        ScrollViewReader { list in
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(filters, id: \.self) { filter in
                    let chosen = (model.filter ?? filters.first) == filter
                    Chip(name: filter, chosen: chosen) { model.choose(filter: filter) }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.never)
        // ⇥ goes on past the edge: the chosen one is always seen.
        .onChange(of: model.filter) { move(.quick) { list.scrollTo(model.filter ?? filters.first, anchor: .center) } }
        }
        .frame(height: LauncherModel.chipsHeight)
    }
}

private struct Chip: View {
    let name: String, chosen: Bool, choose: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: choose) {
            Text(name)
                .font(.system(size: 13, weight: chosen ? .semibold : .regular))  // aza: a chip keeps its size when chosen
                .foregroundStyle(.primary.opacity(chosen || over ? 1 : 0.7))
                .padding(.horizontal, 10.5)
                .frame(height: 28)
                .background(Capsule().fill(.primary.opacity(chosen ? 0.16 : over ? 0.11 : 0.06)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(PointerMoves(left: { over = false }) { _ in if !over { over = true } })
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The screen's filters down its left side; while something is searched for none is marked, for all are searched.
private struct Sidebar: View {
    var model: LauncherModel
    @State private var over: Int?
    private static let row: CGFloat = 22, inset: CGFloat = 8

    var body: some View {
        let filters = model.screen?.filters ?? [], chosen = model.query.isEmpty ? model.filter ?? filters.first : nil
        VStack(spacing: 0) {
            ForEach(Array(filters.enumerated()), id: \.element) { n, filter in
                Button { model.choose(filter: filter) } label: {
                    HStack(spacing: 8) {
                        IconView(icon: model.screen?.icon(of: filter) ?? .none, size: 18)
                        Text(filter).type(.body).lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: Self.row, maxHeight: Self.row, alignment: .leading)
                    .background { if filter == chosen || n == over { Highlight(radius: Corner.small).opacity(filter == chosen ? 1 : 0.5) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(filter == chosen ? .isSelected : [])
            }
        }
        .padding(Self.inset)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(PointerMoves(left: { over = nil }) { point in
            let n = Int(((point.y - Self.inset) / Self.row).rounded(.down)), now = filters.indices.contains(n) ? n : nil
            if over != now { over = now }
        })
    }
}

private struct EmptyState: View {
    let text: String
    var body: some View {
        Text(text).type(.detail).foregroundStyle(.primary.opacity(0.7)).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: List

private struct ResultList: View {
    var model: LauncherModel
    @State private var position: ScrollPosition
    @State private var pointer = PointerMoves.Spot()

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
                                .type(.label)
                                .foregroundStyle(.primary.opacity(0.7))
                                .padding(.horizontal, 10.5)
                                .padding(.bottom, 4)
                                .frame(height: LauncherModel.headerHeight, alignment: .bottomLeading)
                        }
                        ForEach(Array(section.items.enumerated()), id: \.offset) { itemIndex, item in
                            let index = offsets[sectionIndex] + itemIndex
                            Group {
                                if let rich = item.rich {
                                    AnyView(rich)
                                        .padding(.horizontal, 10)
                                        .frame(maxWidth: .infinity, minHeight: item.height, maxHeight: item.height, alignment: .leading)
                                        .accessibilityElement(children: .ignore).accessibilityLabel(rich.spoken)
                                } else {
                                    ResultRow(item: item).accessibilityElement(children: .combine)
                                }
                            }
                            .modifier(Selectable(model: model, index: index))
                            .id(index)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(alignment: .topLeading) { Chosen(model: model) }
            }
            .scrollIndicators(.never)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                model.scrollOffset = offset
                if model.wheeled { pointer.tell() }
            }
            .background(PointerMoves(spot: pointer) { model.hover(at: $0, scrolled: model.wheeled) })
            .onAppear { model.locate = { [pointer] in pointer.tell() } }
            .background { Follow(model: model, proxy: proxy, position: $position) }
            // New results start at the top.
            .onChange(of: model.query) { position.scrollTo(y: 0) }
            .onChange(of: model.filter) { position.scrollTo(y: 0) }
        }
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

    var body: some View {
        HStack(spacing: 12) {
            IconView(icon: item.icon, size: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .type(.body)
                    .lineLimit(1)
                    .truncationMode(item.isProse ? .tail : .middle)
                if !item.subtitle.isEmpty {
                    Text(item.subtitle)
                        .type(.note)
                        .foregroundStyle(.primary.opacity(0.7))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            if !item.accessory.isEmpty {
                Text(item.accessory)
                    .type(.note)
                    .foregroundStyle(.primary.opacity(0.7))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: Corner.small, style: .continuous).fill(.primary.opacity(0.06)))
            }
            if let on = item.toggle {
                // A setting's switch, as it is: ↩ flips it.
                Toggle("", isOn: .constant(on)).toggleStyle(.switch).controlSize(.small).labelsHidden().allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: LauncherModel.rowHeight)
    }
}

/// Behind the selected row.
struct Highlight: View {
    var radius: CGFloat = 10
    var body: some View { RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.primary.opacity(0.125)) }
}

// MARK: Grid

private struct ResultGrid: View {
    var model: LauncherModel
    let columns: Int
    @State private var position: ScrollPosition

    @State private var pointer = PointerMoves.Spot()

    init(model: LauncherModel, columns: Int) {
        self.model = model
        self.columns = columns
        _position = State(initialValue: ScrollPosition(y: model.scrollOffset))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let offsets = ResultList.offsets(model.sections)
                LazyVStack(alignment: .leading, spacing: Plan.gridSpacing) {
                    ForEach(Array(model.sections.enumerated()), id: \.offset) { sectionIndex, section in
                        if let title = section.title {
                            Text(title).type(.label).foregroundStyle(.primary.opacity(0.7))
                                .padding(.horizontal, 10).frame(height: Plan.titleHeight, alignment: .bottomLeading)
                        } else if sectionIndex > 0 {
                            Divider().padding(.horizontal, 10).frame(height: Plan.dividerHeight).opacity(0.6)
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Plan.gridGap), count: columns), spacing: Plan.gridGap) {
                            ForEach(Array(section.items.enumerated()), id: \.offset) { itemIndex, item in
                                let index = offsets[sectionIndex] + itemIndex
                                GridCell(item: item, height: Plan.cellHeight(columns))
                                    .modifier(Selectable(model: model, index: index))
                                    .id(index)
                            }
                        }
                    }
                }
                .padding(Plan.gridInset)
                .background(alignment: .topLeading) { Chosen(model: model, radius: 12) }
            }
            .scrollIndicators(.never)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                model.scrollOffset = offset
                if model.wheeled { pointer.tell() }
            }
            .background(PointerMoves(spot: pointer) { model.hover(at: $0, scrolled: model.wheeled) })
            .onAppear { model.locate = { [pointer] in pointer.tell() } }
            .background { Follow(model: model, proxy: proxy, position: $position) }
            .onChange(of: model.query) { position.scrollTo(y: 0) }
            .onChange(of: model.filter) { position.scrollTo(y: 0) }
        }
    }
}

private struct GridCell: View {
    let item: Item, height: CGFloat

    var body: some View {
        Group {
            if case .emoji(let emoji) = item.icon {
                Text(emoji).font(.system(size: 34)).frame(height: height)  // aza: an emoji is a picture here
            } else {
                // An app: its icon with its name under it.
                VStack(spacing: 6) {
                    IconView(icon: item.icon, size: 56)
                    Text(item.title).type(.note).lineLimit(1).truncationMode(.tail)
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 4)
                .frame(height: height)
            }
        }
        .frame(maxWidth: .infinity)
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
            FileIcon(path: path).frame(width: size, height: size)
        case .symbol(let name):
            SettingsTile(symbol: name, color: .systemGray, size: size)
        case .tile(let name, let color):
            SettingsTile(symbol: name, color: color, size: size)
        case .layout(let part):
            WindowLayoutGlyph(part: part, size: size)
        case .emoji(let emoji):
            Text(emoji).font(.system(size: size * 0.82)).frame(width: size, height: size)  // aza: an emoji is a picture here
        case .image(let image):
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).frame(width: size, height: size)
        case .thumbnail(let url):
            FilePicture(url: url, size: .row).frame(width: size, height: size)
        case .color(let color):
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(Color(nsColor: color))  // aza: an app icon's shape, or a colour he copied
                .frame(width: size * 0.86, height: size * 0.86)
                .overlay(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).strokeBorder(.primary.opacity(0.15)))  // aza: an app icon's shape, or a colour he copied
                .frame(width: size, height: size)
        case .none:
            Color.clear.frame(width: size, height: size)
        }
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
            if let item, let note, !isFile {
                Divider().opacity(0.5)
                Text(note)
                    .type(.note)
                    .foregroundStyle(.primary.opacity(0.7))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.title)
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            }
        }
    }

    private var note: String? {
        switch preview {
        case .model: nil
        case .transcript(let entry): [item?.subtitle, entry.model.nonEmpty].compactMap(\.self).joined(separator: " · ")
        default: item?.subtitle.nonEmpty
        }
    }

    private var isFile: Bool {
        if case .file = preview { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        Group {
            switch preview {
            case .clip(let clip):
                LongText(text: ClipboardHistory.shared.fullText(clip) ?? "")
            case .text(let text):
                LongText(text: text)
            case nil:
                EmptyState(text: item == nil ? "" : "")
            case .image(let url):
                PicturePreview(url: url).padding(14)
            case .file(let url):
                FilePreview(url: url)
            case .color(let color, let values):
                VStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: Corner.medium, style: .continuous).fill(Color(nsColor: color))  // aza: a colour he copied
                        .frame(width: 140, height: 140)
                        .overlay(RoundedRectangle(cornerRadius: Corner.medium, style: .continuous).strokeBorder(.primary.opacity(0.15)))
                    ForEach(values, id: \.self) { Text($0).font(.system(size: 13, design: .monospaced)).textSelection(.enabled) }  // aza: a colour's values line up
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .definition(let entry):
                DefinitionView(page: entry)
            case .moment(let frame, let words):
                MomentPreview(frame: frame, words: words)
            case .transcript(let entry):
                LongText(text: entry.text)
            case .model(let model):
                ModelPreview(model: model)
            }
        }
    }
}

private struct LongText: View {
    let text: String

    var body: some View {
        ScrollView {
            // A screenful and more: drawing all of a very long text would hold up the launcher.
            Text(text.count > 6000 ? text.prefix(6000) + "…" : text)
                .font(.system(size: 12.5, design: text.looksLikeCode ? .monospaced : .default))  // aza: code he copied
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
        }
        .scrollIndicators(.never)
    }
}

private struct PicturePreview: View {
    let url: URL

    var body: some View {
        // Moved or deleted since it was copied.
        if FileManager.default.fileExists(atPath: url.path) {
            FilePicture(url: url, size: .preview).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "photo.badge.exclamationmark").font(.system(size: 30)).foregroundStyle(.primary.opacity(0.55))  // aza: a picture that is gone
                Text("File not found").type(.note).foregroundStyle(.primary.opacity(0.7))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct FilePreview: View {
    let url: URL

    var body: some View {
        VStack(spacing: 12) {
            FilePicture(url: url, size: .preview).frame(width: 220, height: 200)
            Text(url.lastPathComponent).type(.strong).lineLimit(2).multilineTextAlignment(.center)
            Text(url.deletingLastPathComponent().path.abbreviatingTilde).type(.note).foregroundStyle(.primary.opacity(0.7))
                .lineLimit(2).multilineTextAlignment(.center).truncationMode(.middle)
            if let details = details {
                Text(details).type(.note).foregroundStyle(.primary.opacity(0.55))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var details: String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]) else { return nil }
        var parts: [String] = []
        if values.isDirectory != true, let size = values.fileSize { parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) }
        if let date = values.contentModificationDate { parts.append("Modified " + date.formatted(.relative(presentation: .named))) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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
        let tint = Color(nsColor: color)  // aza: a colour he copied
        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)  // aza: an app icon's shape, or a colour he copied
            .fill(LinearGradient(colors: [tint.mix(with: .white, by: 0.18), tint], startPoint: .top, endPoint: .bottom))
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.48, weight: .semibold)).foregroundStyle(.white))  // aza: drawn like an app's icon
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
        let tint = Color(nsColor: .systemBlue)  // aza: drawn like an app's icon
        let width = size * 0.6, height = size * 0.44
        RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)  // aza: an app icon's shape, or a colour he copied
            .fill(LinearGradient(colors: [tint.mix(with: .white, by: 0.18), tint], startPoint: .top, endPoint: .bottom))
            .overlay {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(.white, lineWidth: 1.5)  // aza: drawn like an app's icon
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)  // aza: drawn like an app's icon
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
