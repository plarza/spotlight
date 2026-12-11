import AppKit
import Private
import Vision
import libavif

/// Taking things off the screen: an area as a picture (saved as AVIF in the
/// macOS screenshot folder and put on the clipboard), the text in an area
/// (recognised on the Mac and put on the clipboard), or a color.
///
/// The screen is captured the moment the shortcut is pressed and the area is
/// drawn over that still picture, so what is taken is exactly what was on
/// screen, hover states and all.
final class Capture {
    static let shared = Capture()

    enum Mode { case screenshot, text }

    static let commands: [Command] = [
        Command(id: "capture.screenshot", title: "Screenshot Area", group: "Capture", symbol: "camera.viewfinder",
                keywords: ["screen", "capture", "snap", "grab", "avif", "picture"],
                defaultShortcut: Shortcut(key: 1, [.command, .shift]), setting: Pref.screenshot,
                needsAccessibility: false, run: { shared.begin(.screenshot) }),
        Command(id: "capture.text", title: "Capture Text", group: "Capture", symbol: "text.viewfinder",
                keywords: ["ocr", "recognize", "read", "copy text", "scan", "extract"],
                defaultShortcut: Shortcut(key: 19, [.command, .shift]), setting: Pref.captureText,
                needsAccessibility: false, run: { shared.begin(.text) }),
        Command(id: "capture.color", title: "Pick Color", group: "Capture", symbol: "eyedropper",
                keywords: ["color picker", "eyedropper", "hex", "rgb", "colour"], setting: Pref.colorPicker,
                needsAccessibility: false, run: { ColorPicker.pick() }),
    ]

    private var overlays: [SelectionPanel] = []
    private var mode = Mode.screenshot

    // MARK: Selecting

    func begin(_ mode: Mode) {
        guard overlays.isEmpty else { return }
        guard Permissions.screenRecording else { return Permissions.shared.requestScreenRecording() }
        self.mode = mode
        // Reading text needs Vision's model in memory, which takes from a
        // moment to many seconds when macOS has let it go: loaded while the
        // area is being chosen, it is ready when the area is.
        if mode == .text { TextRecognizer.shared.warmUp() }
        let stills = captureDisplays()
        guard !stills.isEmpty else { return }
        // A background app has to ask before it may change the cursor.
        _ = CGSSetConnectionProperty(
            WindowServer.connection, WindowServer.connection, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        overlays = stills.map { screen, image in
            SelectionPanel(screen: screen, still: image, onFinish: { [weak self] in self?.finish($0) })
        }
        overlays.forEach { $0.orderFrontRegardless() }
        Overlay.isPresenting = true
        NSCursor.crosshair.set()
        Hotkeys.shared.set("capture.cancel", Shortcut(key: 53, []), overridesSystem: false) { [weak self] in self?.cancel() }
    }

    private func cancel() { finish(nil) }

    private func finish(_ image: CGImage?) {
        Hotkeys.shared.remove("capture.cancel")
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
        Overlay.isPresenting = false
        NSCursor.arrow.set()
        guard let image else { return }
        switch mode {
        case .screenshot: save(image)
        case .text: recognize(image)
        }
    }

    private func save(_ image: CGImage) {
        // Quality above 100 means lossless.
        let quality = Int(Pref.screenshotQuality.value)
        let url = Self.destination()
        Task {
            guard let data = await Self.write(image, lossless: quality > 100, quality: quality, to: url) else { return NSSound.beep() }
            // The file, for apps that take files, and the AVIF itself.
            let item = NSPasteboardItem()
            if data.saved { item.setString(url.absoluteString, forType: .fileURL) }
            item.setData(data.avif, forType: NSPasteboard.PasteboardType("public.avif"))
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([item])
            // A file that could not be written is not passed off as taken.
            if data.saved {
                NSSound(contentsOfFile: Self.shutterSound, byReference: true)?.play()
            } else {
                NSSound.beep()
            }
        }
    }

    @concurrent private nonisolated static func write(_ image: CGImage, lossless: Bool, quality: Int, to url: URL) async
        -> (avif: Data, saved: Bool)? {
        guard let data = AVIF.encode(image, lossless: lossless, quality: quality) else { return nil }
        return (data, (try? data.write(to: url, options: .atomic)) != nil)
    }

    /// Reads the text in the picture and puts it on the clipboard.
    private func recognize(_ image: CGImage) {
        // Said at once, so a slow read never looks like nothing happening.
        Toast.show("Reading text…", symbol: "text.viewfinder", duration: 60)
        Task {
            let text = await TextRecognizer.shared.text(in: image, fast: false)
            guard !text.isEmpty else { return Toast.show("No text found", symbol: "text.viewfinder") }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            let lines = text.split(separator: "\n").count
            Toast.show(lines == 1 ? "Copied “\(text.prefix(40))”" : "Copied \(lines) lines of text", symbol: "text.viewfinder")
        }
    }

    private static let shutterSound =
        "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"

    // MARK: Capturing

    /// A full-resolution still of every display. The window server hands
    /// back the screen as it is in a few milliseconds, in the display's own
    /// colors, which the AVIF keeps, with the display's profile.
    private func captureDisplays() -> [(NSScreen, CGImage)] {
        NSScreen.screens.compactMap { screen in
            SPWindowListCreateImage(screen.frame.flipped, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution])
                .map { (screen, $0) }
        }
    }

    // MARK: Saving

    /// The folder macOS saves its own screenshots to.
    static var folder: URL {
        // Read afresh: the folder may have been changed since Spotlight started.
        CFPreferencesAppSynchronize("com.apple.screencapture" as CFString)
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        guard let location = CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString)
                as? String, !location.isEmpty
        else { return desktop }
        let url = URL(fileURLWithPath: location.expandingTilde, isDirectory: true)
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue ? url : desktop
    }

    /// "Screenshot 2026-11-30 at 13.05.22", as macOS names its own.
    private static let stamp = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
        timeZone: .current, calendar: Calendar(identifier: .gregorian))

    private static func destination() -> URL {
        let name = "Screenshot \(Date().formatted(stamp))"
        var url = folder.appendingPathComponent("\(name).avif")
        var copy = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(name) \(copy).avif")
            copy += 1
        }
        return url
    }
}

/// Text in pictures, read on the Mac with Vision: one read at a time, so
/// Capture Text's warm-up, the read that follows it and clipboard pictures
/// all share one loading of the model.
actor TextRecognizer {
    static let shared = TextRecognizer()
    private var last: Task<String, Never>?

    /// Loads the model by reading a tiny blank picture, in the background.
    nonisolated func warmUp() {
        guard let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let blank = context.makeImage() else { return }
        Task { _ = await text(in: blank, fast: false) }
    }

    /// The languages to read in: the Mac's own, those Vision knows. Telling
    /// it spares loading a second model to guess the language.
    private static let languages: [Locale.Language] = {
        let known = RecognizeTextRequest().supportedRecognitionLanguages
        var chosen: [Locale.Language] = []
        for preferred in Locale.preferredLanguages.map(Locale.Language.init(identifier:)) {
            let same = known.filter { $0.languageCode == preferred.languageCode }
            if let match = same.first(where: { $0.region == preferred.region }) ?? same.first, !chosen.contains(match) { chosen.append(match) }
        }
        return chosen.isEmpty ? [Locale.Language(identifier: "en-US")] : chosen
    }()

    /// The text, line by line, top to bottom. `fast` trades accuracy for
    /// speed: used for clipboard pictures, read in the background.
    func text(in image: CGImage, fast: Bool) async -> String {
        let previous = last
        let read = Task {
            _ = await previous?.value
            var request = RecognizeTextRequest()
            request.recognitionLevel = fast ? .fast : .accurate
            request.usesLanguageCorrection = !fast
            request.recognitionLanguages = Self.languages
            let lines = (try? await request.perform(on: image)) ?? []
            return lines.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        }
        last = read
        return await read.value
    }
}

nonisolated enum AVIF {
    /// Encodes with libavif and libaom, compiled into the app, in full
    /// colour (4:4:4: no halving of colour that smears coloured text) and in
    /// the picture's own colours: a P3 screen stays P3. Quality runs 0–100;
    /// lossless keeps every pixel exactly.
    static func encode(_ image: CGImage, lossless: Bool, quality: Int) -> Data? {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let width = image.width, height = image.height, stride = width * 4
        var pixels = [UInt8](repeating: 0, count: stride * height)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: stride,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Screens are opaque: no alpha plane unless a pixel needs one.
        let opaque = !Swift.stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] != 255 }

        guard let picture = avifImageCreate(UInt32(width), UInt32(height), 8, AVIF_PIXEL_FORMAT_YUV444) else { return nil }
        defer { avifImageDestroy(picture) }
        picture.pointee.yuvRange = AVIF_RANGE_FULL
        // Lossless keeps RGB as it is; lossy turns it into luma and colour.
        picture.pointee.matrixCoefficients = lossless ? avifMatrixCoefficients(AVIF_MATRIX_COEFFICIENTS_IDENTITY)
            : avifMatrixCoefficients(AVIF_MATRIX_COEFFICIENTS_BT601)
        // The two spaces screens use are named in a few bytes; others carry their profile.
        if space.name == CGColorSpace.sRGB || space.name == CGColorSpace.displayP3 {
            picture.pointee.colorPrimaries = space.name == CGColorSpace.sRGB
                ? avifColorPrimaries(AVIF_COLOR_PRIMARIES_BT709) : avifColorPrimaries(AVIF_COLOR_PRIMARIES_SMPTE432)
            picture.pointee.transferCharacteristics = avifTransferCharacteristics(AVIF_TRANSFER_CHARACTERISTICS_SRGB)
        } else if let profile = space.copyICCData() as Data? {
            let set = profile.withUnsafeBytes { avifImageSetProfileICC(picture, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
            guard set == AVIF_RESULT_OK else { return nil }
        }

        var rgb = avifRGBImage()
        avifRGBImageSetDefaults(&rgb, picture)
        rgb.format = AVIF_RGB_FORMAT_RGBA
        rgb.depth = 8
        rgb.ignoreAlpha = opaque ? AVIF_TRUE : AVIF_FALSE
        rgb.alphaPremultiplied = AVIF_TRUE
        rgb.rowBytes = UInt32(stride)
        let converted = pixels.withUnsafeMutableBufferPointer { buffer in
            rgb.pixels = buffer.baseAddress
            return avifImageRGBToYUV(picture, &rgb)
        }
        guard converted == AVIF_RESULT_OK else { return nil }

        guard let encoder = avifEncoderCreate() else { return nil }
        defer { avifEncoderDestroy(encoder) }
        // Speed 6: a full 4K screen in under half a second, at a third of 9's size.
        encoder.pointee.speed = 6
        encoder.pointee.maxThreads = Int32(ProcessInfo.processInfo.activeProcessorCount)
        encoder.pointee.quality = lossless ? AVIF_QUALITY_LOSSLESS : Int32(min(max(quality, 0), 99))
        encoder.pointee.qualityAlpha = AVIF_QUALITY_LOSSLESS
        var output = avifRWData()
        defer { avifRWDataFree(&output) }
        guard avifEncoderWrite(encoder, picture, &output) == AVIF_RESULT_OK, let bytes = output.data else { return nil }
        return Data(bytes: bytes, count: output.size)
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
