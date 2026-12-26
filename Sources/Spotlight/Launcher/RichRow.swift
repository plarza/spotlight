import AzaSystem
import SwiftUI

/// A result with a row of its own design. A type is its data and its view, nothing else:
///
///     nonisolated struct Tide: RichRow {
///         let harbour: String, height: Double
///         var spoken: String { "\(harbour), \(height) metres" }
///         @MainActor var body: some View { … }
///     }
///
///     Item(id: "tide", title: "Tide", actions: […], rich: Tide(…))
///
/// The list does the rest as for any row: the highlight, the pointer, the keyboard, ⌘K, VoiceOver. The row is as tall
/// as its view wants to be at the list's width, worked out once for each value and kept.
nonisolated protocol RichRow: View, Hashable {
    /// What VoiceOver says, and `--query` prints.
    var spoken: String { get }
    /// The height, for a type whose rows are all the same: spares working it out as numbers change with each key.
    static var height: CGFloat? { get }
}

nonisolated extension RichRow { static var height: CGFloat? { nil } }

enum RichRows {
    /// What a row has between the paddings.
    static let width = LauncherView.width - 36
    private static var heights: [AnyHashable: CGFloat] = [:]
    /// One for all of them: making it takes longer than a frame.
    private static let ruler = NSHostingController(rootView: AnyView(EmptyView()))

    static func height(_ row: any RichRow) -> CGFloat {
        if let height = type(of: row).height { return height }
        let key = AnyHashable(row)
        if let known = heights[key] { return known }
        ruler.rootView = AnyView(AnyView(row).frame(width: width, alignment: .leading))
        let size = ruler.sizeThatFits(in: NSSize(width: width, height: 4096))
        if heights.count >= 256 { heights.removeAll() }
        heights[key] = size.height.rounded(.up)
        return heights[key]!
    }
}

/// A big answer: a calculation, a conversion, a time, a colour.
nonisolated struct Answer: RichRow {
    let value: String
    var detail = ""
    var label = ""
    /// The end of `value` that is its unit, set lighter than the number.
    var unit = ""
    /// Under the answer in place of what was asked: the rate, whose clock.
    var note = ""
    var icon = ""
    var color: NSColor?

    static let height: CGFloat? = 76
    var spoken: String { [value, note.isEmpty ? detail : note].filter { !$0.isEmpty }.joined(separator: ", ") }

    @MainActor private var written: AttributedString {
        var number = AttributedString(value.dropLast(unit.count)), unit = AttributedString(value.suffix(unit.count))
        number.font = .system(size: 28, weight: .semibold)
        unit.font = .system(size: 28)
        unit.foregroundColor = .primary.opacity(0.7)
        return number + unit
    }

    @MainActor var body: some View {
        let under = note.isEmpty ? detail.hasSuffix(" =") ? String(detail.dropLast(2)) : detail : note
        HStack(spacing: 12) {
            if let color {
                RoundedRectangle(cornerRadius: Corner.small, style: .continuous).fill(Color(nsColor: color)).frame(width: 32, height: 52)  // aza: the colour he asked for
                    .overlay(RoundedRectangle(cornerRadius: Corner.small, style: .continuous).strokeBorder(.primary.opacity(0.15)))
            } else {
                IconView(icon: .file(icon), size: 32)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(written).lineLimit(1).minimumScaleFactor(0.5)
                if !under.isEmpty { Text(under).type(.detail).monospacedDigit().foregroundStyle(.primary.opacity(0.7)).lineLimit(1) }
            }
        }
    }
}
