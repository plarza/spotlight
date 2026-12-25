import AppKit
import SwiftUI

/// A floating panel that shows above everything without taking the keyboard
/// or activating Spotlight.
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

/// Tells a view where the pointer moved over it (from its top left), and nothing else: clicks and scrolls go through.
/// Once a frame at most, however fast the mouse reports, and always for where it came to rest.
struct PointerMoves: NSViewRepresentable {
    let moved: (CGPoint) -> Void

    func makeNSView(context: Context) -> Tracker { Tracker() }

    func updateNSView(_ view: Tracker, context: Context) { view.moved = moved }

    final class Tracker: NSView {
        var moved: (CGPoint) -> Void = { _ in }
        private var last = 0.0
        private var due = false
        override var isFlipped: Bool { true }

        override func updateTrackingAreas() {
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }

        override func mouseMoved(with event: NSEvent) {
            guard !due else { return }
            let wait = last + 1.0 / 128 - event.timestamp
            guard wait > 0 else { return tell() }
            due = true
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                self?.tell()
            }
        }

        private func tell() {
            due = false
            last = ProcessInfo.processInfo.systemUptime
            guard let window, window.isVisible else { return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(point) { moved(point) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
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

/// A window preview with a label under it and a ✕ that shows on hover.
struct Card: View {
    static let width: CGFloat = 208
    static let previewHeight: CGFloat = 130
    static func size(_ scale: CGFloat) -> CGSize { CGSize(width: (width * scale).rounded(), height: (previewHeight * scale).rounded() + 34) }
    static let spacing: CGFloat = 12

    let image: CGImage?
    let icon: NSImage?
    let title: String
    let isSelected: Bool
    var scale: CGFloat = 1
    let onHover: (Bool) -> Void
    let onClick: () -> Void
    let onClose: () -> Void

    @State private var hovered = false
    private var size: CGSize { Self.size(scale) }

    var body: some View {
        VStack(spacing: 8) {
            preview
                .frame(width: size.width - 16, height: size.height - 34 - 16)
            HStack(spacing: 6) {
                if let icon {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                }
                // One weight and colour whether selected or not, so the title
                // never reflows or cuts off differently as the selection moves.
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: 18)
        }
        .padding(8)
        .frame(width: size.width, height: size.height)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            shape.fill(.primary.opacity(isSelected ? 0.16 : hovered ? 0.07 : 0))
                .overlay(shape.strokeBorder(.primary.opacity(isSelected ? 0.22 : 0), lineWidth: 1))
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

nonisolated extension CGImage {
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

/// Window titles as worth showing: without the app's own name and what
/// follows it ("… - YouTube - Helium – aiden" is "… - YouTube"), and
/// without browser status words ("Audio playing").
enum WindowTitles {
    private static let separator = /\s+[-–—|·]\s+/
    private static let noise: Set<String> = ["audio playing", "audio muted", "camera recording", "microphone recording",
                                             "camera and microphone recording", "sharing this tab", "network error"]

    static func display(_ title: String, app: String?) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        guard let app, !app.isEmpty else { return trimmed }
        guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare(app) != .orderedSame else { return app }
        // The pieces between separators, with where each starts.
        var pieces: [(Range<String.Index>, String)] = []
        var start = trimmed.startIndex
        for match in trimmed.matches(of: separator) {
            pieces.append((start..<match.range.lowerBound, String(trimmed[start..<match.range.lowerBound])))
            start = match.range.upperBound
        }
        pieces.append((start..<trimmed.endIndex, String(trimmed[start...])))
        guard pieces.count > 1 else { return trimmed }
        let appName = app.lowercased()
        // Cut at the app's name, when it is not the first piece.
        var end = trimmed.endIndex
        if let index = pieces.indices.dropFirst().first(where: { pieces[$0].1.lowercased() == appName
            || pieces[$0].1.lowercased().hasPrefix(appName + " ") }) {
            end = pieces[index - 1].0.upperBound
        }
        var kept = pieces.filter { $0.0.upperBound <= end && !noise.contains($0.1.lowercased()) }
        if kept.isEmpty { kept = [pieces[0]] }
        // Put back the original separators between what is kept.
        var result = String(trimmed[kept[0].0])
        for (previous, piece) in zip(kept, kept.dropFirst()) {
            result += String(trimmed[previous.0.upperBound..<piece.0.lowerBound]) + piece.1
        }
        return result.isEmpty ? app : result
    }
}
