import AppKit
import AzaSystem
import ImageIO
import QuickLookThumbnailing
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

/// File and app icons, drawn once and kept, in memory and on the disk. macOS takes some 25 ms to draw an app's icon, so
/// a screen of apps would hold everything up for a second: here that happens once, away from the main thread, as an app is
/// installed or updated. Apps' icons stay in memory, where macOS can't clear them away under a grid of them.
nonisolated enum Icons {
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 2048
        return cache
    }()

    /// Apps and System Settings' panes, by path, with what they were drawn from.
    private static let apps = Mutex<[String: (state: String, image: NSImage)]>([:])

    /// How icons look now: macOS draws them differently in dark mode, and tinted or clear if that is chosen.
    private static let look = Mutex(current)
    private static var current: String {
        let all = UserDefaults.standard
        return (all.string(forKey: "AppleInterfaceStyle") ?? "Light") + "-" + (all.string(forKey: "AppleIconAppearanceTheme") ?? "Regular")
    }

    /// When icons look different: they are drawn again, each shown as it was until then.
    static func refresh() {
        let now = current
        guard look.withLock({ look in defer { look = now }; return look != now }) else { return }
        cache.removeAllObjects()
        let known = apps.withLock { Array($0.keys) }
        Task.detached(priority: .userInitiated) { await prepare(known) }
    }

    /// The icon if it has been drawn.
    static func ready(_ path: String) -> NSImage? {
        apps.withLock { $0[path]?.image } ?? cache.object(forKey: key(path).name as NSString)
    }

    @concurrent static func make(_ path: String) async -> NSImage { draw(path) }

    /// Draws these, new or changed since they were drawn, before anything shows them; done once all are there.
    @concurrent static func prepare(_ paths: [String]) async {
        await withTaskGroup { group in
            for lane in 0..<4 {
                group.addTask {
                    for n in stride(from: lane, to: paths.count, by: 4) {
                        let path = paths[n], state = state(path)
                        if apps.withLock({ $0[path]?.state == state }) { continue }
                        cache.removeObject(forKey: path as NSString)
                        let image = draw(path)
                        apps.withLock { $0[path] = (state, image) }
                    }
                }
            }
        }
    }

    /// What an icon was drawn from: the app as it was last changed, and the look then.
    private static func state(_ path: String) -> String {
        var info = stat(), plist = stat()
        stat(path, &info)
        // An update may leave the app's folder as it was and change what is in it.
        stat(path + "/Contents/Info.plist", &plist)
        return "\(info.st_mtimespec.tv_sec) \(info.st_ino) \(plist.st_mtimespec.tv_sec) \(look.withLock { $0 })"
    }

    /// What the icon is kept under. A file looks like others of its kind, unless it was given an icon of its own.
    private static func key(_ path: String) -> (name: String, kind: String?) {
        let kind = (path as NSString).pathExtension.lowercased()
        let plain = !kind.isEmpty && kind != "app" && kind != "appex" && !hasOwn(path) && !isFolder(path)
        return plain ? ("." + kind, kind) : (path, nil)
    }

    private static func draw(_ path: String) -> NSImage {
        let (name, kind) = key(path), size = NSSize(width: 64, height: 64)
        if let cached = cache.object(forKey: name as NSString) { return cached }
        let look = look.withLock { $0 }
        // Kept by what it is and what it was drawn from: an update may bring another icon.
        let folder = Store.folder("Icons"), id = String(Checksum.of(Data("\(name) \(look)".utf8)), radix: 16) + String(name.utf8.count) + "-"
        let file = folder.appendingPathComponent(id + String(Checksum.of(Data((kind == nil ? state(path) : "").utf8)), radix: 16) + ".png")
        if let source = CGImageSourceCreateWithURL(file as CFURL, nil),
           let kept = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            let image = NSImage(cgImage: kept, size: size)
            cache.setObject(image, forKey: name as NSString)
            return image
        }
        let icon = kind.map { NSWorkspace.shared.icon(for: UTType(filenameExtension: $0) ?? .data) } ?? NSWorkspace.shared.icon(forFile: path)
        guard let context = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return icon }
        (NSAppearance(named: look.hasPrefix("Dark") ? .darkAqua : .aqua) ?? .currentDrawing()).performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            icon.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
            NSGraphicsContext.restoreGraphicsState()
        }
        guard let drawn = context.makeImage() else { return icon }
        let image = NSImage(cgImage: drawn, size: size)
        cache.setObject(image, forKey: name as NSString)
        if let out = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(out, drawn, nil)
            CGImageDestinationFinalize(out)
        }
        // The one from before the update goes.
        for old in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where old.hasPrefix(id) && old != file.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
        }
        return image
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

/// An app's or a file's icon. One never drawn before is drawn away from the main thread and shows when it is there.
struct FileIcon: View {
    let path: String
    @State private var made: (path: String, image: NSImage)?

    var body: some View {
        let image = Icons.ready(path) ?? made.flatMap { $0.path == path ? $0.image : nil }
        Group { if let image { Image(nsImage: image).resizable() } else { Color.clear } }
            .task(id: path) { if image == nil { made = (path, await Icons.make(path)) } }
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
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: size == .row ? Space.x4 : Corner.small, style: .continuous))  // aza: a small picture has half the corner
            } else {
                FileIcon(path: url.path).aspectRatio(contentMode: .fit).frame(maxWidth: size == .row ? nil : 128)
            }
        }
        .task(id: url) { if let image = await Pictures.make(url, size) { made = (url, image) } }
    }
}
