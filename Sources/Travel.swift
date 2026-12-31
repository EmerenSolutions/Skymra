import AppKit
import CoreLocation
import MapKit
import Network

/// One local, coarse fix. A city label is optional and never affects solar timing.
@MainActor
final class Travel: NSObject, @preconcurrency CLLocationManagerDelegate {
    var onChange: () -> Void = {}
    private(set) var latitude: Double?
    private(set) var longitude: Double?
    private(set) var place = "Locating…"
    private(set) var message = ""
    private(set) var needsPermission = false

    private let cacheKey = "lastSolarLocation"
    private let manager = CLLocationManager()
    private var running = false
    private var monitoring = false
    private var requestedPermission = false
    private var pending = false
    private var lastRequest = Date.distantPast
    private var lastFix = Date.distantPast
    private var hasCurrentFix = false

    /// A retained fix stays cached across Off until this session confirms
    /// it. Authorization can change before the delegate callback arrives.
    var status: LocationStatus {
        guard running else { return .off }
        switch manager.authorizationStatus {
        case .notDetermined: return .permissionPending
        case .denied: return .permissionRequired
        case .restricted: return .restricted
        case .authorizedAlways:
            guard latitude != nil, longitude != nil else { return .unavailable }
            return hasCurrentFix ? .available : .cached
        @unknown default: return .unavailable
        }
    }

    private var city: String?
    private var network: NWPathMonitor?
    private var retry: Task<Void, Never>?
    private var nameRequest: Task<Void, Never>?

    /// Listen for permission changes even when Skymra launches or stays off.
    /// The delegate alone does not request a location or prompt for access.
    override init() {
        super.init()
        manager.delegate = self
        refresh()
    }

    func start() {
        guard !running else { return }
        running = true
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        let monitor = NWPathMonitor()
        network = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, self.running,
                    Date().timeIntervalSince(self.lastRequest) > 60 || !self.message.isEmpty
                else { return }
                self.refresh()
            }
        }
        monitor.start(queue: .main)
        refresh()
    }

    func stop() {
        running = false
        hasCurrentFix = false
        requestedPermission = false
        lastRequest = .distantPast
        network?.cancel()
        network = nil
        stopRequests()
        refresh()
    }

    private func stopRequests() {
        retry?.cancel()
        retry = nil
        nameRequest?.cancel()
        nameRequest = nil
        manager.stopUpdatingLocation()
        if monitoring { manager.stopMonitoringSignificantLocationChanges() }
        monitoring = false
        pending = false
    }

    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestPermissionIfNeeded() {
        guard running, manager.authorizationStatus == .notDetermined,
            NSApp.isActive, !requestedPermission
        else { return }
        requestedPermission = true
        manager.requestWhenInUseAuthorization()
    }

    /// Checks permission before reusing a cached location. Losing authorization
    /// clears the stored fix, while a temporary lookup failure allows offline use.
    func refresh() {
        let access = manager.authorizationStatus
        guard running else {
            if access != .authorizedAlways {
                let hadFix = latitude != nil
                clearLocation()
                message = ""
                if hadFix { onChange() }
            }
            return
        }
        switch access {
        case .notDetermined:
            // Resetting privacy permissions can skip the denied state.
            clearLocation()
            message = "Allow approximate location to follow the sun."
            onChange()
            requestPermissionIfNeeded()
        case .authorizedAlways:
            if latitude == nil { loadLastFix() }
            if needsPermission || place == "Location unavailable" || requestedPermission {
                requestedPermission = false
                needsPermission = false
                if latitude == nil {
                    place = "Locating…"
                    message = ""
                }
                onChange()
            }
            if !monitoring && CLLocationManager.significantLocationChangeMonitoringAvailable() {
                monitoring = true
                manager.startMonitoringSignificantLocationChanges()
            }
            guard !pending, abs(lastRequest.timeIntervalSinceNow) > 5 else { return }
            pending = true
            lastRequest = Date()
            manager.requestLocation()
            schedule(after: 45)
        case .denied, .restricted:
            requestedPermission = false
            clearLocation()
            needsPermission = access == .denied
            message =
                needsPermission ? "Allow Skymra in Location Services." : "Location access is restricted on this Mac."
            onChange()
        @unknown default:
            clearLocation()
            message = "Unable to verify location access."
            onChange()
        }
    }

    private func clearLocation() {
        if running { stopRequests() }
        latitude = nil
        longitude = nil
        city = nil
        hasCurrentFix = false
        lastFix = .distantPast
        lastRequest = .distantPast
        if UserDefaults.standard.object(forKey: cacheKey) != nil {
            UserDefaults.standard.removeObject(forKey: cacheKey)
        }
        place = "Location unavailable"
        needsPermission = false
    }

    private func schedule(after seconds: UInt64) {
        retry?.cancel()
        retry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) } catch { return }
            guard let self, self.acceptsResults() else { return }
            if self.pending {
                self.manager.stopUpdatingLocation()
                self.unavailable()
            } else {
                self.refresh()
            }
        }
    }

    private func unavailable() {
        hasCurrentFix = false
        pending = false
        if latitude == nil {
            place = "Waiting for location"
            message = "Check Wi-Fi. Skymra will retry automatically."
        } else {
            message = "Using the last known location. Retrying automatically."
        }
        schedule(after: latitude == nil ? 300 : 1800)
        onChange()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        refresh()
    }

    /// A queued result can arrive before the authorization change notification.
    private func acceptsResults() -> Bool {
        guard manager.authorizationStatus == .authorizedAlways else {
            refresh()
            return false
        }
        return running
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if acceptsResults() { unavailable() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard acceptsResults() else { return }
        let now = Date()
        // A fast clock is tolerated only when we have no recent current fix.
        // Replaying the same future report cannot undo a clock correction.
        let oldest = now.addingTimeInterval(-1500)
        let latest = (oldest...now).contains(lastFix) ? now : now.addingTimeInterval(120)
        // Reduced-accuracy results can be 20 minutes old. A repeated fix can
        // confirm the cached city, but cannot move it at the same timestamp.
        let candidates = locations.compactMap { fix -> (timestamp: Date, lat: Double, lon: Double)? in
            let stamp = fix.timestamp
            guard CLLocationCoordinate2DIsValid(fix.coordinate), (0...50_000).contains(fix.horizontalAccuracy),
                (oldest...latest).contains(stamp)
            else { return nil }
            let lat = (fix.coordinate.latitude * 10).rounded() / 10
            let lon = (fix.coordinate.longitude * 10).rounded() / 10
            guard
                stamp > lastFix || (lastFix > now && stamp <= now)
                    || (stamp == lastFix && lat == latitude && lon == longitude)
            else { return nil }
            return (stamp, lat, lon)
        }
        // Prefer a current fix within a mixed batch.
        let current = candidates.filter { $0.timestamp <= now }
        guard let fix = (current.isEmpty ? candidates : current).max(by: { $0.timestamp < $1.timestamp }) else {
            unavailable()
            return
        }
        let (lat, lon) = (fix.lat, fix.lon)
        if lat != latitude || lon != longitude { city = nil }
        hasCurrentFix = true
        lastFix = fix.timestamp
        latitude = lat
        longitude = lon
        pending = false
        needsPermission = false
        message = ""
        place = city ?? "Current location"
        storeLastFix()
        schedule(after: 3 * 3600)
        onChange()
        if city == nil { resolveName(lat: lat, lon: lon) }
    }

    private func storeLastFix() {
        guard let latitude, let longitude else { return }
        var saved: [String: Any] = ["lat": latitude, "lon": longitude, "timestamp": lastFix]
        saved["city"] = city
        UserDefaults.standard.set(saved, forKey: cacheKey)
    }

    private func loadLastFix() {
        guard let saved = UserDefaults.standard.dictionary(forKey: cacheKey),
            let lat = saved["lat"] as? Double, let lon = saved["lon"] as? Double,
            let stamp = saved["timestamp"] as? Date, stamp.timeIntervalSinceNow <= 120,
            CLLocationCoordinate2DIsValid(CLLocationCoordinate2D(latitude: lat, longitude: lon))
        else { return }
        latitude = lat
        longitude = lon
        city = saved["city"] as? String
        lastFix = stamp
        place = city ?? "Last location"
        message = "Checking the last known location…"
        onChange()
    }

    /// Sends rounded coordinates to the system geocoder for a display label.
    /// Discard a late reply if the user has since moved to a different grid cell.
    private func resolveName(lat: Double, lon: Double) {
        nameRequest?.cancel()
        nameRequest = Task { [weak self] in
            guard !Task.isCancelled, self?.acceptsResults() == true else { return }
            let location = CLLocation(latitude: lat, longitude: lon)
            let label: String?
            if #available(macOS 26, *) {
                let result = try? await MKReverseGeocodingRequest(location: location)?.mapItems
                label = result?.first?.addressRepresentations?.cityName
            } else {
                let result = try? await CLGeocoder().reverseGeocodeLocation(location)
                label = result?.first?.locality
            }
            guard let self, !Task.isCancelled, self.acceptsResults(), self.latitude == lat, self.longitude == lon,
                let label, !label.isEmpty
            else { return }
            self.city = label
            self.place = label
            self.storeLastFix()
            self.onChange()
        }
    }
}
