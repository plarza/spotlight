import AppKit
import SwiftUI

/// A short confirmation near the bottom of the screen: "Copied #FF5733",
/// "Keeping awake for 2 hours". Gone by itself after a moment.
enum Toast {
    private static var panel: OverlayPanel?
    private static let model = ToastModel()
    private static var hide: DispatchWorkItem?

    /// - Parameter duration: how long it stays; the next toast replaces it
    ///   sooner.
    static func show(_ text: String, symbol: String? = nil, color: NSColor? = nil, duration: TimeInterval = 1.6) {
        model.text = text
        model.symbol = symbol
        model.color = color
        let panel = self.panel ?? OverlayPanel(level: .popUpMenu) { ToastView(model: model) }
        self.panel = panel
        let screen = NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]
        let size = CGSize(width: 440, height: 90)
        let frame = screen.visibleFrame
        panel.ignoresMouseEvents = true
        panel.show(NSRect(x: frame.midX - size.width / 2, y: frame.minY + 60, width: size.width, height: size.height))
        hide?.cancel()
        let work = DispatchWorkItem { panel.orderOut(nil) }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }
}

final class ToastModel: ObservableObject {
    @Published var text = ""
    @Published var symbol: String?
    @Published var color: NSColor?
}

private struct ToastView: View {
    @ObservedObject var model: ToastModel

    var body: some View {
        HStack(spacing: 10) {
            if let color = model.color {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: color))
                    .frame(width: 20, height: 20)
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(.white.opacity(0.3)))
            } else if let symbol = model.symbol {
                Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
            }
            Text(model.text).font(.system(size: 14, weight: .medium)).lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: Capsule())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
