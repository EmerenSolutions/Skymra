import SwiftUI

private struct Ink {
    var r: Double, g: Double, b: Double

    init(_ hex: Int) {
        r = Double(hex >> 16)
        g = Double((hex >> 8) & 255)
        b = Double(hex & 255)
    }

    func blend(_ other: Ink, _ t: Double) -> Ink {
        var color = self
        color.r += (other.r - r) * t
        color.g += (other.g - g) * t
        color.b += (other.b - b) * t
        return color
    }

    func hex(_ enabled: Bool) -> String {
        let gray = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return "#"
            + [r, g, b].map {
                let value = enabled ? $0 : gray * 0.83 + $0 * 0.17
                return String(format: "%02x", Int(max(0, min(255, value.rounded()))))
            }.joined()
    }
}

extension SkyLight {
    /// Smoothly mix palette stops by degrees above the horizon. Morning and
    /// evening are selected on opposite sides of each solar crossing.
    func artwork(_ archive: [String: String]) -> Data? {
        guard var svg = archive["drawing"], let fields = archive["keys"] else { return nil }
        func ramp(_ low: Double, _ high: Double, at value: Double) -> Double {
            let t = min(1, max(0, (value - low) / (high - low)))
            return t * t * (3 - 2 * t)
        }
        func ramp(_ low: Double, _ high: Double) -> Double { ramp(low, high, at: elevation) }
        let blue = ramp(-14, -6)
        let amber = ramp(-6, 1)
        let day = ramp(0, 26)
        let darkness = 1 - ramp(-10, -1)
        // At high latitudes twilight can persist across solar noon or
        // midnight. Blend both sides instead of switching palettes at once.
        let evening = ramp(0.35, 0.65, at: sun ? progress : 1 - progress)
        let window = 1 - ramp(-5, 7)
        let moon = sun ? 0 : height * darkness
        let keys = fields.split(separator: " ").map(String.init)
        let palettes = ["Night", "Blue", "Dawn", "Evening", "Daylight"].map {
            archive[$0]?.split(separator: " ").compactMap { Int($0, radix: 16).map(Ink.init) } ?? []
        }
        guard palettes.allSatisfy({ $0.count == keys.count }) else { return nil }
        var colors = [String: Ink]()
        for (i, key) in keys.enumerated() {
            let twilight = palettes[2][i].blend(palettes[3][i], evening)
            colors[key] = palettes[0][i].blend(palettes[1][i], blue)
                .blend(twilight, amber).blend(palettes[4][i], day)
        }
        let low = 1 - height
        let glow = sun ? Ink(0xffbb62).blend(Ink(0xfff9df), ramp(-2, 18)) : Ink(0xffd5aa).blend(Ink(0xe5f0ff), darkness)
        colors["light"] = glow
        let horizon = colors["horizon"] ?? glow
        colors["distance"] = colors["distance"]?.blend(horizon, 0.12 + 0.27 * low)
        colors["cape"] = colors["cape"]?.blend(horizon, 0.13 * low)
        for key in ["middle", "bay", "sea", "trim", "needles"] {
            colors[key] = colors[key]?.blend(Ink(0x91b8ef), 0.13 * moon)
        }
        // Cool morning haze gives way to clearer overhead light, then
        // warm reflected light as the sun crosses the western sky.
        let overhead = ramp(16, 44)
        let side = (progress - 0.5) * 2
        let tint = side < 0 ? Ink(0x82c9ee) : Ink(0xffc880)
        let sideLight = day * min(0.22, abs(side) * 0.40)
        colors["silver"] = Ink(0xb8cce0).blend(Ink(0xf1f8ff), moon)
        for key in ["zenith", "middle", "bay", "sea", "foliage"] {
            colors[key] = colors[key]?.blend(Ink(0xb1e3f6), 0.29 * overhead).blend(tint, sideLight)
        }
        // Side light travels from the gable to the wall across the bay.
        let amount = sun ? 0.08 + 0.19 * low : 0.08 * moon
        for key in ["red", "granite", "needles"] {
            colors[key] = colors[key]?.blend(glow, amount * (1 - progress))
        }
        colors["wall"] = colors["wall"]?.blend(glow, amount * progress)
        colors["kitchen"] = Ink(0x344957).blend(Ink(0xffc36e), window)
        colors["lamp"] = Ink(0x273c43).blend(Ink(0xff994b), window * (0.68 + 0.32 * blue))
        for (key, ink) in colors {
            svg = svg.replacingOccurrences(of: "var(--\(key))", with: ink.hex(enabled))
        }
        let values: [String: Double] = [
            "var(--Dawn)": (1 - evening) * blue * (1 - day),
            "var(--Evening)": evening * blue * (1 - day),
            "var(--Daylight)": day, "var(--Night)": darkness,
            "SKY_X": x, "SKY_Y": y, "SKY_SUN": sun ? 1 : 0, "SKY_MOON": sun ? 0 : 1,
            "SKY_RADIUS": sun ? 45 + 49 * low : 31 + 15 * low,
            "SKY_DISK": 10 + 2.8 * low, "SKY_GLOW": sun ? 0.26 + 0.54 * low : 0.21 + 0.15 * low,
            "SKY_STRETCH": 1.03 + 0.50 * low, "SKY_WINDOWS": window,
            "SKY_SHINE": sun ? 0.60 + 0.39 * low : 0.64 + 0.36 * moon,
        ]
        for (key, value) in values {
            svg = svg.replacingOccurrences(of: key, with: String(value))
        }
        guard !svg.contains("var("), !svg.contains("SKY_") else { return nil }
        return Data(svg.utf8)
    }
}

@MainActor
struct ArchipelagoScene: View, Equatable {
    let light: SkyLight
    private static var cached: (light: SkyLight, image: NSImage)?

    var image: NSImage? {
        if let cached = Self.cached, cached.light == light { return cached.image }
        guard let image = autoreleasepool(invoking: { Self.render(light) }) else { return nil }
        Self.cached = (light, image)
        return image
    }

    private static func render(_ light: SkyLight) -> NSImage? {
        let width = 672, height = 350
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let url = Bundle.main.url(forResource: "Scenes", withExtension: "lzma"),
            let archive = NSData(contentsOf: url),
            let data = try? archive.decompressed(using: .lzma),
            let scenes = try? PropertyListDecoder().decode([String: String].self, from: data as Data),
            let svg = light.artwork(scenes), let drawing = NSImage(data: svg),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let pixels = context.data?.assumingMemoryBound(to: UInt8.self)
        else { return nil }

        // Draw directly at 2x. An intermediate NSImage representation can
        // change antialiasing and the rounding of the color gradients.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        drawing.draw(in: rect, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        // Recreate the original black or white paper grain with integer
        // source-over blending. The same seed keeps the texture still.
        var seed = 937
        for offset in stride(from: 0, to: width * height * 4, by: 4) {
            seed = (seed * 16807) % 2147483647
            let alpha = (seed >> 8) % 9
            let ink = seed & 1 == 0 ? alpha : 0
            for channel in 0..<3 {
                let value = Int(pixels[offset + channel])
                pixels[offset + channel] = UInt8((value * (255 - alpha) + 127) / 255 + ink)
            }
        }
        guard let image = context.makeImage() else { return nil }
        return NSImage(cgImage: image, size: rect.size)
    }

    var body: some View {
        if let image {
            Image(nsImage: image)
                .resizable()
                .accessibilityHidden(true)
        } else {
            Color(red: 0.14, green: 0.18, blue: 0.31)
        }
    }
}
