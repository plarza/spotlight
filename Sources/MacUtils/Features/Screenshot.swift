import AppKit
import Private
import libwebp

/// Area screenshot: drag out a rectangle, and it is saved as a WebP in the
/// macOS screenshot folder and put on the clipboard.
///
/// The screen is captured the moment the shortcut is pressed and the
/// rectangle is drawn over that still picture, so what is saved is exactly
/// what was on screen, hover states and all.
final class Screenshot: Feature {
    static let shared = Screenshot()
    let setting = Pref.screenshot
    let needsAccessibility = false

    private var overlays: [SelectionPanel] = []

    func start() { refresh() }

    func stop() {
        cancel()
        Hotkeys.shared.remove(Pref.screenshotShortcut)
    }

    func refresh() {
        Hotkeys.shared.set(Pref.screenshotShortcut, Pref.shortcut(Pref.screenshotShortcut)) { [weak self] in
            self?.begin()
        }
    }

    // MARK: Selecting

    func begin() {
        guard overlays.isEmpty else { return }
        guard Permissions.screenRecording else { return Permissions.shared.requestScreenRecording() }
        let stills = captureDisplays()
        guard !stills.isEmpty else { return }
        // A background app has to ask before it may change the cursor.
        _ = CGSSetConnectionProperty(
            WindowServer.connection, WindowServer.connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        overlays = stills.map { screen, image in
            SelectionPanel(screen: screen, still: image, onFinish: { [weak self] in self?.finish($0) })
        }
        overlays.forEach { $0.orderFrontRegardless() }
        NSCursor.crosshair.set()
        Hotkeys.shared.set("screenshot.cancel", Shortcut(key: 53, []), overridesSystem: false) { [weak self] in self?.cancel() }
    }

    private func cancel() { finish(nil) }

    private func finish(_ image: CGImage?) {
        Hotkeys.shared.remove("screenshot.cancel")
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
        NSCursor.arrow.set()
        guard let image else { return }
        let lossless = Pref.bool(Pref.screenshotLossless)
        let quality = Float(Pref.double(Pref.screenshotQuality))
        DispatchQueue.global(qos: .userInitiated).async {
            guard let data = WebP.encode(image, lossless: lossless, quality: quality) else {
                return DispatchQueue.main.async { NSSound.beep() }
            }
            let url = Self.destination()
            let saved = (try? data.write(to: url, options: .atomic)) != nil
            DispatchQueue.main.async {
                // The file, for apps that take files, and the WebP itself.
                let item = NSPasteboardItem()
                if saved { item.setString(url.absoluteString, forType: .fileURL) }
                item.setData(data, forType: NSPasteboard.PasteboardType("org.webmproject.webp"))
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects([item])
                // A file that could not be written is not passed off as taken.
                if saved {
                    NSSound(contentsOfFile: Self.shutterSound, byReference: true)?.play()
                } else {
                    NSSound.beep()
                }
            }
        }
    }

    private static let shutterSound =
        "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"

    // MARK: Capturing

    /// A full-resolution still of every display. The window server hands
    /// back the screen as it is in a few milliseconds, in the display's own
    /// colors; the WebP encoder converts them to sRGB.
    private func captureDisplays() -> [(NSScreen, CGImage)] {
        NSScreen.screens.compactMap { screen in
            MUWindowListCreateImage(screen.frame.flipped, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution])
                .map { (screen, $0) }
        }
    }

    // MARK: Saving

    /// The folder macOS saves its own screenshots to.
    static var folder: URL {
        // Read afresh: the folder may have been changed since MacUtils started.
        CFPreferencesAppSynchronize("com.apple.screencapture" as CFString)
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        guard let location = CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString)
                as? String, !location.isEmpty
        else { return desktop }
        let url = URL(fileURLWithPath: (location as NSString).expandingTildeInPath, isDirectory: true)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue ? url : desktop
    }

    private static func destination() -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let name = "Screenshot \(formatter.string(from: Date()))"
        var url = folder.appendingPathComponent("\(name).webp")
        var copy = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(copy).webp")
            copy += 1
        }
        return url
    }
}

enum WebP {
    /// Encodes with libwebp, which is compiled into the app.
    static func encode(_ image: CGImage, lossless: Bool, quality: Float) -> Data? {
        let width = image.width, height = image.height, stride = width * 4
        var pixels = [UInt8](repeating: 0, count: stride * height)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var output: UnsafeMutablePointer<UInt8>?
        let size = lossless
            ? WebPEncodeLosslessRGBA(pixels, Int32(width), Int32(height), Int32(stride), &output)
            : WebPEncodeRGBA(pixels, Int32(width), Int32(height), Int32(stride), quality, &output)
        guard let output, size > 0 else { return nil }
        defer { WebPFree(output) }
        return Data(bytes: output, count: size)
    }
}

/// One display's still picture, dimmed, with the selection drawn on top.
private final class SelectionPanel: NSPanel {
    init(screen: NSScreen, still: CGImage, onFinish: @escaping (CGImage?) -> Void) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        isOpaque = true
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = SelectionView(still: still, scale: screen.backingScaleFactor, onFinish: onFinish)
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { false }
}

/// The still, the dimming and the selection are layers, so dragging only
/// moves shapes on the GPU and never redraws the picture.
private final class SelectionView: NSView {
    private let still: CGImage
    private let onFinish: (CGImage?) -> Void
    private var anchor: NSPoint?
    private var selection: NSRect?

    private let dim = CAShapeLayer()
    private let border = CAShapeLayer()
    private let badge = CALayer()
    private let label = CATextLayer()

    init(still: CGImage, scale: CGFloat, onFinish: @escaping (CGImage?) -> Void) {
        self.still = still
        self.onFinish = onFinish
        super.init(frame: .zero)
        let root = CALayer()
        root.contents = still
        root.contentsGravity = .resize
        layer = root
        wantsLayer = true

        dim.fillColor = NSColor.black.withAlphaComponent(0.35).cgColor
        dim.fillRule = .evenOdd
        border.fillColor = nil
        border.strokeColor = NSColor.white.cgColor
        border.lineWidth = 1
        badge.backgroundColor = NSColor.black.withAlphaComponent(0.7).cgColor
        badge.isHidden = true
        label.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        label.fontSize = 11
        label.foregroundColor = NSColor.white.cgColor
        label.alignmentMode = .center
        for layer in [dim, border, badge, label] as [CALayer] {
            layer.contentsScale = scale
            layer.actions = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "hidden": NSNull(), "contents": NSNull()]
        }
        badge.addSublayer(label)
        [dim, border, badge].forEach(root.addSublayer)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        update()
    }

    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        selection = nil
        update()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        let point = convert(event.locationInWindow, from: nil)
        selection = NSRect(
            x: min(anchor.x, point.x), y: min(anchor.y, point.y),
            width: abs(point.x - anchor.x), height: abs(point.y - anchor.y)
        ).intersection(bounds)
        update()
    }

    override func mouseUp(with event: NSEvent) {
        // A click without a drag selects nothing: cancel.
        guard let selection, selection.width >= 3, selection.height >= 3 else { return onFinish(nil) }
        // The picture counts from the top, the view from the bottom.
        let scale = CGFloat(still.width) / bounds.width
        let pixels = CGRect(
            x: selection.minX * scale, y: (bounds.height - selection.maxY) * scale,
            width: selection.width * scale, height: selection.height * scale
        ).integral.intersection(CGRect(x: 0, y: 0, width: still.width, height: still.height))
        onFinish(still.cropping(to: pixels))
    }

    override func rightMouseDown(with event: NSEvent) { onFinish(nil) }

    /// Everything but the selection is dimmed; the selection has a hairline
    /// border and its size in pixels just below it.
    private func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        dim.frame = bounds
        border.frame = bounds
        let path = CGMutablePath()
        path.addRect(bounds)
        guard let selection, selection.width > 0, selection.height > 0 else {
            dim.path = path
            border.path = nil
            badge.isHidden = true
            return
        }
        path.addRect(selection)
        dim.path = path
        border.path = CGPath(rect: selection.insetBy(dx: -0.5, dy: -0.5), transform: nil)

        let scale = CGFloat(still.width) / bounds.width
        let text = "\(Int((selection.width * scale).rounded())) × \(Int((selection.height * scale).rounded()))"
        label.string = text
        let width = (text as NSString).size(withAttributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
        ]).width.rounded(.up) + 14
        let height: CGFloat = 20
        var frame = NSRect(x: selection.midX - width / 2, y: selection.minY - height - 8, width: width, height: height)
        // At the bottom of the screen it goes inside the selection.
        if frame.minY < bounds.minY + 4 { frame.origin.y = selection.minY + 8 }
        frame.origin.x = min(max(frame.minX, 4), bounds.maxX - width - 4)
        badge.frame = frame
        badge.cornerRadius = height / 2
        label.frame = CGRect(x: 0, y: 3, width: width, height: 14)
        badge.isHidden = false
    }
}
