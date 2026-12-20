import Foundation

// swiftc -O Sources/Solar.swift Tests/SolarTests.swift -o <temporary location>
@main
struct SolarTests {
    static func main() {
        let iso = ISO8601DateFormatter()
        func at(_ text: String) -> Date { iso.date(from: text)! }
        func state(_ date: Date, _ lat: Double = 59.33, _ lon: Double = 18.07) -> SolarState {
            Solar.state(at: date, latitude: lat, longitude: lon, evening: 3400, night: 1900)
        }
        let summer = at("2026-06-21T12:00:00Z")
        let winter = at("2026-12-21T12:00:00Z")
        precondition(!Solar.restoresDisplay(6499.8994) && Solar.restoresDisplay(6499.8996))
        let fixtures: [(Date, Double, Double, String, String)] = [
            (winter, 59.33, 18.07, "2026-12-21T07:43:00Z", "2026-12-21T13:48:00Z"),
            (summer, 59.33, 18.07, "2026-06-21T01:31:00Z", "2026-06-21T20:08:00Z"),
            (winter, 10.78, 106.7, "2026-12-20T23:06:00Z", "2026-12-21T10:36:00Z"),
        ]
        for (day, lat, lon, referenceRise, referenceSet) in fixtures {
            func here(_ t: Date) -> SolarState { state(t, lat, lon) }
            let today = here(day)
            let rise = today.sunrise!, set = today.sunset!
            precondition(abs(rise.timeIntervalSince(at(referenceRise))) < 240)
            precondition(abs(set.timeIntervalSince(at(referenceSet))) < 240)
            let noon = rise.addingTimeInterval(set.timeIntervalSince(rise) / 2)
            precondition(here(noon).kelvin == nil)
            precondition(here(noon).nextChange == set.addingTimeInterval(-1800))
            precondition(here(set.addingTimeInterval(-1800)).kelvin == nil)
            precondition(here(set.addingTimeInterval(1800)).kelvin == 3400)
            precondition(here(rise.addingTimeInterval(1800)).kelvin == nil)
            // The final fraction of a degree is already a native restore in the engine.
            precondition(here(rise.addingTimeInterval(1795)).displayTarget == nil)
            precondition(here(set.addingTimeInterval(-1795)).displayTarget == nil)
            precondition(here(rise.addingTimeInterval(1780)).displayTarget != nil)
            precondition(here(rise.addingTimeInterval(-1800)).kelvin == 3400)
            let half = 1.0 / (0.5 / 6500.0 + 0.5 / 3400.0)
            precondition(abs(here(set).kelvin! - half) < 0.001)
            precondition(abs(here(rise).kelvin! - half) < 0.001)
            precondition(here(set).nextChange == set.addingTimeInterval(5))
            precondition(here(set.addingTimeInterval(1798)).nextChange == set.addingTimeInterval(1800))
            let nextRise = here(day.addingTimeInterval(86400)).sunrise!
            let third = nextRise.timeIntervalSince(set) / 3
            let deep = here(set.addingTimeInterval(third + 1))
            precondition(deep.kelvin == 1900 && deep.nextLabel == "Dawn fade")
            precondition(abs(deep.nextChange.timeIntervalSince(nextRise) + third) < 0.01)
            precondition(here(nextRise.addingTimeInterval(-third + 60)).kelvin! > 1900)
            // Use the scheduler's actual fractional deadlines for exact boundary checks.
            let nightStart = here(set.addingTimeInterval(1800)).nextEvent!
            precondition(abs(nightStart.timeIntervalSince(set) - third) < 0.01)
            let boundaries: [(Date, SolarPhase, SolarPhase)] = [
                (set.addingTimeInterval(-1800), .daylight, .evening),
                (nightStart, .evening, .night),
                (deep.nextEvent!, .night, .dawn),
                (nextRise.addingTimeInterval(1800), .dawn, .daylight),
            ]
            for (boundary, before, after) in boundaries {
                for (offset, phase) in [(-1.0, before), (0.0, after), (1.0, after)] {
                    let t = boundary.addingTimeInterval(offset)
                    precondition(here(t).phase == phase)
                    precondition(
                        Solar.state(
                            at: t, latitude: lat, longitude: lon,
                            evening: 3000, night: 3000
                        ).phase == phase)
                }
            }
            precondition(here(set).phase == .evening && here(rise).phase == .dawn)
            print("Sunrise and sunset at \(lat), \(lon)  \(iso.string(from: rise))  \(iso.string(from: set))")
        }
        // A short summer night compresses both fades to less than an hour.
        func shortNight(_ date: Date) -> SolarState { state(date, 65.5, 18.07) }
        let shortSet = shortNight(summer).sunset!
        let shortRise = shortNight(summer.addingTimeInterval(86400)).sunrise!
        let duration = shortRise.timeIntervalSince(shortSet)
        precondition(duration > 0 && duration < 7200)
        let dusk = shortSet.addingTimeInterval(-duration / 4)
        let morning = shortRise.addingTimeInterval(duration / 4)
        precondition(shortNight(dusk.addingTimeInterval(-1)).phase == .daylight)
        precondition(shortNight(dusk).phase == .evening)
        precondition(shortNight(shortSet.addingTimeInterval(duration / 2)).phase == .night)
        precondition(shortNight(morning.addingTimeInterval(-1)).phase == .dawn)
        precondition(shortNight(morning).phase == .daylight)
        let polarDay = state(summer, 78.22, 15.65)
        let polarNight = state(winter, 78.22, 15.65)
        precondition(polarDay.kelvin == nil && polarNight.kelvin == 1900)
        precondition(polarDay.phase == .daylight && polarNight.phase == .night)
        precondition(polarDay.nextEvent == nil && polarDay.nextLabel == "Polar day")
        precondition(polarNight.nextEvent == nil && polarNight.nextLabel == "Polar night")
        precondition(state(winter, -90, 0).nextLabel == "Polar day")
        precondition(state(summer, -90, 0).nextLabel == "Polar night")
        precondition(state(summer, .nan, 0).nextLabel == "Location unavailable")
        precondition(
            Solar.state(
                at: winter, latitude: 78.22, longitude: 15.65,
                evening: 6500, night: 6500
            ).phase == .night)
        precondition(polarDay.sunset == nil && polarNight.sunrise == nil)
        precondition(state(winter, -90, 0).kelvin == nil && state(summer, -90, 0).kelvin == 1900)
        precondition(state(summer, .nan, 0).kelvin == nil)
        precondition(state(winter).kelvin != state(winter, 10.78, 106.7).kelvin)
        precondition(state(summer, 0, -180).sunset == state(summer, 0, 180).sunset)
        let late = at("2026-12-21T22:00:00Z")
        precondition(
            Solar.state(
                at: late, latitude: 59.33, longitude: 18.07,
                evening: 3800, night: 1000
            ).kelvin == 1900)
        precondition(
            Solar.state(
                at: late, latitude: 59.33, longitude: 18.07,
                evening: 3800, night: 2400
            ).kelvin == 2400)
        for day in [winter, summer, at("2026-03-29T12:00:00Z"), at("2026-10-25T12:00:00Z")] {
            let curve = Solar.curve(on: day, latitude: 59.33, longitude: 18.07, evening: 3400, night: 1900)
            precondition(curve.count == 145 && curve.allSatisfy { (0...1).contains($0) })
            let period = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: day)!
            for i in stride(from: 0, through: 144, by: 3) {
                let t = period.start.addingTimeInterval(period.duration * Double(i) / 144)
                let k = state(t).kelvin ?? 6500
                let expected = (1 / k - 1 / 6500) / (1.0 / 1900 - 1.0 / 6500)
                precondition(abs(curve[i] - expected) < 1e-8)
            }
        }
        let start = ProcessInfo.processInfo.systemUptime
        let count = 365 * 10
        for i in 0..<count {
            let t = summer.addingTimeInterval(Double(i) * 8640)
            let position = state(t, [59.33, 66.6, 69.65, -77.8, 89.99][i % 5], 18.07)
            precondition(position.nextChange > t)
            if let event = position.nextEvent {
                precondition(event >= position.nextChange)
            } else {
                precondition(position.nextLabel == (position.phase == .daylight ? "Polar day" : "Polar night"))
                precondition(position.nextChange == t.addingTimeInterval(6 * 3600))
            }
            precondition((1900...6500).contains(position.kelvin ?? 6500))
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("PASS  Solar events, phase boundaries, ramps, polar conditions, travel, DST and limits.")
        print("\(count) schedule evaluations in \(Int(elapsed * 1000)) ms")
    }
}
