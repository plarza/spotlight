import AppKit
import ImageIO
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// File and app icons, drawn ahead and kept: the first row to show one never waits for it.
nonisolated enum Icons {
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 2048
        return cache
    }()

    static func icon(for path: String) -> NSImage {
        let kind = (path as NSString).pathExtension.lowercased()
        // A file looks like others of its kind, unless it was given an icon. Asking for each file's own takes a
        // millisecond or more, for the same picture.
        let plain = !kind.isEmpty && kind != "app" && !hasOwn(path) && !isFolder(path)
        return image(plain ? "." + kind : path) { plain ? NSWorkspace.shared.icon(for: UTType(filenameExtension: kind) ?? .data) : NSWorkspace.shared.icon(forFile: path) }
    }

    /// Draws these off the main thread, for when they are wanted.
    static func warm(_ paths: [String]) {
        Task.detached(priority: .utility) { for path in paths { _ = icon(for: path) } }
    }

    private static func image(_ key: String, _ make: () -> NSImage) -> NSImage {
        if let cached = cache.object(forKey: key as NSString) { return cached }
        let icon = make(), size = NSSize(width: 64, height: 64)
        // Drawn now, at twice the size: left as it is, it would be drawn on the main thread when first shown.
        guard let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return icon }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        icon.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
        NSGraphicsContext.restoreGraphicsState()
        let drawn = context.makeImage().map { NSImage(cgImage: $0, size: size) } ?? icon
        cache.setObject(drawn, forKey: key as NSString)
        return drawn
    }

    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    /// Whether the file has an icon of its own: a bit Finder keeps with it.
    private static func hasOwn(_ path: String) -> Bool {
        var info = [UInt8](repeating: 0, count: 32)
        return getxattr(path, "com.apple.FinderInfo", &info, 32, 0, 0) >= 10 && info[8] & 0x04 != 0
    }
}

/// Pictures of files, made off the main thread and kept: small ones for rows, larger ones for the preview.
nonisolated enum Pictures {
    enum Size: Int { case row = 64, preview = 800 }

    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 512
        cache.totalCostLimit = 64 << 20
        return cache
    }()

    private static func key(_ url: URL, _ size: Size) -> NSString { "\(size.rawValue) \(url.path)" as NSString }

    /// The picture if it is there: also a smaller one, which is better than nothing for a frame.
    static func ready(_ url: URL, _ size: Size) -> NSImage? {
        cache.object(forKey: key(url, size)) ?? (size == .preview ? cache.object(forKey: key(url, .row)) : nil)
    }

    @concurrent static func make(_ url: URL, _ size: Size) async -> NSImage? {
        if let known = cache.object(forKey: key(url, size)) { return known }
        var image: CGImage?
        if ClipboardHistory.isPicture(url.path), let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            // A picture itself, read no larger than it is shown: a few milliseconds, where Quick Look takes a hundred.
            image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                    kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: size.rawValue] as CFDictionary)
        }
        if image == nil {
            let side = CGFloat(size.rawValue) / 2
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 2, representationTypes: .thumbnail)
            image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage
        }
        guard let image else { return nil }
        let made = NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
        cache.setObject(made, forKey: key(url, size), cost: image.width * image.height * 4)
        return made
    }

    /// Those next to the one chosen, so moving on finds them there.
    static func warm(_ urls: [URL]) { Task.detached(priority: .userInitiated) { for url in urls { _ = await make(url, .preview) } } }
}

/// A picture of a file, or its icon until and unless there is one.
struct FilePicture: View {
    let url: URL
    let size: Pictures.Size
    /// What it was made for: a row is used again for another file, whose picture this isn't.
    @State private var made: (url: URL, image: NSImage)?

    var body: some View {
        let image = made.flatMap { $0.url == url ? $0.image : nil } ?? Pictures.ready(url, size)
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: size == .row ? 4 : 8, style: .continuous))
            } else {
                Image(nsImage: Icons.icon(for: url.path)).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: size == .row ? nil : 128)
            }
        }
        .task(id: url) { if let image = await Pictures.make(url, size) { made = (url, image) } }
    }
}
