import SwiftUI

/// Never schedule sky redraws while hidden. A static midpoint also avoids
/// interpolating across unrelated places on travel or a change of phase.
struct SkyView: View {
    let phase: SolarPhase
    let enabled: Bool
    let arc: SkyArc?
    let visible: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        if !visible {
            Color.clear
        } else if !reduced, let arc {
            TimelineView(.periodic(from: arc.start, by: 60)) { tick in
                ArchipelagoScene(
                    phase: phase, enabled: enabled,
                    light: SkyLight(sun: arc.sun, progress: arc.progress(tick.date) ?? 0.5)
                ).equatable()
            }
        } else {
            ArchipelagoScene(
                phase: phase, enabled: enabled,
                light: arc.map { SkyLight(sun: $0.sun, progress: 0.5) }
            ).equatable()
        }
    }
}

/// Keep the rising light below the reading until it clears the text.
struct SkyLight: Equatable {
    let sun: Bool
    let x: Double
    let y: Double

    init(sun: Bool, progress: Double) {
        self.sun = sun
        let t = min(1, max(0, progress))
        x = (2 * (186 + 74 * (t + 0.16 * sin(.pi * t)))).rounded() / 2
        // The eastern shoreline is higher than the open water on the left.
        let drop = t < 0.5 ? 78.0 : 49.0
        y = (2 * (28 + drop * pow(cos(.pi * t), 2))).rounded() / 2
    }
}

@MainActor
struct ArchipelagoScene: View, Equatable {
    let phase: SolarPhase
    let enabled: Bool

    var light: SkyLight? = nil

    // Keep only the current Retina image. Temperature changes and reopening
    // the popover reuse it without decoding the archive or redrawing the SVG.
    private static var cached: (scene: ArchipelagoScene, image: NSImage)?

    var image: NSImage? {
        if let cached = Self.cached, cached.scene == self { return cached.image }
        let name = phase.rawValue + (enabled ? "" : "-Off")
        guard
            let image = autoreleasepool(invoking: {
                Self.render(
                    name,
                    light ?? SkyLight(sun: phase == .dawn || phase == .daylight, progress: phase == .dawn ? 0.08 : 0.5))
            })
        else { return nil }
        Self.cached = (self, image)
        return image
    }

    private static func render(_ name: String, _ light: SkyLight) -> NSImage? {
        let width = 672, height = 350
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        guard let url = Bundle.main.url(forResource: "Scenes", withExtension: "lzma"),
            let archive = NSData(contentsOf: url),
            let data = try? archive.decompressed(using: .lzma),
            let scenes = try? PropertyListDecoder().decode([String: Data].self, from: data as Data),
            let svg = scenes[name],
            let drawing = NSImage(
                data: Data(
                    String(decoding: svg, as: UTF8.self)
                        .replacingOccurrences(of: "SKY_X", with: String(light.x))
                        .replacingOccurrences(of: "SKY_Y", with: String(light.y))
                        .replacingOccurrences(of: "SKY_SUN", with: light.sun ? "1" : "0")
                        .replacingOccurrences(of: "SKY_MOON", with: light.sun ? "0" : "1").utf8)),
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
