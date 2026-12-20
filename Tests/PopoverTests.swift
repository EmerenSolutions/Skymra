import AppKit
import SwiftUI

// Render offscreen without the app delegate, user defaults, location or display helper.
@main
struct PopoverTests {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for enabled in [true, false] {
            let icon = StatusIcon.image(enabled: enabled)
            precondition(icon.isTemplate && icon.size == NSSize(width: 21, height: 21))
        }
        let model = PanelModel()
        model.place = "A place name that is too long to fit on one line"
        model.sunrise = Date()
        model.sunset = Date().addingTimeInterval(36000)
        model.next = "1900 K at 20:47"
        var distinct = Set<Data>()
        for phase in SolarPhase.allCases {
            model.phase = phase
            // Exercise the split number and unit as well as Neutral and Off.
            model.kelvin = phase == .daylight ? nil : (phase == .night ? 1900 : 3400)
            for enabled in [true, false] {
                model.enabled = enabled
                let name = "Archipelago-" + phase.rawValue + (enabled ? "" : "-Off")
                let file = Bundle.main.url(forResource: name, withExtension: "png")!
                let data = try Data(contentsOf: file)
                let rep = NSBitmapImageRep(data: data)!
                precondition(rep.pixelsWide == 672 && rep.pixelsHigh == 350)
                precondition(distinct.insert(data).inserted, "Duplicate artwork for " + name)
                let view = NSHostingView(rootView: SkymraPopover(model: model))
                let size = view.fittingSize
                precondition(size.width == 336 && (260...330).contains(size.height))
                // Sample two unobstructed areas in the sky and foreground.
                // A missing image used to leave a solid surface here.
                view.frame = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.contentView = view
                view.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let scale = Double(bitmap.pixelsWide) / size.width
                func light(_ y: Double) -> CGFloat {
                    let color = bitmap.colorAt(x: Int(182*scale), y: Int(y*scale))!.usingColorSpace(.sRGB)!
                    return color.redComponent + color.greenComponent + color.blueComponent
                }
                precondition(abs(light(34)-light(120)) > 0.1, "Missing landscape for " + name)
            }
        }
        model.settingsVisible = true
        let settings = NSHostingView(rootView: SkymraPopover(model: model))
        precondition(settings.fittingSize.width == 336 && settings.fittingSize.height >= 200)
        print("PASS  Archipelago scenes, muted states, settings layout and menu bar icons.")
    }
}
