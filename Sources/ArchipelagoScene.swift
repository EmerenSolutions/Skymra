import SwiftUI

/// Each state has a pre-rendered Retina image. AppKit caches named bundle
/// resources. No timer, animation or network access is needed for the scene.
struct ArchipelagoScene: View, Equatable {
    let phase: SolarPhase
    let enabled: Bool

    var body: some View {
        if let image = NSImage(named: "Archipelago-" + phase.rawValue + (enabled ? "" : "-Off")) {
            Image(nsImage: image)
                .resizable()
                .accessibilityHidden(true)
        } else {
            Color(red: 0.14, green: 0.18, blue: 0.31)
        }
    }
}
