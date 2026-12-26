import AppKit
import AzaSystem
import SwiftUI

/// What a row gives when it is dragged into another app.
enum Drag {
    case files([URL]), text(String)

    var writers: [NSPasteboardWriting] {
        switch self {
        case .files(let urls): urls.filter { FileManager.default.fileExists(atPath: $0.path) }.map { $0 as NSURL }
        case .text(let text): text.isEmpty ? [] : [text as NSString]
        }
    }
}

/// Rows dragged out of the launcher. It is seen through while one is on its way, so everything under it can take it, and
/// goes once that has.
final class DragOut: NSObject, NSDraggingSource {
    private weak var panel: NSPanel?
    private let model: LauncherModel
    private var down: (at: NSPoint, item: Item)?
    private(set) var isDragging = false

    init(panel: NSPanel, model: LauncherModel) { self.panel = panel; self.model = model }

    /// Watches the presses of the launcher's window; true if one has become a drag and goes no further.
    func heard(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            down = model.pressed().flatMap { $0.drag == nil ? nil : (event.locationInWindow, $0) }
        case .leftMouseUp: down = nil
        case .leftMouseDragged:
            guard let down, hypot(event.locationInWindow.x - down.at.x, event.locationInWindow.y - down.at.y) > 4 else { return isDragging }
            self.down = nil
            return begin(down.item, event)
        default: break
        }
        return false
    }

    private func begin(_ item: Item, _ event: NSEvent) -> Bool {
        guard let view = panel?.contentView, let writers = item.drag?.writers, !writers.isEmpty else { return false }
        let picture = ImageRenderer(content: HStack(spacing: 8) {
            IconView(icon: item.icon, size: 28)
            Text(writers.count > 1 ? "\(writers.count) items" : item.title).type(.body).lineLimit(1)
        }.padding(.horizontal, 10).frame(height: 44).frame(maxWidth: 256).fixedSize(horizontal: true, vertical: false)
            .background(Color.raised, in: .rect(cornerRadius: Corner.medium, style: .continuous)))
        picture.scale = panel?.backingScaleFactor ?? 2
        let image = picture.nsImage ?? NSImage(), at = view.convert(event.locationInWindow, from: nil)
        let items = writers.map { writer in
            let one = NSDraggingItem(pasteboardWriter: writer)
            one.setDraggingFrame(NSRect(x: at.x - 24, y: at.y - image.size.height / 2, width: image.size.width, height: image.size.height), contents: image)
            return one
        }
        isDragging = true
        view.beginDraggingSession(with: items, event: event, source: self)
        return true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { context == .outsideApplication ? [.copy, .generic, .link] : [] }

    func draggingSession(_ session: NSDraggingSession, movedTo point: NSPoint) {
        guard let panel, isDragging, panel.alphaValue > 0 else { return }
        // Off its own row it is on its way out.
        panel.alphaValue = 0; panel.ignoresMouseEvents = true
    }

    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        isDragging = false
        if !operation.isEmpty { Launcher.shared.close() }
        panel?.alphaValue = 1; panel?.ignoresMouseEvents = false
    }
}
