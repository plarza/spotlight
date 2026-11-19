import AppKit
import SwiftUI

/// A floating panel that shows above everything without taking the keyboard
/// or activating MacUtils.
final class OverlayPanel: NSPanel {
    init<Content: View>(level: NSWindow.Level = .statusBar, @ViewBuilder content: () -> Content) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let host = FirstClickHostingView(rootView: content())
        host.sizingOptions = []
        contentView = host
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ frame: NSRect) {
        setFrame(frame, display: true)
        orderFrontRegardless()
    }
}

/// Clicks land on the first press, though the panel is never the key window.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Reports the pointer entering and leaving, and clicks, in a window that is
/// not key. SwiftUI's own hover and tap handling need a key window.
struct PointerArea: NSViewRepresentable {
    var onHover: (Bool) -> Void = { _ in }
    var onClick: () -> Void = {}

    func makeNSView(context: Context) -> Tracker { Tracker() }

    func updateNSView(_ view: Tracker, context: Context) {
        view.onHover = onHover
        view.onClick = onClick
    }

    final class Tracker: NSView {
        var onHover: (Bool) -> Void = { _ in }
        var onClick: () -> Void = {}
        private var pressed = false

        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(
                rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseEntered(with event: NSEvent) { onHover(true) }
        override func mouseExited(with event: NSEvent) { onHover(false) }
        override func mouseDown(with event: NSEvent) { pressed = true }

        override func mouseUp(with event: NSEvent) {
            defer { pressed = false }
            if pressed, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
        }
    }
}

/// The glass slab the switcher and the Dock preview sit on.
struct GlassPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(Card.spacing)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            .padding(Grid.margin)
    }
}

/// A window preview with a label under it and a ✕ that shows on hover.
struct Card: View {
    static let width: CGFloat = 208
    static let previewHeight: CGFloat = 130
    static let height: CGFloat = previewHeight + 34
    static let spacing: CGFloat = 12

    let image: CGImage?
    let icon: NSImage?
    let title: String
    let isSelected: Bool
    let onHover: (Bool) -> Void
    let onClick: () -> Void
    let onClose: () -> Void

    @State private var hovered = false

    var body: some View {
        VStack(spacing: 8) {
            preview
                .frame(width: Card.width - 16, height: Card.previewHeight - 16)
            HStack(spacing: 6) {
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? AnyShapeStyle(Color.black) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(height: 18)
        }
        .padding(8)
        .frame(width: Card.width, height: Card.height)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            // A near-solid light slab, with dark text on it: it has to stand
            // out at a glance across a grid of windows.
            shape.fill(.white.opacity(isSelected ? 0.9 : hovered ? 0.12 : 0))
        }
        .overlay {
            PointerArea(onHover: { inside in hovered = inside; onHover(inside) }, onClick: onClick)
        }
        .overlay(alignment: .topLeading) {
            if hovered || isSelected { CloseButton(action: onClose).padding(4) }
        }
        .animation(.easeOut(duration: 0.12), value: isSelected)
        .animation(.easeOut(duration: 0.12), value: hovered)
    }

    @ViewBuilder private var preview: some View {
        if let image {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.25), radius: 5, y: 2)
        } else if let icon {
            // No window to show, or no Screen Recording permission.
            Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit).padding(18)
        }
    }
}

/// The round ✕ macOS puts on things it lets you dismiss.
struct CloseButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Image(systemName: "xmark")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.primary.opacity(hovered ? 1 : 0.75))
            .frame(width: 22, height: 22)
            .glassEffect(.regular.interactive(), in: Circle())
            .scaleEffect(hovered ? 1.1 : 1)
            .overlay { PointerArea(onHover: { hovered = $0 }, onClick: action) }
            .animation(.easeOut(duration: 0.1), value: hovered)
    }
}

extension CGImage {
    /// A copy no larger than `edge` on its longer side, so a panel full of
    /// previews does not hold full-resolution window images.
    func fitted(to edge: Int) -> CGImage {
        let longest = max(width, height)
        guard longest > edge else { return self }
        let scale = Double(edge) / Double(longest)
        let size = (width: max(1, Int(Double(width) * scale)), height: max(1, Int(Double(height) * scale)))
        guard let context = CGContext(
            data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return self }
        context.interpolationQuality = .medium
        context.draw(self, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return context.makeImage() ?? self
    }
}
