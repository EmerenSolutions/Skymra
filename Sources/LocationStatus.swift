/// The status is safe to share without disclosing a place name or coordinates.
enum LocationStatus: String {
    case off, permissionPending, permissionRequired, restricted, unavailable, cached, available

    var permitsSolarTimes: Bool { self == .available || self == .cached }
}
