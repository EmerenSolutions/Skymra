import AppKit

@MainActor
enum StatusIcon {
    private static let on = draw(rays: true)
    private static let off = draw(rays: false)

    static func image(enabled: Bool) -> NSImage {
        enabled ? on : off
    }

    private static func draw(rays: Bool) -> NSImage {
        // AppKit draws the template at the menu bar's current backing scale.
        let image = NSImage(size: NSSize(width: 21, height: 21), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.setStrokeColor(gray: 0, alpha: 1)
            context.setLineWidth(1.4)
            context.setLineCap(.round)

            func line(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
                context.move(to: CGPoint(x: x, y: y))
                context.addLine(to: CGPoint(x: endX, y: endY))
            }

            context.addArc(
                center: CGPoint(x: 10.5, y: 8.5), radius: 6.2,
                startAngle: .pi / 18, endAngle: 17 * .pi / 18, clockwise: false)
            // Half-point centers keep the three reflections distinct at 1x.
            line(1.75, 7.5, 19.25, 7.5)
            line(4.8, 4.5, 16.2, 4.5)
            line(7.9, 1.5, 13.1, 1.5)
            if rays {
                line(10.5, 18.9, 10.5, 17.9)
                line(2.6, 16.25, 3.6, 15.1)
                line(18.4, 16.25, 17.4, 15.1)
            }
            context.strokePath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = rays ? "Skymra on" : "Skymra off"
        return image
    }
}
