import SwiftUI

/// A file found by what it says: its name and folder, and the line, with what was typed in it standing out.
nonisolated struct FoundRow: RichRow {
    let path: String
    let line: String
    let typed: String

    static let height: CGFloat? = LauncherModel.rowHeight
    var spoken: String { "\(name), in \(folder), \(line)" }
    private var name: String { (path as NSString).lastPathComponent }
    private var folder: String { (path as NSString).deletingLastPathComponent.abbreviatingTilde }

    @MainActor var body: some View {
        HStack(spacing: 12) {
            IconView(icon: .file(path), size: 32)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(name).font(.system(size: 14.5)).lineLimit(1).truncationMode(.middle).layoutPriority(1)
                    Text(folder).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.7)).lineLimit(1).truncationMode(.head)
                }
                Text(marked).lineLimit(1)
            }
        }
    }

    @MainActor private var marked: AttributedString {
        var text = AttributedString(line)
        text.font = .system(size: 12)
        text.foregroundColor = .primary.opacity(0.7)
        if let range = text.range(of: typed, options: .caseInsensitive) {
            text[range].font = .system(size: 12, weight: .semibold)
            text[range].foregroundColor = .primary
        }
        return text
    }
}
