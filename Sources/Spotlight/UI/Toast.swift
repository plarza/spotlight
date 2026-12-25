import AppKit
import AzaSystem
import SwiftUI

/// A short note at the bottom of the screen, for what the launcher did as it closed: AzaUI's passing message, for an app
/// that has no window then to show it in.
enum Toast {
    private static var panel: OverlayPanel?
    private static let model = ToastModel()
    private static var leaving: Task<Void, Never>?

    /// - Parameter duration: how long it stays; the next one takes its place sooner.
    static func show(_ text: String, symbol: String? = nil, color: NSColor? = nil, duration: TimeInterval = 2) {
        let panel = self.panel ?? OverlayPanel(level: .popUpMenu) { ToastView(model: model) }
        self.panel = panel
        let frame = (NSScreen.containing(NSEvent.mouseLocation) ?? NSScreen.screens[0]).visibleFrame, size = CGSize(width: 512, height: 128)
        panel.ignoresMouseEvents = true
        panel.show(NSRect(x: frame.midX - size.width / 2, y: frame.minY, width: size.width, height: size.height))
        move(.move) { model.message = .init(text: text, symbol: symbol, color: color) }
        AccessibilityNotification.Announcement(text).post()
        leaving?.cancel()
        leaving = Task {
            guard (try? await Task.sleep(for: .seconds(duration))) != nil else { return }
            move(.move) { model.message = nil } then: { if model.message == nil { panel.orderOut(nil) } }
        }
    }
}

@Observable final class ToastModel {
    struct Message { let text: String, symbol: String?, color: NSColor? }
    var message: Message?
}

private struct ToastView: View {
    var model: ToastModel

    var body: some View {
        VStack {
            Spacer(minLength: 0)
            if let message = model.message {
                HStack(spacing: 12) {
                    if let color = message.color {
                        Circle().fill(Color(nsColor: color)).strokeBorder(Color.line).frame(width: 20, height: 20)  // aza: the colour he picked
                    } else if let symbol = message.symbol {
                        Image(systemName: symbol).font(.system(.body, weight: .medium)).accessibilityHidden(true)
                    }
                    Text(message.text).type(.detail).lineLimit(2)
                }
                .foregroundStyle(Color.ink).padding(.horizontal, 20).frame(minHeight: 48)
                .background(Color.raised.opacity(0.875), in: .capsule).glassEffect(.regular, in: .capsule)
                .padding(.bottom, Space.x32)
                .transition(.from(.bottom))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
