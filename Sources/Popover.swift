import Combine
import Foundation
#if !LIFECYCLE_TEST
    import AppKit
    import SwiftUI
#endif

/// The switch records user intent. Only the helper can confirm restoration.
enum RestorationState { case idle, active, restoring, confirmed, failed }

@MainActor
final class PanelModel: ObservableObject {
    #if SKYMRA_UPDATES
        let updates = UpdateDriver(hostBundle: .main, delegate: nil)
    #endif
    /// @Published emits before assignment. Deliver each switch change after
    /// assignment so even consecutive Off and On requests observe both states.
    @Published var enabled = true {
        didSet { if enabled != oldValue { onEnabledChange(enabled) } }
    }
    var onEnabledChange: (Bool) -> Void = { _ in }
    @Published var restoration: RestorationState = .restoring

    var displayLabel: String {
        switch restoration {
        case .restoring: return "Restoring…"
        case .failed: return "Check display"
        case .active where !enabled: return "Restoring…"
        case .idle, .active, .confirmed: return enabled ? "Neutral" : "Off"
        }
    }

    var detail: String {
        switch restoration {
        case .restoring: return "Restoring display settings"
        case .failed: return "Display settings unconfirmed"
        case .active where !enabled: return "Restoring display settings"
        case .confirmed: return enabled ? next : "Display settings restored"
        case .idle, .active: return enabled ? next : "No Skymra adjustments"
        }
    }

    #if !LIFECYCLE_TEST
        let access = MCPAccess()
    #endif
    @Published var login = true
    @Published var settingsVisible = false
    @Published var evening = 3400
    @Published var night = 1900
    @Published var place = "Locating…"
    @Published var kelvin: Int?
    @Published var phase: SolarPhase = .daylight
    @Published var next = ""
    @Published var sky: SkyLight?
    @Published var sunrise: Date?
    @Published var sunset: Date?
    @Published var message = ""
    @Published var actionTitle = ""
    var action: () -> Void = {}
}

#if !LIFECYCLE_TEST
    /// Preserve the checkbox's clickable label and disabled tint. Only the
    /// switch should receive keyboard focus or appear in VoiceOver.
    private struct SettingsSwitch: View {
        let title: String
        @Binding var isOn: Bool

        var body: some View {
            HStack {
                Button(title) { isOn.toggle() }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                Toggle(title, isOn: $isOn)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .frame(minHeight: 34)
        }
    }

    #if SKYMRA_UPDATES
        struct UpdateSettings: View {
            @ObservedObject var driver: UpdateDriver

            static func versionLabel(_ info: [String: Any]) -> String {
                guard let version = info["CFBundleShortVersionString"] as? String else { return "Development build" }
                return "Version \(version)"
            }

            var body: some View {
                SettingsSwitch(title: "Check for updates automatically", isOn: $driver.checks)
                SettingsSwitch(title: "Install updates automatically", isOn: $driver.automatic)
                    .disabled(!driver.checks)
                VStack(alignment: .leading, spacing: 8) {
                    Button("Check for Updates…") { driver.check() }
                        .disabled(driver.busy)
                    Text(Self.versionLabel(Bundle.main.infoDictionary ?? [:]))
                        .font(.caption).foregroundStyle(.secondary)
                    if let status = driver.status {
                        Text(status).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    #endif

    private func clockTime(_ date: Date) -> String {
        let time = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }

    /// Use the same 336 x 175 coordinate space as the artwork. Stable row
    /// centers keep a changing temperature or a longer place name from
    /// moving the shadows while the menu is open.
    struct SkyShadow: ViewModifier {
        let offset: CGSize
        let radius: Double
        let opacity: Double

        init(light: SkyLight?, center: CGPoint) {
            let sun = light?.sun ?? true
            let low = 1 - (light?.height ?? 1)
            let dx = center.x - (light?.x ?? 232)
            let dy = center.y - (light?.y ?? 28)
            let distance = max(1, hypot(dx, dy))
            let reach = (0.77 + 1.75 * low) * (sun ? 1 : 0.5)
            offset = CGSize(width: reach * dx / distance, height: reach * dy / distance)
            radius = 1.25 + low
            opacity = sun ? 0.54 : 0.26
        }

        func body(content: Content) -> some View {
            content.shadow(color: .black.opacity(opacity), radius: radius, x: offset.width, y: offset.height)
        }
    }

    @MainActor
    struct SkymraPopover: View {
        @ObservedObject var model: PanelModel
        @Environment(\.colorSchemeContrast) private var contrast

        private var reading: some View {
            Group {
                if model.enabled, let k = model.kelvin {
                    let digits = String(k)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(digits)
                            .monospacedDigit()
                            .tracking(-1)
                        Text("K")
                            .font(.system(size: 21))
                    }
                    .accessibilityRepresentation { Text("Target \(digits) kelvin") }
                } else {
                    Text(model.displayLabel).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: 166, alignment: .leading)
                }
            }
            .font(.system(size: 37, weight: .regular))
        }

        var body: some View {
            VStack(spacing: 0) {
                if model.settingsVisible {
                    settings
                } else {
                    hero(contrast: contrast)
                    overview
                }
            }
            .font(.system(size: 13))
            .frame(width: 336)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(nsColor: .windowBackgroundColor))
        }

        /// Only Increase Contrast needs extra backing behind the labels.
        /// Keep it within eight points of the text column so the water stays clear.
        func heroBackground(contrast: ColorSchemeContrast) -> some View {
            Group {
                if let sky = model.sky { ArchipelagoScene(light: sky).equatable() } else { Color.clear }
            }
            .frame(width: 336, height: 175)
            .clipped()
            .accessibilityHidden(true)
            .overlay(alignment: .topLeading) {
                if contrast == .increased {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.black.opacity(0.62))
                        .frame(width: 182, height: 78)
                        .padding(9)
                }
            }
        }

        func hero(contrast: ColorSchemeContrast) -> some View {
            heroBackground(contrast: contrast)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5) {
                            Image(systemName: "location.fill")
                                .font(.system(size: 11))
                                .accessibilityHidden(true)
                            Text(model.place)
                                .help(model.place)
                            if model.enabled && (!model.next.isEmpty || model.kelvin != nil) {
                                Text("·").accessibilityHidden(true)
                                Text(model.phase.rawValue)
                                    .fixedSize()
                            }
                        }
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: 166, alignment: .leading)
                        .modifier(SkyShadow(light: model.sky, center: CGPoint(x: 86, y: 25)))
                        reading.modifier(SkyShadow(light: model.sky, center: CGPoint(x: 75, y: 57)))
                    }
                    .foregroundStyle(.white)
                    .padding(.leading, 17)
                    .padding(.top, 17)
                }
        }

        private var overview: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Skymra").font(.system(size: 14, weight: .semibold))
                        if !model.detail.isEmpty {
                            Text(model.detail)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    Toggle("Skymra", isOn: $model.enabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .accessibilityLabel("Automatic warmth")
                        .accessibilityHint(model.detail)
                        .help("Turn automatic warmth on or off")
                }
                .padding(.top, 14)
                .padding(.bottom, 13)
                feedback
                Divider()
                HStack(spacing: 17) {
                    if let sunrise = model.sunrise {
                        solarTime("Sunrise", date: sunrise, symbol: "sunrise")
                    }
                    if let sunset = model.sunset {
                        solarTime("Sunset", date: sunset, symbol: "sunset")
                    }
                    Spacer(minLength: 0)
                    Button {
                        model.settingsVisible = true
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 16))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(PanelButton())
                    .keyboardShortcut(",", modifiers: .command)
                    .accessibilityLabel("Settings")
                    .help("Settings")
                    .padding(.trailing, -5)
                }
                .foregroundStyle(.secondary)
                .frame(minHeight: 43)
            }
            .padding(.horizontal, 16)
        }

        private func solarTime(_ name: String, date: Date, symbol: String) -> some View {
            let time = clockTime(date)
            return HStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 14))
                Text(time).font(.system(size: 12)).monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue(time)
            .help("\(name) at \(time)")
        }

        @ViewBuilder private var feedback: some View {
            if !model.message.isEmpty || !model.actionTitle.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    if !model.message.isEmpty {
                        Text(model.message)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !model.actionTitle.isEmpty {
                        Button(model.actionTitle, action: model.action).buttonStyle(.link)
                    }
                }
                .padding(.bottom, 13)
            }
        }

        private var settings: some View {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Button {
                        model.settingsVisible = false
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                            Text("Skymra")
                        }
                        .padding(.horizontal, 6)
                        .frame(minHeight: 26)
                    }
                    .foregroundStyle(Color.accentColor)
                    .buttonStyle(PanelButton())
                    .padding(.leading, -6)
                    .accessibilityLabel("Back to Skymra")
                    .keyboardShortcut(.cancelAction)
                    Spacer()
                    MCPSavedAccessMenu(access: model.access)
                    Text("Settings")
                        .font(.system(size: 14, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                }
                VStack(spacing: 16) {
                    temperature("Evening", value: $model.evening, limits: 3000...5000)
                    temperature("Night", value: $model.night, limits: 1900...3000)
                }
                .padding(.vertical, 16)
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    SettingsSwitch(title: "Open at login", isOn: $model.login)
                    #if SKYMRA_UPDATES
                        UpdateSettings(driver: model.updates)
                    #endif
                }
                .padding(.vertical, 6)
                feedback
                Divider()
                MCPAccessList(access: model.access)
                Button {
                    NSApp.terminate(nil)
                } label: {
                    HStack {
                        Text("Quit Skymra")
                        Spacer()
                        Text("⌘Q").foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 5)
                    .frame(minHeight: 29)
                }
                .buttonStyle(PanelButton())
                .padding(.horizontal, -5)
                .padding(.top, 6)
                .keyboardShortcut("q", modifiers: .command)
            }
            .padding(.horizontal, 16)
            .padding(.top, 13)
            .padding(.bottom, 9)
        }

        private func temperature(_ label: String, value: Binding<Int>, limits: ClosedRange<Double>) -> some View {
            VStack(spacing: 7) {
                HStack {
                    Text(label)
                    Spacer()
                    Text("\(value.wrappedValue.formatted(.number.grouping(.never))) K")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
                Slider(
                    value: Binding(
                        get: { Double(value.wrappedValue) },
                        set: { value.wrappedValue = Int($0.rounded()) }),
                    in: limits, step: 100
                )
                .accessibilityLabel("\(label) temperature")
                .accessibilityValue("\(value.wrappedValue) kelvin")
            }
        }
    }

    private struct PanelButton: ButtonStyle {
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .contentShape(Rectangle())
                .background(
                    .primary.opacity(configuration.isPressed ? 0.13 : hovering ? 0.07 : 0),
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .onHover { hovering = $0 }
        }
    }
#endif
