import Foundation

enum SolarPhase: String, CaseIterable {
    case dawn = "Dawn", daylight = "Daylight", evening = "Evening", night = "Night"
}

/// Consecutive observed solar crossings bracket the actual day or night,
/// including nights that straddle midnight or a clock change.
struct SkyArc: Equatable {
    let start: Date
    let end: Date
    let sun: Bool

    func progress(_ now: Date) -> Double? {
        guard now >= start, now < end else { return nil }
        return now.timeIntervalSince(start) / end.timeIntervalSince(start)
    }
}

struct SolarState {
    let arc: SkyArc?
    let kelvin: Double?  // precise solar curve
    /// Keep the curve continuous while matching the helper's restoration threshold.
    var displayTarget: Double? { kelvin.flatMap { Solar.restoresDisplay($0) ? nil : $0 } }
    let phase: SolarPhase
    let nextChange: Date
    let nextEvent: Date?  // nil when the label describes a continuous state
    let nextLabel: String
    let sunrise: Date?
    let sunset: Date?
}

enum Solar {
    private static let day = 86_400.0
    private static let epoch = 946_728_000.0  // J2000 at noon UTC
    private static let rad = Double.pi / 180
    private static let turn = 2 * Double.pi
    private static let horizon = sin(-0.8333 * rad)
    private static let neutral = 6500.0
    private static let warmest = 1900.0

    /// The helper receives three decimals. Treat the last tenth of a kelvin
    /// as native before sending a target, so the panel cannot show an active
    /// adjustment after the helper has restored the display.
    static func restoresDisplay(_ kelvin: Double) -> Bool {
        (kelvin * 1000).rounded() >= (neutral - 0.1) * 1000
    }

    /// Compute the display target and next wakeup. A fade needs intermediate
    /// updates even when the next user-visible solar event is hours away.
    static func state(
        at date: Date, latitude: Double, longitude: Double,
        evening: Int, night: Int
    ) -> SolarState {
        let plan = Plan(
            center: date, latitude: latitude, longitude: longitude,
            evening: evening, night: night)
        let now = date.timeIntervalSince1970
        let position = plan.position(at: now)
        // Keep internal rechecks separate from actual events shown in the menu.
        let event = position.next.map { Date(timeIntervalSince1970: $0.time) }
        let deadline = event ?? date.addingTimeInterval(6 * 3600)
        return SolarState(
            arc: plan.arc,
            kelvin: position.value >= neutral ? nil : position.value,
            phase: position.phase,
            nextChange: position.moving ? min(deadline, date.addingTimeInterval(5)) : deadline,
            nextEvent: event, nextLabel: position.next?.label ?? plan.fallbackLabel,
            sunrise: plan.sunrise, sunset: plan.sunset)
    }

    /// Returns 145 evenly spaced samples including both local midnights.
    /// Reciprocal temperature maps neutral to zero and maximum warmth to one.
    /// The interval follows the local calendar, including 23- and 25-hour days.
    static func curve(
        on date: Date, latitude: Double, longitude: Double,
        evening: Int, night: Int
    ) -> [Double] {
        let interval =
            Calendar.autoupdatingCurrent.dateInterval(of: .day, for: date)
            ?? DateInterval(start: date, duration: day)
        let plan = Plan(
            center: interval.start.addingTimeInterval(interval.duration / 2),
            latitude: latitude, longitude: longitude, evening: evening, night: night)
        return (0...144).map { i in
            let t = interval.start.timeIntervalSince1970 + interval.duration * Double(i) / 144
            let k = plan.position(at: t).value
            return (1 / k - 1 / neutral) / (1 / warmest - 1 / neutral)
        }
    }

    private struct Anchor {
        let time: Double
        let value: Double
        let label: String
        let phase: SolarPhase  // Starts at this anchor, even when adjacent targets are equal.

        init(_ time: Double, _ value: Double, _ label: String, _ phase: SolarPhase) {
            self.time = time
            self.value = value
            self.label = label
            self.phase = phase
        }
    }

    private struct Plan {
        var arc: SkyArc?
        var sunrise: Date?
        var sunset: Date?
        private let fallback: Double
        private let fallbackPhase: SolarPhase
        let fallbackLabel: String
        private var anchors: [Anchor] = []

        init(center: Date, latitude: Double, longitude: Double, evening: Int, night: Int) {
            let now = center.timeIntervalSince1970
            let e = min(neutral, max(warmest, Double(evening)))
            let n = min(e, max(warmest, Double(night)))
            guard latitude.isFinite, longitude.isFinite, abs(latitude) <= 90, abs(longitude) <= 180 else {
                fallback = neutral
                fallbackPhase = .daylight
                fallbackLabel = "Location unavailable"
                return
            }
            let observer = Observer(lat: latitude, lon: longitude)
            let daylight = observer.daylight(now)
            fallback = daylight ? neutral : n
            fallbackPhase = daylight ? .daylight : .night
            fallbackLabel = daylight ? "Polar day" : "Polar night"
            // Actual solar midnights also work when the Mac's time zone is still set to the last city.
            let noon = observer.apparentDay(now).rounded()
            var a = observer.transit(noon - 2.5)
            var light = observer.daylight(a)
            var edges: [(time: Double, rising: Bool)] = []
            for i in -4...5 {
                let b = observer.transit(noon + Double(i) / 2)
                let nextLight = observer.daylight(b)
                if light != nextLight {
                    let t = observer.crossing(a, b, startedLight: light)
                    edges.append((t, nextLight))
                    if i == 0 || i == 1 {
                        let event = Date(timeIntervalSince1970: t)
                        if nextLight { sunrise = event } else { sunset = event }
                    }
                }
                a = b
                light = nextLight
            }
            if let i = edges.firstIndex(where: { $0.time > now }), i > 0 {
                arc = SkyArc(
                    start: Date(timeIntervalSince1970: edges[i - 1].time),
                    end: Date(timeIntervalSince1970: edges[i].time), sun: edges[i - 1].rising)
            }
            for (i, event) in edges.enumerated() {
                let t = event.time
                // A missing distant edge means polar day/night. Cap either ramp at eight hours.
                let before = i == 0 ? day : min(day, t - edges[i - 1].time)
                let after = i + 1 == edges.count ? day : min(day, edges[i + 1].time - t)
                // Compress overlapping ramps on exceptionally short days and nights.
                let half = min(1800, before / 4, after / 4)
                if event.rising {
                    anchors.append(Anchor(t - before / 3, n, "Dawn fade", .dawn))
                    anchors.append(Anchor(t - half, e, "\(Int(e)) K", .dawn))
                    anchors.append(Anchor(t + half, neutral, "Neutral", .daylight))
                } else {
                    anchors.append(Anchor(t - half, neutral, "Evening fade", .evening))
                    anchors.append(Anchor(t + half, e, "\(Int(e)) K", .evening))
                    anchors.append(Anchor(t + after / 3, n, "\(Int(n)) K", .night))
                }
            }
        }

        /// Interpolates reciprocal temperature between solar events. Equal targets
        /// still advance the phase without requiring intermediate fade updates.
        func position(at time: Double) -> (value: Double, moving: Bool, next: Anchor?, phase: SolarPhase) {
            guard let i = anchors.firstIndex(where: { $0.time > time }) else {
                return (anchors.last?.value ?? fallback, false, nil, anchors.last?.phase ?? fallbackPhase)
            }
            let end = anchors[i]
            guard i > 0 else { return (end.value, false, end, fallbackPhase) }
            let start = anchors[i - 1]
            guard start.value != end.value else { return (start.value, false, end, start.phase) }
            if time == start.time { return (start.value, true, end, start.phase) }
            let f = (time - start.time) / (end.time - start.time)
            let eased = f * f * (3 - 2 * f)
            let k = 1 / ((1 - eased) / start.value + eased / end.value)
            return (min(neutral, max(warmest, k)), true, end, start.phase)
        }
    }

    private struct Observer {
        let sinLat: Double
        let cosLat: Double
        let east: Double

        init(lat: Double, lon: Double) {
            sinLat = sin(lat * rad)
            cosLat = cos(lat * rad)
            east = lon / 360
        }

        // US Naval Observatory approximate solar coordinates and equation of time.
        // https://aa.usno.navy.mil/faq/sun_approx
        private func sun(_ t: Double) -> (phase: Double, sinDeclination: Double) {
            let d = (t - epoch) / day
            let g = (357.529 + 0.98560028 * d) * rad
            let q = (280.459 + 0.98564736 * d) * rad
            let longitude = q + (1.915 * sin(g) + 0.020 * sin(2 * g)) * rad
            let obliquity = (23.439 - 0.00000036 * d) * rad
            let ra = atan2(cos(obliquity) * sin(longitude), cos(longitude))
            let correction = (q - ra).remainder(dividingBy: turn) / turn
            return (d + east + correction, sin(obliquity) * sin(longitude))
        }

        func apparentDay(_ time: Double) -> Double { sun(time).phase }

        func transit(_ phase: Double) -> Double {
            var t = epoch + (phase - east) * day
            for _ in 0..<2 { t += (phase - apparentDay(t)) * day }
            return t
        }

        func daylight(_ time: Double) -> Bool {
            let (phase, s) = sun(time)
            return sinLat * s + cosLat * sqrt(1 - s * s) * cos(phase * turn) >= horizon
        }

        // Bisect the crossing in UTC. This avoids an acos domain failure at polar latitudes.
        func crossing(_ start: Double, _ end: Double, startedLight: Bool) -> Double {
            var low = start, high = end
            for _ in 0..<18 {
                let mid = (low + high) / 2
                if daylight(mid) == startedLight { low = mid } else { high = mid }
            }
            return ((low + high) / 2).rounded()
        }
    }
}
