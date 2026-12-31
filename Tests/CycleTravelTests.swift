import Foundation
import CoreLocation
import Network

private func check(
    _ condition: Bool, _ why: @autoclosure () -> String = "Unexpected result",
    line: UInt = #line
) {
    if !condition {
        print("FAIL  CycleTravelTests.swift line \(line) - \(why())")
        exit(1)
    }
}

// Compile with the offline cycle-travel.sh harness. Module-local
// test doubles shadow the platform services that Travel would otherwise call.
// No live location requests, network monitoring, geocoding or defaults writes.
enum NSApp { static var isActive = false }

final class UserDefaults {
    static let standard = UserDefaults()
    private var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values.removeValue(forKey: key) }
}

protocol CLLocationManagerDelegate: AnyObject {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager)
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation])
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error)
}

final class CLLocationManager {
    static var status: CLAuthorizationStatus = .authorizedAlways
    static var requests = 0
    static weak var current: CLLocationManager?
    private(set) var monitoring = false
    init() { Self.current = self }
    var authorizationStatus: CLAuthorizationStatus { Self.status }
    var desiredAccuracy = 0.0
    weak var delegate: CLLocationManagerDelegate?
    static func significantLocationChangeMonitoringAvailable() -> Bool { true }
    func startMonitoringSignificantLocationChanges() { monitoring = true }
    func stopMonitoringSignificantLocationChanges() { monitoring = false }
    func stopUpdatingLocation() {}
    var onPrompt: () -> Void = { preconditionFailure("Unexpected permission request") }
    func requestWhenInUseAuthorization() { onPrompt() }
    func requestLocation() { Self.requests += 1 }
}

final class NWPathMonitor {
    static var active = 0
    var pathUpdateHandler: ((NWPath) -> Void)?
    func start(queue: DispatchQueue) { Self.active += 1 }
    func cancel() { Self.active -= 1 }
}

@MainActor private enum Geocoder {
    static var requests = 0
    static var beforeReply: (() -> Void)?
    static func label() -> String {
        requests += 1
        beforeReply?()
        return "Test city"
    }
}

struct MKReverseGeocodingRequest {
    struct Result { let addressRepresentations: Address? }
    struct Address { let cityName: String? }
    init?(location: CLLocation) {}
    @MainActor var mapItems: [Result] {
        get async throws { [Result(addressRepresentations: Address(cityName: Geocoder.label()))] }
    }
}

struct CLGeocoder {
    struct Placemark { let locality: String? }
    @MainActor func reverseGeocodeLocation(_ location: CLLocation) async throws -> [Placemark] {
        [Placemark(locality: Geocoder.label())]
    }
}

@main
struct CycleTravelTests {
    struct City {
        let zone: String
        let lat, lon: Double

        init(_ zone: String, _ lat: Double, _ lon: Double) {
            self.zone = zone
            self.lat = lat
            self.lon = lon
        }

        func state(_ date: Date) -> SolarState {
            Solar.state(at: date, latitude: lat, longitude: lon, evening: 3400, night: 1900)
        }

        func checkCurve(_ date: Date) {
            let samples = Solar.curve(on: date, latitude: lat, longitude: lon, evening: 3400, night: 1900)
            let day = Calendar.autoupdatingCurrent.dateInterval(of: .day, for: date)!
            check(samples.count == 145)
            for (i, sample) in samples.enumerated() {
                let t = day.start.addingTimeInterval(day.duration * Double(i) / 144)
                let k = state(t).kelvin ?? 6500
                let expected = (1 / k - 1 / 6500) / (1.0 / 1900 - 1.0 / 6500)
                check(abs(sample - expected) < 1e-8, "Graph disagrees at \(t) in \(zone)")
            }
        }
    }

    static let stockholm = City("Europe/Stockholm", 59.3, 18.1)
    static let saigon = City("Asia/Ho_Chi_Minh", 10.8, 106.7)
    static let newYork = City("America/New_York", 40.7, -74)
    static let lordHowe = City("Australia/Lord_Howe", -31.5, 159.1)
    static let kiritimati = City("Pacific/Kiritimati", 1.9, -157.4)
    static let pagoPago = City("Pacific/Pago_Pago", -14.3, -170.7)
    static let kathmandu = City("Asia/Kathmandu", 27.7, 85.3)

    // Foundation's default is local to this test process. No system time or
    // location is changed. Confirm the graph sees the requested zone.
    static func useZone(_ city: City) {
        NSTimeZone.default = TimeZone(identifier: city.zone)!
        check(Calendar.autoupdatingCurrent.timeZone.identifier == city.zone)
    }

    static func checkDay(_ city: City, _ ymd: String, hours: Double = 24) -> Int {
        useZone(city)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: city.zone)!
        let parts = ymd.split(separator: "-").map { Int($0)! }
        let noon = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))!
        let day = calendar.dateInterval(of: .day, for: noon)!
        check(day.duration == hours * 3600)
        city.checkCurve(noon)

        let rise = city.state(noon).sunrise!, set = city.state(noon).sunset!
        let previousSet = city.state(noon.addingTimeInterval(-86400)).sunset!
        let nextRise = city.state(noon.addingTimeInterval(86400)).sunrise!
        // Independently derive both nights so opposite endpoints of the
        // calendar day need not have the same temperature or night length.
        let dawn = rise.addingTimeInterval(-rise.timeIntervalSince(previousSet) / 3)
        let deep = set.addingTimeInterval(nextRise.timeIntervalSince(set) / 3)
        let start = rise.addingTimeInterval(-1800), end = rise.addingTimeInterval(1800)
        let dusk = set.addingTimeInterval(-1800), evening = set.addingTimeInterval(1800)
        let segments: [(Date, Date, Double, Double)] = [
            (dawn, start, 1900, 3400), (start, end, 3400, 6500),
            (dusk, evening, 6500, 3400), (evening, deep, 3400, 1900),
        ]
        let count = Int(day.duration / 5)
        var last: Double?, maxStep = 0.0, maxMired = 0.0
        for i in 0...count {
            let t = day.start.addingTimeInterval(Double(i * 5))
            let s = city.state(t)
            let k = s.kelvin ?? 6500
            check((1900...6500).contains(k) && s.nextChange > t && s.nextEvent! >= s.nextChange)
            if let (a, b, from, to) = segments.first(where: { $0.0 <= t && t < $0.1 }) {
                let x = t.timeIntervalSince(a) / b.timeIntervalSince(a)
                let weight = 3 * x * x - 2 * x * x * x
                let expected = (1 - weight) / from + weight / to
                check(abs(1 / k - expected) < 1e-12, "Wrong fade at \(t) in \(city.zone)")
                let expectedChange = min(t.addingTimeInterval(5), b)
                // Thirds can have a sub-microsecond rounding difference when
                // converting between Date's reference epoch and Unix time.
                check(
                    abs(s.nextChange.timeIntervalSince(expectedChange)) < 1e-6,
                    "Wrong deadline at \(t) in \(city.zone)")
            } else if t >= end && t < dusk {
                check(s.kelvin == nil && s.nextChange == dusk)
            } else {
                check(k == 1900 && s.nextChange >= t)
            }
            if let last {
                maxStep = max(maxStep, abs(last - k))
                maxMired = max(maxMired, abs(1e6 / last - 1e6 / k))
            }
            last = k
        }
        check(maxStep < 8, "Unexpected step of \(maxStep) K on \(ymd) in \(city.zone)")
        // Follow the scheduler's deadlines directly through both 60-minute fades.
        for anchor in [rise, set] {
            var t = anchor.addingTimeInterval(-1800)
            let finish = anchor.addingTimeInterval(1800)
            var steps = 0
            while t < finish {
                let next = city.state(t).nextChange
                check(next.timeIntervalSince(t) == 5)
                t = next
                steps += 1
            }
            check(steps == 720 && t == finish)
        }
        let metrics = String(format: "%.3f K, %.3f mired", maxStep, maxMired)
        print("\(city.zone) \(ymd) \(hours) h, largest 5 s step \(metrics)")
        return count
    }

    @MainActor static func checkTravel() {
        let instant = ISO8601DateFormatter().date(from: "2026-12-21T00:00:00Z")!
        let now = Date()
        func fix(_ city: City, _ offset: Double, accuracy: Double = 3000) -> CLLocation {
            CLLocation(
                coordinate: .init(latitude: city.lat, longitude: city.lon), altitude: 0,
                horizontalAccuracy: accuracy, verticalAccuracy: -1,
                timestamp: now.addingTimeInterval(offset))
        }
        let manager = CLLocationManager()
        let travel = Travel()
        var received: SolarState?
        travel.onChange = {
            if let lat = travel.latitude, let lon = travel.longitude {
                received = Solar.state(at: instant, latitude: lat, longitude: lon, evening: 3400, night: 1900)
            } else {
                received = nil
            }
        }
        func expect(_ city: City) {
            let actual = received!, expected = city.state(instant)
            check(travel.latitude == city.lat && travel.longitude == city.lon)
            check(actual.kelvin == expected.kelvin && actual.nextChange == expected.nextChange)
            check(actual.sunrise == expected.sunrise && actual.sunset == expected.sunset)
        }
        useZone(stockholm)
        travel.start()
        check(CLLocationManager.requests == 1 && travel.latitude == nil)
        let invalid = [
            fix(saigon, -1501), fix(saigon, 3600), fix(saigon, -800, accuracy: 50001),
            fix(saigon, -700, accuracy: -1), fix(City("", 100, -200), -600),
        ]
        travel.locationManager(manager, didUpdateLocations: invalid)
        check(travel.latitude == nil && !travel.message.isEmpty)
        travel.locationManager(manager, didUpdateLocations: [fix(City("", 59.329, 18.069), -1200)])
        expect(stockholm)
        check(received?.kelvin == 1900 && travel.message.isEmpty)

        // Test in both orders. A zone alone changes labels and local-day
        // boundaries. A coordinate handoff changes the actual UTC schedule.
        let route = [saigon, newYork, kathmandu, kiritimati, pagoPago, lordHowe, stockholm]
        var prior = stockholm
        for (i, city) in route.enumerated() {
            if i.isMultiple(of: 2) {
                useZone(city)
                travel.refresh()
                expect(prior)
                prior.checkCurve(instant)
            }
            let offset = Double(i * 100 - 900)
            travel.locationManager(
                manager,
                didUpdateLocations: [
                    fix(city, offset), fix(prior, offset - 30), fix(prior, offset + 1, accuracy: 60000),
                ])
            expect(city)
            if i == 0 { check(received?.kelvin == nil) }
            city.checkCurve(instant)
            if !i.isMultiple(of: 2) { useZone(city) }
            travel.locationManager(manager, didUpdateLocations: [fix(prior, offset - 1)])
            expect(city)
            check(!travel.message.isEmpty)
            travel.locationManager(manager, didUpdateLocations: [fix(city, offset + 1)])
            expect(city)
            check(travel.message.isEmpty)
            prior = city
        }
        travel.stop()
        travel.locationManager(manager, didUpdateLocations: [fix(saigon, -30)])
        expect(stockholm)

        // Cached fix while offline, then a fresh arrival and permission loss.
        let restart = Travel()
        restart.start()
        check(restart.status == .cached)
        check(restart.latitude == stockholm.lat && restart.longitude == stockholm.lon)
        restart.locationManager(manager, didFailWithError: NSError(domain: "Offline", code: 1))
        check(restart.latitude == stockholm.lat && !restart.message.isEmpty)
        restart.locationManager(manager, didUpdateLocations: [fix(saigon, -10)])
        check(restart.latitude == saigon.lat && restart.message.isEmpty)
        check(restart.status == .available)
        restart.stop()
        check(restart.status == .off)
        restart.start()
        check(restart.status == .cached, "Re-enabled session must confirm a retained fix")
        restart.locationManager(manager, didUpdateLocations: [fix(saigon, -9)])
        check(restart.status == .available)
        CLLocationManager.status = .denied
        check(restart.status == .permissionRequired && !restart.status.permitsSolarTimes, "Suppressed before callback")
        restart.locationManagerDidChangeAuthorization(manager)
        check(restart.latitude == nil && restart.longitude == nil && restart.needsPermission)
        check(UserDefaults.standard.dictionary(forKey: "lastSolarLocation") == nil)
        CLLocationManager.status = .authorizedAlways
        restart.locationManagerDidChangeAuthorization(manager)
        check(restart.latitude == nil && !restart.needsPermission)
        // Simulate frequent out-of-order deliveries while zone and location
        // callbacks arrive independently. Every tenth fix is on the other
        // side of the date line, with the original city still in the batch.
        var source = stockholm
        for i in 0..<500 {
            let destination = i.isMultiple(of: 10) ? kiritimati : (i % 10 == 1 ? pagoPago : route[i % route.count])
            let offset = Double(i * 2 - 1100)
            useZone(i.isMultiple(of: 2) ? source : destination)
            restart.locationManager(
                manager,
                didUpdateLocations: [
                    fix(source, offset - 1), fix(destination, offset), fix(source, offset - 2),
                ])
            check(restart.latitude == destination.lat && restart.longitude == destination.lon)
            check(restart.message.isEmpty)
            let pending = destination.state(instant)
            useZone(destination)
            let settled = destination.state(instant)
            check(pending.kelvin == settled.kelvin && pending.nextChange == settled.nextChange)
            check(pending.sunrise == settled.sunrise && pending.sunset == settled.sunset)
            source = destination
        }
        print("PASS  500 synthetic location batches with independent time zone changes.")

        // A replay at the same timestamp may confirm the current city, never
        // replace it. A duplicate also completes a pending refresh normally.
        let accepted = fix(saigon, -10)
        restart.locationManager(manager, didUpdateLocations: [accepted])
        restart.locationManager(manager, didUpdateLocations: [fix(stockholm, -10)])
        check(restart.latitude == saigon.lat && restart.longitude == saigon.lon)
        restart.locationManager(manager, didUpdateLocations: [accepted])
        check(restart.latitude == saigon.lat && restart.message.isEmpty)
        restart.locationManager(manager, didUpdateLocations: [fix(stockholm, -10), accepted])
        check(restart.latitude == saigon.lat && restart.message.isEmpty)
        restart.stop()

        // Clock skew must not mask a current update, separately delivered,
        // in the same batch, or loaded from the previous process's cache.
        UserDefaults.standard.removeObject(forKey: "lastSolarLocation")
        let skewed = Travel()
        skewed.start()
        let future = fix(stockholm, 90)
        skewed.locationManager(manager, didUpdateLocations: [future])
        check(skewed.latitude == stockholm.lat && skewed.message.isEmpty)
        let restored = Travel()
        restored.start()
        check(restored.latitude == stockholm.lat)
        skewed.locationManager(manager, didUpdateLocations: [fix(kathmandu, -5)])
        check(skewed.latitude == kathmandu.lat && skewed.message.isEmpty)
        skewed.locationManager(manager, didUpdateLocations: [future])
        check(skewed.latitude == kathmandu.lat, "Future replay undid the current fix")
        skewed.stop()
        restored.locationManager(manager, didUpdateLocations: [future, fix(saigon, 0)])
        check(restored.latitude == saigon.lat && restored.longitude == saigon.lon && restored.message.isEmpty)
        let saved = UserDefaults.standard.dictionary(forKey: "lastSolarLocation")!
        check(saved["timestamp"] as? Date == now && saved["lat"] as? Double == saigon.lat)
        // Resetting privacy settings returns to undecided, without a denial.
        // A late failure from a cancelled request must not replace the prompt.
        CLLocationManager.status = .notDetermined
        restored.locationManagerDidChangeAuthorization(manager)
        check(restored.latitude == nil && restored.longitude == nil, "Permission reset kept the old location")
        check(UserDefaults.standard.dictionary(forKey: "lastSolarLocation") == nil)
        let prompt = restored.message
        restored.locationManager(manager, didFailWithError: NSError(domain: "Cancelled", code: 1))
        check(!prompt.isEmpty && restored.message == prompt)
        let requests = CLLocationManager.requests
        CLLocationManager.status = .authorizedAlways
        restored.locationManagerDidChangeAuthorization(manager)
        check(CLLocationManager.requests == requests + 1 && restored.latitude == nil)
        restored.locationManager(manager, didUpdateLocations: [fix(stockholm, -30)])
        check(restored.latitude == stockholm.lat && restored.message.isEmpty)
        restored.stop()
        print("PASS  Equal timestamp conflicts, duplicate refreshes, future fixes, batches and cached clock skew.")
        print(
            "PASS  \(route.count) travel handoffs, stale and invalid fixes, cache, restart, permission loss and recovery."
        )
    }

    @MainActor static func checkPermissionReset() {
        NSApp.isActive = true
        defer { NSApp.isActive = false }
        CLLocationManager.status = .notDetermined
        let travel = Travel()
        let manager = CLLocationManager.current!
        let requests = CLLocationManager.requests
        var prompts = 0
        manager.onPrompt = { prompts += 1 }
        travel.start()
        travel.refresh()
        check(travel.status == .permissionPending)
        check(prompts == 1, "Repeated an outstanding permission request")
        for decision in [CLAuthorizationStatus.denied, .restricted] {
            let before = prompts
            CLLocationManager.status = decision
            travel.locationManagerDidChangeAuthorization(manager)
            check(travel.needsPermission == (decision == .denied))
            check(travel.status == (decision == .denied ? .permissionRequired : .restricted))
            NSApp.isActive = false
            CLLocationManager.status = .notDetermined
            travel.locationManagerDidChangeAuthorization(manager)
            check(prompts == before && !travel.needsPermission, "Prompted while inactive")
            NSApp.isActive = true
            travel.requestPermissionIfNeeded()
            travel.refresh()
            check(prompts == before + 1, "Permission reset after \(decision) must allow exactly one new prompt")
            check(CLLocationManager.requests == requests && !manager.monitoring)
        }
        CLLocationManager.status = .authorizedAlways
        travel.locationManagerDidChangeAuthorization(manager)
        check(CLLocationManager.requests == requests + 1 && manager.monitoring)
        travel.stop()
        print("PASS  Denied and restricted decisions allow a new prompt after a same-process privacy reset.")
    }

    @MainActor static func checkPrivacy() async {
        let defaults = UserDefaults.standard
        let key = "lastSolarLocation"
        let cached: [String: Any] = [
            "lat": stockholm.lat, "lon": stockholm.lon, "city": "Saved city",
            "timestamp": Date().addingTimeInterval(-30),
        ]
        let incoming = CLLocation(latitude: saigon.lat, longitude: saigon.lon)
        let blocked: [CLAuthorizationStatus] = [.denied, .restricted, .notDetermined]
        NSApp.isActive = true  // The fake permission prompt traps on unexpected access.
        defer { NSApp.isActive = false }
        for status in blocked {
            let requests = CLLocationManager.requests
            CLLocationManager.status = status
            defaults.set(cached, forKey: key)
            let disabled = Travel()
            let passive = CLLocationManager.current!
            check(passive.delegate === disabled, "Disabled launch must observe permission changes")
            check(disabled.latitude == nil && defaults.object(forKey: key) == nil, "Disabled launch kept a revoked fix")
            disabled.requestPermissionIfNeeded()
            CLLocationManager.status = .authorizedAlways
            passive.delegate?.locationManagerDidChangeAuthorization(passive)
            check(CLLocationManager.requests == requests && !passive.monitoring && NWPathMonitor.active == 0)

            defaults.set(cached, forKey: key)
            let travel = Travel()
            let manager = CLLocationManager.current!
            check(travel.latitude == nil && defaults.object(forKey: key) != nil, "Authorized offline cache was lost")
            travel.start()
            check(manager.monitoring && travel.place == "Saved city")
            travel.stop()
            check(!manager.monitoring && NWPathMonitor.active == 0 && defaults.object(forKey: key) != nil)
            var changes = 0
            travel.onChange = { changes += 1 }
            CLLocationManager.status = status
            manager.delegate?.locationManagerDidChangeAuthorization(manager)
            check(changes == 1, "The disabled panel must forget the old city and solar times")
            check(travel.latitude == nil && travel.longitude == nil && travel.place != "Saved city")
            check(defaults.object(forKey: key) == nil && !travel.needsPermission && travel.message.isEmpty)
            manager.delegate?.locationManager(manager, didUpdateLocations: [incoming])
            manager.delegate?.locationManager(manager, didFailWithError: NSError(domain: "Cancelled", code: 1))
            CLLocationManager.status = .authorizedAlways
            manager.delegate?.locationManagerDidChangeAuthorization(manager)
            manager.delegate?.locationManager(manager, didUpdateLocations: [incoming])
            check(changes == 1 && defaults.object(forKey: key) == nil && travel.latitude == nil)
            check(CLLocationManager.requests == requests + 1 && !manager.monitoring && NWPathMonitor.active == 0)
            travel.start()
            check(
                travel.latitude == nil && CLLocationManager.requests == requests + 2, "Re-enable reused a revoked fix")
            travel.stop()
        }

        // Deliver the result first, before the authorization notification.
        let travel = Travel()
        let manager = CLLocationManager.current!
        travel.start()
        travel.locationManager(manager, didUpdateLocations: [incoming])
        CLLocationManager.status = .denied
        travel.locationManager(manager, didUpdateLocations: [incoming])
        check(travel.needsPermission && travel.latitude == nil && defaults.object(forKey: key) == nil)
        travel.stop()
        CLLocationManager.status = .authorizedAlways
        travel.start()
        travel.locationManager(manager, didUpdateLocations: [incoming])
        travel.stop()
        await Task { @MainActor in }.value
        check(Geocoder.requests == 0, "Cancelled task sent coordinates to the geocoder")
        Geocoder.beforeReply = { CLLocationManager.status = .denied }
        travel.start()
        travel.locationManager(manager, didUpdateLocations: [incoming])
        await Task { @MainActor in }.value
        check(Geocoder.requests == 1 && travel.needsPermission, "Ignored authorization loss during geocoding")
        check(travel.latitude == nil && travel.place != "Test city" && defaults.object(forKey: key) == nil)
        travel.stop()
        Geocoder.beforeReply = nil
        CLLocationManager.status = .authorizedAlways
        print("PASS  Disabled launch, revocation, reset, re-enable, cancelled requests and late city lookups.")
    }

    @MainActor static func main() async {
        let original = NSTimeZone.default
        defer { NSTimeZone.default = original }
        let days: [(City, String, Double)] = [
            (stockholm, "2026-12-21", 24), (stockholm, "2026-06-21", 24),
            (stockholm, "2026-03-29", 23), (stockholm, "2026-10-25", 25),
            (newYork, "2026-03-08", 23), (newYork, "2026-11-01", 25),
            (lordHowe, "2026-04-05", 24.5), (lordHowe, "2026-10-04", 23.5),
            (saigon, "2026-12-21", 24), (kathmandu, "2026-02-28", 24),
            (kiritimati, "2026-12-31", 24), (pagoPago, "2027-01-01", 24),
        ]
        let total = days.reduce(0) { $0 + checkDay($1.0, $1.1, hours: $1.2) }
        print("PASS  \(days.count) full days, \(total) five-second intervals, 720 deadlines per hourly fade.")
        checkTravel()
        await checkPrivacy()
        checkPermissionReset()
    }
}
