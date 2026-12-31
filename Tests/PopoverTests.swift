import AppKit
import SwiftUI
#if SKYMRA_UPDATES
    import ApplicationServices
    import Sparkle
#endif

// Render offscreen without the app delegate, live preferences, location or display helper.
@main
struct PopoverTests {
    // Draw through SwiftUI to cover color conversion and downsampling.
    @MainActor static func pixels(_ image: NSImage, scale: CGFloat) -> Data {
        pixels(Image(nsImage: image).resizable().frame(width: 336, height: 175), scale: scale)
    }

    @MainActor static func pixels(_ view: some View, scale: CGFloat) -> Data {
        let renderer = ImageRenderer(content: view)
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

    /// Compare the actual labels and their shadows with the bare landscape.
    /// A gradient across the left side would also darken the water.
    @MainActor static func checkLabels(_ sky: SkyLight, scale: CGFloat) {
        let model = PanelModel()
        model.sky = sky
        model.place = "Stockholm"
        model.restoration = .idle
        let view = SkymraPopover(model: model)
        let scene = pixels(ArchipelagoScene(light: sky).image!, scale: scale)
        precondition(pixels(view.heroBackground(contrast: .standard), scale: scale) == scene)
        let normal = pixels(view.hero(contrast: .standard), scale: scale)
        let accessible = pixels(view.hero(contrast: .increased), scale: scale)
        let width = Int(336 * scale)
        let water = Int(124 * scale) * width * 4
        precondition(normal[water...] == scene[water...] && accessible[water...] == scene[water...])
        for band in [17..<35, 38..<75] {
            var bright = 0, dark = 0
            for y in Int(CGFloat(band.lowerBound) * scale)..<Int(CGFloat(band.upperBound) * scale) {
                for x in Int(17 * scale)..<Int(160 * scale) {
                    let i = (y * width + x) * 4
                    let bare = Int(scene[i]) + Int(scene[i + 1]) + Int(scene[i + 2])
                    let drawn = Int(normal[i]) + Int(normal[i + 1]) + Int(normal[i + 2])
                    if drawn > bare + 90 { bright += 1 }
                    // Moonlight starts dark. Measure relative shadow depth across all channels.
                    if drawn * 100 < bare * 95 { dark += 1 }
                }
            }
            precondition(bright > 10 && dark > 10, "Missing label or shadow in \(band) at \(scale)x for \(sky)")
        }
    }

    /// Increase Contrast must protect the full text area, including the
    /// longest supported labels, before drawing any glyphs or shadows.
    @MainActor static func checkContrast(_ sky: SkyLight, scale: CGFloat) {
        let model = PanelModel()
        model.sky = sky
        let renderer = ImageRenderer(content: SkymraPopover(model: model).heroBackground(contrast: .increased))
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

    /// AppKit only delivers label clicks to an ordered window. Keep the panel
    /// invisible and send events directly to it, without a login service.
    @MainActor static func checkSwitches(_ settings: NSHostingView<SkymraPopover>, model: PanelModel) {
        let panel = NSPanel(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: settings.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.alphaValue = 0
        panel.contentView = settings
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        settings.layoutSubtreeIfNeeded()
        func switches(in view: NSView) -> [NSSwitch] {
            if let control = view as? NSSwitch { return [control] }
            return view.subviews.flatMap { switches(in: $0) }
        }
        func frame(_ control: NSSwitch) -> NSRect { control.convert(control.bounds, to: settings) }
        let controls = switches(in: settings).sorted { frame($0).minY < frame($1).minY }
        let frames = controls.map(frame)
        #if SKYMRA_UPDATES
            precondition(frames.count == 3, "Login and both update preferences must use switches")
        #else
            precondition(frames.count == 1, "Only login is available without updates")
        #endif
        precondition(frames.allSatisfy { $0.maxX == settings.bounds.maxX - 16 && $0.size == frames[0].size })
        precondition(controls.allSatisfy(\.acceptsFirstResponder))

        func clickLabel(_ row: Int) {
            let label = settings.convert(NSPoint(x: 32, y: frames[row].midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: type, location: label, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: panel.windowNumber, context: nil, eventNumber: row + 1, clickCount: 1, pressure: 1)!
                panel.sendEvent(event)
            }
            settings.layoutSubtreeIfNeeded()
        }
        let login = model.login
        clickLabel(0)
        precondition(model.login != login, "Clicking the switch label must toggle its preference")

        #if SKYMRA_UPDATES
            // Request only this process's tree so SwiftUI exposes the offscreen controls.
            var windows: CFTypeRef?
            let app = AXUIElementCreateApplication(getpid())
            precondition(AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success)
            let nodes = (settings.accessibilityChildrenInNavigationOrder() ?? []).map { $0 as AnyObject }
            let toggles = nodes.filter { $0.accessibilityRole?() == .checkBox }
            let titles = ["Open at login", "Check for updates automatically", "Install updates automatically"]
            precondition(toggles.compactMap { $0.accessibilityLabel?() } == titles)
            precondition(nodes.compactMap { $0.accessibilityLabel?() }.filter(titles.contains) == titles)
            let text = nodes.filter { $0.accessibilityRole?() == .staticText }
            precondition(text.compactMap { $0.accessibilityValue?() as String? } == ["Version 1.2.3"])
            precondition(toggles[0].accessibilityPerformPress?() == true && model.login == login)
            clickLabel(2)
            precondition(model.updates.automatic)
            clickLabel(1)
            precondition(!model.updates.checks && model.updates.automatic)
            precondition(!controls[2].acceptsFirstResponder && toggles[2].isAccessibilityEnabled?() == false)
            clickLabel(2)
            precondition(model.updates.automatic, "The disabled install label must ignore clicks")
            _ = toggles[2].accessibilityPerformPress?()
            precondition(model.updates.automatic, "The disabled install switch must ignore accessibility actions")
        #endif
    }

    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        #if SKYMRA_UPDATES
            precondition(Bundle.main.bundleIdentifier?.hasPrefix("test.skymra.popover.") == true)
            NSApp.finishLaunching()
            precondition(UpdateHandoff.refusal(for: .installing) == .skip)
            precondition(UpdateHandoff.refusal(for: .downloaded) == .skip)
            precondition(UpdateHandoff.refusal(for: .notDownloaded) == .dismiss)
            var count = 0
            var handoff = UpdateHandoff(resume: { count += 1 })
            precondition(handoff.authorized)
            handoff.interrupt()
            handoff.interrupt()
            precondition(count == 1 && !handoff.authorized)
        #endif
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
                let light = sample(0, 0, noon.addingTimeInterval((hour - 12) * 3600))
                checkLabels(light, scale: scale)
                checkContrast(light, scale: scale)
            }
        }
        let day = sample(0, 0, noon)
        let night = sample(0, 180, noon)
        precondition(day.sun && !night.sun && day.elevation > 85 && night.elevation < -85)
        let center = CGPoint(x: 75, y: 57)
        let sunrise = SkyLight(sun: true, progress: 0, elevation: -0.8333, enabled: true)
        let low = SkyShadow(light: sunrise, center: center)
        let high = SkyShadow(light: day, center: center)
        let moon = SkyShadow(light: night, center: center)
        precondition(low.offset.height < 0 && high.offset.height > 0)
        precondition(low.offset.width < high.offset.width && high.offset.width < 0)
        precondition(low.radius > high.radius && moon.opacity < high.opacity)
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
        checkSwitches(settings, model: model)
        #if SKYMRA_UPDATES
            let info = ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "1234"]
            precondition(UpdateSettings.versionLabel(info) == "Version 1.2.3")
            precondition(UpdateSettings.versionLabel(["CFBundleShortVersionString": "1.2.0"]) == "Version 1.2.0")
            precondition(UpdateSettings.versionLabel([:]) == "Development build")
            precondition(model.updates.status == nil)
        #endif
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
