import AppKit

/// Rewind without a screen: pages of invented text, typed into, scrolled and turned, as pictures of windows.
enum RewindCheck {
    private static let subjects = ["harbour ferry timetable", "quarterly budget for the garden", "recipe for lemon tart", "lease agreement for the flat", "notes on compiler design", "choir rehearsal schedule", "bicycle repair manual", "museum opening hours"]
    private static let words = "river stone window paper copper lantern meadow signal orchard bridge winter number letter village engine morning velvet harbour ticket shadow market circle pepper station candle ribbon thunder basket".split(separator: " ").map(String.init)

    private static func page(_ title: String, _ lines: [String]) -> CGImage {
        let size = NSSize(width: 1200, height: 800), context = CGContext(data: nil, width: 2400, height: 1600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill(); NSRect(origin: .zero, size: size).fill()
        NSColor(white: 0.93, alpha: 1).setFill(); NSRect(x: 0, y: 760, width: 1200, height: 40).fill()
        (title as NSString).draw(at: NSPoint(x: 90, y: 770), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 14), .foregroundColor: NSColor.black])  // aza: an invented window
        for (n, line) in lines.enumerated() { (line as NSString).draw(at: NSPoint(x: 90, y: 720 - n * 24), withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black]) }  // aza: an invented window
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    static func run(_ looks: Int) {
        Pref.rewind.value = true
        CLI.wait { await Rewind.shared.forgetAll() }
        var seed: UInt64 = 7, time = Date.now.addingTimeInterval(-86400 * 3)
        func next(_ n: Int) -> Int { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Int(seed % UInt64(n)) }
        func line() -> String { (0..<(6 + next(8))).map { _ in words[next(words.count)] }.joined(separator: " ") }
        var costs: [String: [Double]] = [:]
        func look(_ window: Int, _ title: String, _ place: String, _ lines: [String]) {
            let image = page(title, lines), small = image.fitted(to: 1200), from = CACurrentMediaTime()
            let what = CLI.wait { await Rewind.shared.take(small, whole: { image }, window: CGWindowID(window), points: CGSize(width: 1200, height: 800), app: "Browser", path: "/Applications/Safari.app", title: title, at: time) { place } }
            costs[what.hasPrefix("read ") ? "read a part" : what, default: []].append((CACurrentMediaTime() - from) * 1000)
            time.addTimeInterval(4)
        }
        look(1, "Sydney to Osaka", "https://example.com/flights", ["Sydney to Osaka, 14 March to 28 March", "Jetstar, direct, 9h 35m, $912", "Qantas, one stop, 13h 10m, $1,184", "ANA, one stop, 14h 05m, $1,240"])
        time.addTimeInterval(3600)
        var pages = subjects.map { [$0.capitalized] + (0..<20).map { _ in line() } }
        for n in 0..<looks {
            let which = n % 32 < 24 ? (n / 32) % pages.count : next(pages.count)
            // Mostly typing, now and then a scroll, sometimes nothing at all.
            switch next(8) {
            case 0: break
            case 1: pages[which] = [pages[which][0]] + pages[which].dropFirst(9) + (0..<8).map { _ in line() }
            default: pages[which][pages[which].count - 1] += " " + words[next(words.count)]; if pages[which].last!.count > 110 { pages[which] = [pages[which][0]] + pages[which].dropFirst(2) + [line()] }
            }
            look(which + 2, subjects[which].capitalized, "https://example.com/\(which)", pages[which])
            if n % 64 == 63 { time.addTimeInterval(1800) }
        }
        for (what, all) in costs.sorted(by: { $0.key < $1.key }) { let sorted = all.sorted(); print(String(format: "%@: %d looks, median %.1f ms, worst %.1f", what as NSString, all.count, sorted[sorted.count / 2], sorted.last!)) }
        let (size, count) = CLI.wait { (await Rewind.shared.size, await Rewind.shared.count) }
        print("\(count.visits) stays, \(count.frames) pictures, \(size / 1024) KB in all, \(size / 1024 / max(count.frames, 1)) KB each")
        for asked in ["osaka", "flights to osaka around $900", "plane tickets to japan", "fixing a bike", "lemon dessert", "rental contract", "singing practice", "xyzzy"] {
            var found: [Visit] = [], took = 0.0
            for _ in 0..<2 { let from = CACurrentMediaTime(); found = CLI.wait { await Rewind.shared.find(asked) }; took = (CACurrentMediaTime() - from) * 1000 }
            print(String(format: "%@ [%.1f ms]: %@", asked as NSString, took, found.prefix(3).map(\.title).joined(separator: " | ") as NSString))
        }
        if let one = CLI.wait({ await Rewind.shared.find("osaka").first }) {
            let from = CACurrentMediaTime(), image = CLI.wait { await Rewind.shared.picture(one.frame) }
            print("its picture: \(image.map { "\($0.width) × \($0.height)" } ?? "none") in \(Int((CACurrentMediaTime() - from) * 1000)) ms, lines \(CLI.wait { await Rewind.shared.lines(one.frame) }.map(\.text))")
        }
        let last = CLI.wait { await Rewind.shared.find("").dropFirst(2).first! }, from = CACurrentMediaTime()
        print("one at the end of a run: \(CLI.wait { await Rewind.shared.picture(last.frame) } != nil) in \(Int((CACurrentMediaTime() - from) * 1000)) ms")
        let before = CLI.wait { await Rewind.shared.count }
        CLI.wait { await Rewind.shared.forget([last.id]) }
        print("forgotten: \(before) to \(CLI.wait { await Rewind.shared.count }), found again \(CLI.wait { await Rewind.shared.find("") }.contains { $0.id == last.id })")
    }
}
