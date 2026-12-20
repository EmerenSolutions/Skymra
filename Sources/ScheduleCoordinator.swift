import Foundation

/// Keeps solar calculations, local event labels and the single update timer
/// independent of the menu and the display helper.
@MainActor
final class ScheduleCoordinator {
    private var eventText: (date: Date, label: String, zone: TimeZone, text: String)?
    private(set) var timer: Timer?
    var onChange: () -> Void = {}

    private var now: Date {
        #if LIFECYCLE_TEST
            TestClock.now
        #else
            Date()
        #endif
    }

    func current(latitude: Double?, longitude: Double?, evening: Int, night: Int) -> SolarState? {
        guard let latitude, let longitude else { return nil }
        return Solar.state(at: now, latitude: latitude, longitude: longitude, evening: evening, night: night)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Keep solar events and the fifteen-minute safety check when blocked.
    /// Only a usable display needs intermediate steps during an active fade.
    func schedule(_ state: SolarState?, fading: Bool) {
        stop()
        let current = now
        var next = current.addingTimeInterval(900)
        if let event = state?.nextEvent { next = min(next, event) }
        if fading, let step = state?.nextChange { next = min(next, step) }
        let delay = max(0.25, next.timeIntervalSince(current))
        let nextTimer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.onChange() }
        }
        if delay > 5 { nextTimer.tolerance = min(1, delay / 10) }
        timer = nextTimer
        RunLoop.main.add(nextTimer, forMode: .common)
    }

    func summary(_ state: SolarState) -> String {
        guard let event = state.nextEvent else { return state.nextLabel }
        let zone = TimeZone.current
        if let eventText, eventText.date == event, eventText.label == state.nextLabel, eventText.zone == zone {
            return eventText.text
        }
        let time = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: event)
        let text = state.nextLabel + String(format: " at %02d:%02d", time.hour ?? 0, time.minute ?? 0)
        eventText = (event, state.nextLabel, zone, text)
        return text
    }
}
