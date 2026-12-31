import AppKit
import SwiftUI

// Render offscreen without the app delegate, user defaults, location or display helper.
@main
struct PopoverTests {
    // Draw through SwiftUI to cover color conversion and downsampling.
    @MainActor static func pixels(_ image: NSImage, scale: CGFloat) -> Data {
        let renderer = ImageRenderer(content: Image(nsImage: image).resizable().frame(width: 336, height: 175))
        renderer.scale = scale
        let raster = renderer.cgImage!
        let width = raster.width, height = raster.height
        precondition(width == Int(336 * scale) && height == Int(175 * scale))
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(raster, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Data(bytes: context.data!, count: width * height * 4)
    }

    /// Measure the brightest background behind each size of white text,
    /// before SwiftUI draws the glyphs or their shadows.
    @MainActor static func checkContrast(_ sky: SkyLight, scale: CGFloat) {
        let model = PanelModel()
        model.sky = sky
        let renderer = ImageRenderer(content: SkymraPopover(model: model).heroBackground)
        renderer.scale = scale
        let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
        func linear(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        for y in Int(17 * scale)..<Int(75 * scale) {
            let minimum: CGFloat = y < Int(35 * scale) ? 4.5 : 3
            for x in Int(17 * scale)..<Int(183 * scale) {
                let c = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                let value =
                    0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent)
                    + 0.0722 * linear(c.blueComponent)
                precondition(1.05 / (value + 0.05) >= minimum, "Low contrast at \(x), \(y) for \(sky)")
            }
        }
    }

    /// Isolate the reflection from changes in water color. Its center
    /// must follow the light even when the light is close to the horizon.
    @MainActor static func checkReflection(_ sky: SkyLight, archive: [String: String]) {
        var unlit = archive
        unlit["drawing"] = archive["drawing"]!.replacingOccurrences(of: "SKY_SHINE", with: "0")
        func render(_ fields: [String: String]) -> Data {
            pixels(NSImage(data: sky.artwork(fields)!)!, scale: 2)
        }
        let normal = render(archive)
        let dark = render(unlit)
        var weight = 0, moment = 0
        for pixel in (248 * 672)..<(350 * 672) {
            let delta = abs(Int(normal[pixel * 4]) - Int(dark[pixel * 4]))
            weight += delta
            moment += delta * (pixel % 672)
        }
        precondition(weight > 0 && abs(Double(moment) / Double(weight) / 2 - sky.x) < 4, "Misaligned reflection")
    }

    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        for enabled in [true, false] {
            let icon = StatusIcon.image(enabled: enabled)
            precondition(icon.isTemplate && icon.size == NSSize(width: 21, height: 21))
        }
        let noon = ISO8601DateFormatter().date(from: "2026-03-20T12:00:00Z")!
        func sample(_ lat: Double?, _ lon: Double?, _ time: Date) -> SkyLight {
            Solar.sky(at: time, latitude: lat, longitude: lon, enabled: true)
        }
        for scale: CGFloat in [1, 2] {
            for hour in [5.5, 9.0, 9.5, 19.25] {
                checkContrast(sample(0, 0, noon.addingTimeInterval((hour - 12) * 3600)), scale: scale)
            }
        }
        let day = sample(0, 0, noon)
        let night = sample(0, 180, noon)
        precondition(day.sun && !night.sun && day.elevation > 85 && night.elevation < -85)
        precondition(abs(day.progress - 0.5) < 0.05)
        precondition(sample(nil, nil, noon) == sample(nil, nil, noon.addingTimeInterval(43200)))
        for lat in [-90.0, 90] {
            let polar = sample(lat, 0, noon.addingTimeInterval(86400 * 90))
            precondition(polar.sun == (lat > 0) && polar.x.isFinite && polar.y.isFinite)
        }
        func sky(_ phase: SolarPhase, enabled: Bool) -> SkyLight {
            switch phase {
            case .dawn: return SkyLight(sun: true, progress: 0.03, elevation: 2, enabled: enabled)
            case .daylight: return SkyLight(sun: true, progress: 0.5, elevation: 60, enabled: enabled)
            case .evening: return SkyLight(sun: false, progress: 0.05, elevation: -6, enabled: enabled)
            case .night: return SkyLight(sun: false, progress: 0.5, elevation: -30, enabled: enabled)
            }
        }
        // Compare a fixed clear patch of sky, away from the disk and clouds.
        func luminance(_ light: SkyLight) -> Int {
            let image = ArchipelagoScene(light: light).image!
            let data = pixels(image, scale: 2)
            let offset = (65 * 672 + 84) * 4
            return data[offset..<offset + 3].reduce(0) { $0 + Int($1) }
        }
        let morning = SkyLight(sun: true, progress: 0.35, elevation: 32, enabled: true)
        let afternoon = SkyLight(sun: true, progress: 0.65, elevation: 32, enabled: true)
        precondition(luminance(morning) != luminance(afternoon))
        let noonLight = luminance(day)
        let blueHour = luminance(sky(.evening, enabled: true))
        precondition(noonLight > blueHour && blueHour > luminance(night))
        precondition(luminance(night) > luminance(SkyLight(sun: false, progress: 0.01, elevation: -30, enabled: true)))
        let url = Bundle.main.url(forResource: "Scenes", withExtension: "lzma")!
        let data = try NSData(contentsOf: url).decompressed(using: .lzma)
        let archive = try PropertyListDecoder().decode([String: String].self, from: data as Data)
        for sun in [true, false] {
            func midpoint(_ progress: Double) -> Int {
                luminance(SkyLight(sun: sun, progress: progress, elevation: sun ? 7 : -3, enabled: true))
            }
            precondition(abs(midpoint(0.4999) - midpoint(0.5001)) < 6, "Twilight palette changed abruptly")
            var frames = [Data]()
            for t in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let light = SkyLight(sun: sun, progress: t, elevation: sun ? 60 * sin(.pi * t) : -25, enabled: true)
                checkReflection(light, archive: archive)
                let frame = ArchipelagoScene(light: light).image!
                if t == 0.5 { precondition(light.y == 28) }
                if t == 1 { precondition(light.y + 11 < 92) }
                frames.append(pixels(frame, scale: 2))
                if let folder = ProcessInfo.processInfo.environment["SKYMRA_PREVIEW"] {
                    let rep = NSBitmapImageRep(data: frame.tiffRepresentation!)!
                    try rep.representation(using: .png, properties: [:])!.write(
                        to: URL(fileURLWithPath: folder + "/sky-\(sun)-\(t).png"))
                }
            }
            for pair in zip(frames, frames.dropFirst()) {
                // Both sky and water must respond to a change in light.
                let row = 672 * 4
                precondition(pair.0[40 * row..<218 * row] != pair.1[40 * row..<218 * row])
                precondition(pair.0[250 * row..<310 * row] != pair.1[250 * row..<310 * row])
            }
        }
        let model = PanelModel()
        model.sky = day
        for state in [RestorationState.restoring, .failed, .idle, .confirmed] {
            model.enabled = false
            model.restoration = state
            precondition((model.displayLabel == "Off") == (state == .confirmed || state == .idle))
            precondition((model.detail == "Display settings restored") == (state == .confirmed))
            let status = NSHostingView(rootView: SkymraPopover(model: model))
            precondition(status.fittingSize.width == 336 && (260...330).contains(status.fittingSize.height))
        }
        // A pending restore must not trap keyboard navigation in the overview.
        model.restoration = .restoring
        let pending = NSHostingView(rootView: SkymraPopover(model: model))
        let panel = NSWindow(
            contentRect: NSRect(origin: .zero, size: pending.fittingSize),
            styleMask: .borderless, backing: .buffered, defer: false)
        panel.contentView = pending
        pending.layoutSubtreeIfNeeded()
        let settingsKey = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil,
            characters: ",", charactersIgnoringModifiers: ",",
            isARepeat: false, keyCode: 43)!
        precondition(pending.performKeyEquivalent(with: settingsKey) && model.settingsVisible)
        model.settingsVisible = false
        model.restoration = .confirmed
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
                let snapshot = sky(phase, enabled: enabled)
                model.sky = snapshot
                let scene = ArchipelagoScene(light: snapshot)
                guard let image = scene.image else { fatalError("Missing artwork for " + name) }
                precondition(scene.image === image, "Cache miss for " + name)
                precondition(image.size == NSSize(width: 672, height: 350))
                let retina = pixels(image, scale: 2)
                precondition(distinct.insert(retina).inserted, "Duplicate artwork for " + name)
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
                    let color = bitmap.colorAt(x: Int(182 * scale), y: Int(y * scale))!.usingColorSpace(.sRGB)!
                    return color.redComponent + color.greenComponent + color.blueComponent
                }
                precondition(abs(light(34) - light(120)) > 0.1, "Missing landscape for " + name)
            }
        }
        model.settingsVisible = true
        let settings = NSHostingView(rootView: SkymraPopover(model: model))
        let emptySize = settings.fittingSize
        precondition(emptySize.width == 336 && emptySize.height >= 200)
        let identity = ClientIdentity(team: "DEMO", identifier: "org.example.Client", name: "Example client")
        for verified in [true, false] {
            let peer = MenuPeer(pid: getpid(), token: Data([verified ? 1 : 2]))
            let request = MCPAccess.Request(peer: peer, identity: verified ? identity : nil)
            var denied = false
            let question = NSHostingView(rootView: AccessQuestion(request: request) { denied = $0 == .deny })
            let size = question.fittingSize
            precondition(size.width == 404 && size.height >= 180)
            let dialog = NSPanel(
                contentRect: NSRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
            dialog.contentView = question
            question.layoutSubtreeIfNeeded()
            let escape = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: dialog.windowNumber, context: nil, characters: "\u{1B}",
                charactersIgnoringModifiers: "\u{1B}",
                isARepeat: false, keyCode: 53)!
            precondition(question.performKeyEquivalent(with: escape) && denied, "Escape denies access")
        }
        // Keep one settings view open throughout. Changes in the nested
        // access model must resize it without closing and reopening the menu.
        func settingsSize() -> NSSize {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            return settings.fittingSize
        }
        let peer = MenuPeer(pid: getpid(), token: Data([3]))
        model.access.configure(saved: [identity]) { _ in }
        precondition(settingsSize() == emptySize)
        precondition(model.access.refusal(for: peer, identity: identity) == nil)
        let connected = settingsSize()
        precondition(connected.width == 336 && connected.height > emptySize.height)
        model.access.disconnect(peer.token)
        precondition(settingsSize() == emptySize)
        model.access.revoke(identity.key)
        precondition(model.access.clients.isEmpty && settingsSize() == emptySize)
        precondition(model.access.refusal(for: peer, identity: nil) == .pending)
        precondition(settingsSize() == emptySize)
        model.access.decide(.once, request: model.access.pending!)
        precondition(settingsSize() == connected)
        model.access.revoke(model.access.clients[0].id)
        precondition(settingsSize() == emptySize)
        model.access.disconnect(peer.token)
        print("PASS  Archipelago scenes, muted states, settings layout and menu bar icons.")
    }
}
