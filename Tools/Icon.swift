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

    func shape(_ tint: Int, _ points: [(CGFloat, CGFloat)]) {
        ctx.addLines(between: points.map(point))
        ctx.closePath()
        ctx.setFillColor(color(tint))
        ctx.fillPath()
    }

    // The menu's archipelago at last light, with a clear gap between the islands.
    vertical(
        [color(0x172442), color(0x536698), color(0xb294a3), color(0xffb478)],
        100, 580, [0, 0.42, 0.74, 1])
    glow(point(480, 532), radius: 375, tint: 0xff9560, intensity: 0.85)
    glow(point(480, 508), radius: 247, tint: 0xffce79, intensity: 0.95)
    ctx.saveGState()
    let radius: CGFloat = compact ? 205 : 176
    ctx.addEllipse(in: CGRect(x: 480 - radius, y: 496 - radius, width: 2 * radius, height: 2 * radius))
    ctx.clip()
    vertical([color(0xfffbea), color(0xffe39e), color(0xffb45e)], 320, 590, [0, 0.65, 1])
    ctx.restoreGState()

    if !compact {
        for (x, y, r): (CGFloat, CGFloat, CGFloat) in [(258, 304, 4), (615, 212, 6), (710, 257, 3), (390, 197, 3)] {
            ctx.setFillColor(color(0xfff5dd, 0.9))
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        shape(0x81718a, [(90, 470), (248, 498), (326, 499), (378, 538), (428, 547), (467, 574), (90, 590)])
        shape(0x625e7e, [(940, 412), (805, 458), (690, 477), (628, 525), (579, 537), (522, 574), (940, 586)])
    }

    ctx.saveGState()
    ctx.clip(to: CGRect(x: 90, y: 574, width: 850, height: 360))
    vertical([color(0xe69b83), color(0x576390), color(0x172540)], 574, 924, [0, 0.34, 1])
    glow(point(480, 575), radius: 263, tint: 0xffae67, intensity: 0.9)
    ctx.restoreGState()

    let shore = 0x131f38
    shape(0x34436a, [(90, 417), (188, 456), (245, 463), (301, 516), (409, 560), (433, 579), (90, 581)])
    shape(0x293757, [(940, 440), (750, 493), (690, 541), (603, 566), (572, 586), (940, 590)])
    shape(shore, [(90, 473), (196, 517), (222, 541), (311, 563), (367, 598), (90, 608)])
    shape(shore, [(940, 428), (829, 482), (797, 515), (746, 529), (700, 584), (623, 619), (940, 626)])

    func pine(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.scaleBy(x: height / 100, y: height / 100)
        shape(
            shore,
            [
                (0, -100), (-13, -65), (-8, -67), (-21, -39), (-13, -42), (-30, -12), (-3, -17),
                (-3, 4), (3, 4), (3, -17), (27, -12), (13, -42), (21, -39), (8, -67), (13, -65),
            ])
        ctx.restoreGState()
    }
    pine(804, 530, 238)
    if !compact {
        pine(894, 491, 154)
        pine(732, 556, 112)
        pine(169, 535, 143)
        pine(234, 557, 84)
    }

    // Fewer, thicker bands keep the reflection legible at Finder list sizes.
    func ripple(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ tint: Int) {
        shape(
            tint,
            [
                (x - width / 2, y), (x - width * 0.2, y - height / 2), (x + width / 2, y),
                (x + width * 0.12, y + height / 2),
            ])
    }
    if compact {
        ripple(480, 622, 350, 58, 0xffecae)
        ripple(480, 711, 243, 53, 0xffca89)
        ripple(480, 800, 138, 46, 0xffaf83)
    } else {
        ripple(480, 591, 173, 16, 0xffeda9)
        ripple(482, 617, 235, 22, 0xffedb4)
        ripple(459, 647, 197, 25, 0xffda90)
        ripple(510, 685, 165, 22, 0xffbe84)
        ripple(472, 730, 137, 20, 0xffbd91)
        ripple(493, 785, 87, 14, 0xffb88e)
        ripple(240, 673, 201, 9, 0x9291ae)
        ripple(742, 726, 217, 10, 0x727ea3)
    }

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
