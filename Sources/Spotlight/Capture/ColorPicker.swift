import AppKit

/// An eyedropper for anywhere on screen. The color goes to the clipboard in
/// the chosen format, where clipboard history keeps it as a color.
enum ColorPicker {
    private static var sampler: NSColorSampler?

    static func pick() {
        guard sampler == nil else { return }
        let sampler = NSColorSampler()
        self.sampler = sampler
        Overlay.isPresenting = true
        // The sampler answers on the main thread.
        sampler.show { color in MainActor.assumeIsolated { picked(color) } }
    }

    private static func picked(_ color: NSColor?) {
        sampler = nil
        Overlay.isPresenting = false
        guard let color, let rgb = color.usingColorSpace(.sRGB) else { return }
        let text = format(rgb, as: Pref.colorFormat.value)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        Toast.show("Copied \(text)", color: rgb)
    }

    static func format(_ color: NSColor, as format: String) -> String {
        let c = ColorValue(color)
        switch format {
        case "rgb": return c.rgb
        case "hsl": return c.hsl
        default: return c.hex
        }
    }
}

/// A color and the ways of writing it.
struct ColorValue {
    let red: Double, green: Double, blue: Double, alpha: Double

    init(_ color: NSColor) {
        let c = color.usingColorSpace(.sRGB) ?? color
        red = Double(c.redComponent)
        green = Double(c.greenComponent)
        blue = Double(c.blueComponent)
        alpha = Double(c.alphaComponent)
    }

    init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    private func byte(_ value: Double) -> Int { Int((max(0, min(1, value)) * 255).rounded()) }

    var hex: String {
        var text = String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
        if alpha < 1 { text += String(format: "%02X", byte(alpha)) }
        return text
    }

    var rgb: String {
        alpha < 1
            ? "rgba(\(byte(red)), \(byte(green)), \(byte(blue)), \(String(format: "%.2f", alpha)))"
            : "rgb(\(byte(red)), \(byte(green)), \(byte(blue)))"
    }

    var hsl: String {
        let maxC = max(red, green, blue), minC = min(red, green, blue)
        let l = (maxC + minC) / 2
        var h = 0.0, s = 0.0
        if maxC != minC {
            let d = maxC - minC
            s = l > 0.5 ? d / (2 - maxC - minC) : d / (maxC + minC)
            switch maxC {
            case red: h = (green - blue) / d + (green < blue ? 6 : 0)
            case green: h = (blue - red) / d + 2
            default: h = (red - green) / d + 4
            }
            h /= 6
        }
        return "hsl(\(Int((h * 360).rounded())), \(Int((s * 100).rounded()))%, \(Int((l * 100).rounded()))%)"
    }

    /// Reads "#F53", "#FF5733", "#FF5733CC", "rgb(255, 87, 51)", "rgba(…)",
    /// "hsl(11, 100%, 60%)".
    static func parse(_ text: String) -> ColorValue? {
        let t = text.trimmed.lowercased()
        if t.hasPrefix("#") || (t.count == 6 && t.allSatisfy(\.isHexDigit) && t.contains(where: \.isLetter)) {
            var hex = t.hasPrefix("#") ? String(t.dropFirst()) : t
            guard hex.allSatisfy(\.isHexDigit) else { return nil }
            if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else { return nil }
            let has = hex.count == 8
            let r = Double((value >> (has ? 24 : 16)) & 0xFF) / 255
            let g = Double((value >> (has ? 16 : 8)) & 0xFF) / 255
            let b = Double((value >> (has ? 8 : 0)) & 0xFF) / 255
            let a = has ? Double(value & 0xFF) / 255 : 1
            return ColorValue(red: r, green: g, blue: b, alpha: a)
        }
        for prefix in ["rgba(", "rgb(", "hsla(", "hsl("] where t.hasPrefix(prefix) && t.hasSuffix(")") {
            let inner = t.dropFirst(prefix.count).dropLast()
            let parts = inner.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "% ")) }
                .compactMap(Double.init)
            guard parts.count >= 3 else { return nil }
            let alpha = parts.count > 3 ? (parts[3] > 1 ? parts[3] / 100 : parts[3]) : 1
            if prefix.hasPrefix("rgb") {
                return ColorValue(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: alpha)
            }
            return fromHSL(parts[0], parts[1] / 100, parts[2] / 100, alpha)
        }
        return nil
    }

    private static func fromHSL(_ h: Double, _ s: Double, _ l: Double, _ a: Double) -> ColorValue {
        let c = (1 - abs(2 * l - 1)) * s
        let hp = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double)
        switch hp {
        case 0..<1: (r, g, b) = (c, x, 0)
        case 1..<2: (r, g, b) = (x, c, 0)
        case 2..<3: (r, g, b) = (0, c, x)
        case 3..<4: (r, g, b) = (0, x, c)
        case 4..<5: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        let m = l - c / 2
        return ColorValue(red: r + m, green: g + m, blue: b + m, alpha: a)
    }
}
