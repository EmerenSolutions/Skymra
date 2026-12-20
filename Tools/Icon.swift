// swift Tools/Icon.swift <output directory>.iconset
import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: swift Tools/Icon.swift Skymra.iconset\n".utf8))
    exit(64)
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: space,
        components: [
            CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255,
            CGFloat(hex & 255) / 255, alpha,
        ])!
}

func gradient(_ colors: [CGColor], at locations: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations)!
}

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

// Each corner eases into a straight edge inside the standard 824 pt silhouette.
func silhouette() -> CGPath {
    let path = CGMutablePath()
    path.move(to: point(512, 100))
    for rotation in 0..<4 {
        let tr = CGAffineTransform(translationX: 512, y: 512)
            .rotated(by: CGFloat(rotation) * .pi / 2)
            .translatedBy(x: -512, y: -512)
        path.addLine(to: point(644, 100), transform: tr)
        path.addCurve(
            to: point(861, 163), control1: point(759, 100),
            control2: point(815, 117), transform: tr)
        path.addCurve(
            to: point(924, 380), control1: point(907, 209),
            control2: point(924, 265), transform: tr)
    }
    path.closeSubpath()
    return path
}

func render(_ pixels: Int) -> Data {
    let ctx = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
        bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels) / 1024
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: scale, y: -scale)
    let compact = pixels <= 32
    let outline = silhouette()
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -15 * scale),
        blur: 25 * scale, color: color(0x140d27, 0.30))
    ctx.addPath(outline)
    ctx.setFillColor(color(0x272248))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.addPath(outline)
    ctx.clip()

    func vertical(_ colors: [CGColor], _ from: CGFloat, _ to: CGFloat, _ stops: [CGFloat]? = nil) {
        ctx.drawLinearGradient(
            gradient(colors, at: stops), start: point(512, from), end: point(512, to),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    func glow(_ center: CGPoint, radius: CGFloat, tint: Int, intensity: CGFloat) {
        let fill = gradient([color(tint, intensity), color(tint, 0)])
        ctx.drawRadialGradient(
            fill, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    // Dusk, with the brightest point just below the apparent horizon.
    vertical(
        [color(0x242052), color(0x583176), color(0xd65673), color(0xff9b54)],
        100, 632, [0, 0.35, 0.75, 1])
    glow(point(500, 582), radius: 398, tint: 0xff9b2b, intensity: 0.95)
    glow(point(490, 547), radius: 247, tint: 0xffca43, intensity: 0.9)

    let orbit = CGMutablePath()
    orbit.move(to: point(198, 538))
    orbit.addCurve(to: point(658, 262), control1: point(224, 336), control2: point(421, 177))
    orbit.addCurve(
        to: point(198, 538), control1: point(417, compact ? 72 : 116),
        control2: point(191, 325))
    ctx.addPath(orbit)
    ctx.setFillColor(color(0xffe6c6, compact ? 0.98 : 0.86))
    ctx.fillPath()

    func star(_ x: CGFloat, _ y: CGFloat, size: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.scaleBy(x: size, y: size)
        ctx.beginPath()
        ctx.move(to: point(0, -1))
        for _ in 0..<4 {
            ctx.addCurve(to: point(1, 0), control1: point(0.13, -0.26), control2: point(0.26, -0.13))
            ctx.rotate(by: .pi / 2)
        }
        ctx.closePath()
        ctx.setFillColor(color(0xfff8dd))
        ctx.fillPath()
        ctx.restoreGState()
    }
    glow(point(716, 290), radius: 100, tint: 0xffb565, intensity: 0.35)
    star(716, 290, size: compact ? 92 : 67)
    if !compact { star(795, 374, size: 23) }

    // The thin crescent under the sun is formed by the gap between the waves.
    ctx.saveGState()
    let diameter: CGFloat = compact ? 428 : 390
    ctx.addEllipse(in: CGRect(x: 512 - diameter / 2, y: 533 - diameter / 2, width: diameter, height: diameter))
    ctx.clip()
    vertical([color(0xfffdf0), color(0xffef99), color(0xffb638)], 334, 675, [0, 0.54, 1])
    ctx.restoreGState()

    let water = CGMutablePath()
    water.move(to: point(70, 530))
    water.addCurve(to: point(952, 529), control1: point(468, 492), control2: point(546, 739))
    water.addLine(to: point(952, 960))
    water.addLine(to: point(70, 960))
    water.closeSubpath()
    ctx.saveGState()
    ctx.addPath(water)
    ctx.clip()
    vertical([color(0x982e66), color(0xe7445e), color(0xffaa48)], 534, 810)
    glow(point(505, 609), radius: 231, tint: 0xffad39, intensity: 0.93)
    ctx.restoreGState()

    let coast = CGMutablePath()
    coast.move(to: point(65, 576))
    coast.addCurve(to: point(945, 540), control1: point(397, 795), control2: point(648, 723))
    coast.addLine(to: point(945, 980))
    coast.addLine(to: point(65, 980))
    coast.closeSubpath()
    ctx.saveGState()
    ctx.addPath(coast)
    ctx.clip()
    vertical([color(0x632655), color(0x341e52), color(0x19193e)], 560, 928)
    glow(point(431, 628), radius: 310, tint: 0xf03c51, intensity: 0.50)
    ctx.restoreGState()

    if !compact {
        ctx.addPath(outline)
        ctx.setStrokeColor(color(0xffffff, 0.18))
        ctx.setLineWidth(4)
        ctx.strokePath()
    }
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

for edge in [16, 32, 128, 256, 512] {
    for factor in [1, 2] {
        let suffix = factor == 1 ? "" : "@2x"
        let file = output.appendingPathComponent("icon_\(edge)x\(edge)\(suffix).png")
        try render(edge * factor).write(to: file, options: .atomic)
    }
}
