import AppKit
import SwiftUI

/// How things move, in one place. AzaUI's motion takes its place.
enum Motion {
    static let move = Animation.smooth(duration: 0.25)
}

/// Where window cards go: rows of `columns`, each row centred, all of one size. The cards are one flat list, each known
/// by its window, so when one goes the others move to where they belong, also from row to row.
struct CardGrid: Layout {
    var columns: Int
    var scale: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        Self.size(subviews.count, columns: columns, scale: scale)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let card = Card.size(scale), step = CGSize(width: card.width + Card.spacing, height: card.height + Card.spacing)
        for (index, view) in subviews.enumerated() {
            let row = index / columns, inRow = min(columns, subviews.count - row * columns)
            let start = bounds.midX - (CGFloat(inRow) * step.width - Card.spacing) / 2
            view.place(at: CGPoint(x: start + CGFloat(index % columns) * step.width, y: bounds.minY + CGFloat(row) * step.height), proposal: ProposedViewSize(card))
        }
    }

    static func size(_ count: Int, columns: Int, scale: CGFloat) -> CGSize {
        guard count > 0 else { return .zero }
        let card = Card.size(scale), rows = (count + columns - 1) / columns
        return CGSize(width: CGFloat(min(count, columns)) * (card.width + Card.spacing) - Card.spacing, height: CGFloat(rows) * (card.height + Card.spacing) - Card.spacing)
    }

    /// The largest cards that all fit in `room`: full size while they do, else smaller, so none is ever cut off or out
    /// of reach. `most` columns, at most.
    static func fit(_ count: Int, in room: CGSize, most: Int = .max) -> CardGrid {
        var scale: CGFloat = 1
        while true {
            let card = Card.size(scale)
            let columns = max(1, min(count, most, Int((room.width + Card.spacing) / (card.width + Card.spacing))))
            if scale <= 0.375 || size(count, columns: columns, scale: scale).height <= room.height { return CardGrid(columns: columns, scale: scale) }
            scale -= 0.0625
        }
    }
}

/// A glass slab of cards somewhere on a screen-sized clear window: the slab moves and changes size inside it, which a
/// window can't do smoothly. The clear part lets clicks through.
@Observable final class CardStage {
    struct Entry: Identifiable {
        let id: Int
        let window: AppWindow?
        let icon: NSImage?
        let title: String
    }

    private(set) var entries: [Entry] = []
    private(set) var grid = CardGrid(columns: 1, scale: 1)
    /// The slab, from the window's top left.
    private(set) var slab = CGRect.zero
    /// The card chosen; nil where none is.
    var selected: Int?
    let previews = LivePreviews()

    @ObservationIgnored var onPick: (Int) -> Void = { _ in }
    @ObservationIgnored var onClose: (Int) -> Void = { _ in }
    @ObservationIgnored var onHover: (Int) -> Void = { _ in }

    static func slabSize(_ count: Int, _ grid: CardGrid) -> CGSize {
        let cards = CardGrid.size(count, columns: grid.columns, scale: grid.scale)
        return CGSize(width: cards.width + 2 * Card.spacing, height: cards.height + 2 * Card.spacing)
    }

    /// `moving`: it is on screen, so what changes moves there.
    func set(_ entries: [Entry], grid: CardGrid, slab: CGRect, moving: Bool) {
        withAnimation(moving && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? Motion.move : nil) {
            (self.entries, self.grid, self.slab) = (entries, grid, slab)
        }
        let windows = entries.compactMap { $0.window?.id }
        if !moving || windows != previews.windows { previews.start(windows) }
    }
}

struct CardStageView: View {
    var stage: CardStage
    private struct Place: Hashable { let id: Int, row: Int }

    var body: some View {
        stage.grid {
            // The cards themselves, never their places: a card on its way out must not look up what is no longer there.
            // One that goes to another row fades there: flying, it would cross the others.
            ForEach(Array(stage.entries.enumerated()), id: \.element.id) { index, entry in
                StageCard(stage: stage, entry: entry).id(Place(id: entry.id, row: index / max(1, stage.grid.columns))).transition(.opacity)
            }
        }
        .padding(Card.spacing)
        .frame(width: stage.slab.width, height: stage.slab.height, alignment: .top)
        // Cards that came with the slab still growing stay inside it.
        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .position(x: stage.slab.midX, y: stage.slab.midY)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Reads whether it is chosen and its own picture itself, so moving the selection or a new picture redraws this card.
private struct StageCard: View {
    var stage: CardStage
    let entry: CardStage.Entry

    var body: some View {
        Card(image: entry.window.flatMap { stage.previews.images[$0.id] }, icon: entry.icon, title: entry.title, isSelected: stage.selected == entry.id,
             scale: stage.grid.scale, onHover: { if $0 { stage.onHover(entry.id) } }, onClick: { stage.onPick(entry.id) }, onClose: { stage.onClose(entry.id) })
    }
}
