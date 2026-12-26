import AppKit
import SwiftUI

/// What a row in the launcher shows as its picture.
enum ItemIcon {
    /// A file's or app's own icon.
    case file(String)
    case symbol(String)
    case emoji(String)
    case image(NSImage)
    case color(NSColor)
    /// A small picture of a file, made by Quick Look when shown.
    case thumbnail(URL)
    /// A symbol in a colour, on a faint wash of it.
    case tile(String, NSColor)
    /// A screen with the part a window command fills (unit coordinates).
    case layout(CGRect)
    case none
}

/// What happens after an action runs.
enum Outcome {
    /// The launcher closes.
    case close
    /// The launcher stays as it is.
    case stay
    /// The launcher stays and searches again (something changed).
    case refresh
    /// A screen opens on top.
    case push(Screen)
    /// The search text becomes this.
    case query(String)
}

struct LauncherAction {
    let title: String
    let symbol: String
    /// A key that runs it while its item is selected.
    var key: Shortcut?
    var isDestructive = false
    /// In place of the symbol, in a menu: an app's icon.
    var picture: NSImage?
    /// What is in it, for one that opens to the side in a menu. Asked for as the menu opens.
    var inside: (() -> [LauncherAction])?
    let perform: () -> Outcome

    init(_ title: String, symbol: String, key: Shortcut? = nil, destructive: Bool = false, perform: @escaping () -> Outcome) {
        self.title = title
        self.symbol = symbol
        self.key = key
        self.isDestructive = destructive
        self.perform = perform
    }
}

struct Item: Identifiable {
    /// Stable across searches and launches: the key for ranking, aliases
    /// and favorites.
    let id: String
    var title: String
    var subtitle: String = ""
    var icon: ItemIcon = .none
    /// The note on the right: "Application", a shortcut.
    var accessory: String = ""
    var actions: [LauncherAction]
    /// Counts toward what the launcher learns about your choices.
    var learns = true
    /// A title that is a text someone wrote is cut at its end; a name in the middle, where its ending still shows.
    var isProse = false
    /// How the row is drawn, if not as a plain one.
    var rich: (any RichRow)?
    /// A setting that is on or off, shown as a switch.
    var toggle: Bool?
    /// Extra text a preview pane shows.
    var preview: Preview?
    /// What it is in another app's hands, dragged there.
    var drag: Drag?

    var primary: LauncherAction? { actions.first }
    var height: CGFloat { rich.map(RichRows.height) ?? LauncherModel.rowHeight }
}

enum Preview {
    case text(String)
    /// A copied text, read when it is shown: a long one is in a file of its own.
    case clip(ClipboardHistory.Clip)
    case image(URL)
    case file(URL)
    case color(NSColor, [String])
    case definition(Definitions.Page)
    /// A window as it was: its picture's number, and the words looked for.
    case moment(Int64, String)
    case transcript(Transcripts.Entry)
    case model(SpeechModel)
}

struct ResultSection: Identifiable {
    var title: String?
    var items: [Item]
    var id: String { title ?? "" }
}

/// One level of the launcher: the root search, clipboard history, emoji, a
/// definition. Screens stack; Esc goes back one.
protocol Screen: AnyObject {
    var title: String { get }
    /// What the empty field says: the title, unless a screen says otherwise.
    var placeholder: String { get }
    var layout: ScreenLayout { get }
    /// The symbol at the start of the search field, as macOS's Spotlight shows its
    /// modes: a folder for files, a clipboard for clipboard history.
    var symbol: String { get }
    /// The chips under the search field that narrow the results; the first
    /// is "everything".
    var filters: [String] { get }
    /// The one it opens with, if not the first.
    var initialFilter: String? { get }
    /// A filter's picture, in a sidebar.
    func icon(of filter: String) -> ItemIcon
    /// Results right away, narrowed by one of `filters` (nil for all). What
    /// they read is observed: when it changes, the launcher searches again.
    func results(for query: String, filter: String?) -> [ResultSection]
    /// Fuller results for the same search, from work done off the main
    /// thread (files, definitions, clipboard text), or nil when there is
    /// nothing more. Cancelled once the search changes. `partly` shows what there is when the rest takes longer: its first row stays first.
    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]?
    /// Whether the first of `results` stays first whatever `later` finds, so Return can act on it at once.
    func isSettled(for query: String, _ results: [ResultSection]) -> Bool
    /// The text the search field starts with.
    var initialQuery: String { get }
    /// The entry selected when the screen opens (its id), if not the first:
    /// the current choice in a list of choices.
    var initialSelection: String? { get }
    /// What the search field is for: some screens use it to type a value.
    var isInput: Bool { get }
    /// Called when the screen leaves the stack.
    func dismissed()
}

extension Screen {
    var placeholder: String { title }
    var layout: ScreenLayout { .list }
    var symbol: String { "magnifyingglass" }
    var filters: [String] { [] }
    var initialFilter: String? { nil }
    func icon(of filter: String) -> ItemIcon { .none }
    func later(for query: String, filter: String?, partly: @escaping ([ResultSection]) -> Void) async -> [ResultSection]? { nil }
    func isSettled(for query: String, _ results: [ResultSection]) -> Bool { false }
    var initialQuery: String { "" }
    var initialSelection: String? { nil }
    var isInput: Bool { false }
    func dismissed() {}
}

enum ScreenLayout: Equatable {
    case list
    /// A list with a preview of the selection beside it.
    case split
    /// A form of its own under the field.
    case editor
    /// The filters down the left side, by name and picture, and a list beside them.
    case sidebar
    case grid(columns: Int)
    /// One long text: a definition.
    case document
}

extension Shortcut {
    /// Keys used inside the launcher.
    static func command(_ key: Int, _ extra: NSEvent.ModifierFlags = []) -> Shortcut {
        Shortcut(key: UInt16(key), extra.union(.command))
    }
}
