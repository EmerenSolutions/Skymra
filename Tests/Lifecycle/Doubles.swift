import Foundation

// Deliberately no platform imports. These doubles live in the test module only.
enum TestClock {
    static var now = ISO8601DateFormatter().date(from: "2026-03-20T00:00:00Z")!
}

final class UserDefaults {
    static let standard = UserDefaults()
    /// Model one isolated app domain. Registered defaults never count as
    /// persisted consent to install updates.
    private var registered: [String: Any] = [:]
    private var values: [String: Any] = [:]
    func register(defaults: [String: Any]) { registered.merge(defaults) { _, new in new } }
    func bool(forKey key: String) -> Bool { (values[key] ?? registered[key]) as? Bool ?? false }
    func integer(forKey key: String) -> Int { (values[key] ?? registered[key]) as? Int ?? 0 }
    func set(_ value: Any, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
    func persistentDomain(forName name: String) -> [String: Any]? { values }
}

final class SMAppService {
    enum Status { case enabled, requiresApproval, notRegistered, notFound }
    enum Failure: Error { case rejected }
    static let mainApp = SMAppService()
    private(set) var statusReads = 0
    private(set) var writes = 0
    var rejectChanges = false
    private var current = Status.notRegistered
    var status: Status {
        get { statusReads += 1; return current }
        set { current = newValue }
    }
    private func change(_ value: Status) throws {
        writes += 1
        if rejectChanges { throw Failure.rejected }
        status = value
    }
    func register() throws { try change(.enabled) }
    func unregister() throws { try change(.notRegistered) }
    static var opens = 0
    static func openSystemSettingsLoginItems() { opens += 1 }
}

final class Travel {
    static var current: Travel!
    var onChange: () -> Void = {}
    var latitude: Double?
    var longitude: Double?
    var place = "Test location"
    var needsPermission = false
    var status: LocationStatus {
        if !running { return .off }
        if needsPermission { return .permissionRequired }
        return latitude == nil ? .unavailable : .available
    }
    var message = ""
    var running = false
    var refreshes = 0
    var authorizations = 0
    var openedSettings = 0
    init() { Self.current = self }
    func start() { running = true; refresh() }
    func stop() { running = false }
    func refresh() { if running { refreshes += 1 } }
    func requestPermissionIfNeeded() { if running { authorizations += 1 } }
    func openSettings() { openedSettings += 1 }
    func fix(_ lon: Double?) {
        latitude = lon == nil ? nil : 0
        longitude = lon
        onChange()
    }
}

enum NSWorkspace {
    static let shared = Workspace()
    struct Workspace { let notificationCenter = NotificationCenter() }
    static let willSleepNotification = Notification.Name("test.willSleep")
    static let didWakeNotification = Notification.Name("test.didWake")
    static let screensDidSleepNotification = Notification.Name("test.screensDidSleep")
    static let screensDidWakeNotification = Notification.Name("test.screensDidWake")
    static let sessionDidBecomeActiveNotification = Notification.Name("test.sessionActive")
    static let sessionDidResignActiveNotification = Notification.Name("test.sessionInactive")
}
struct NSScreen {
    static var screens = [NSScreen()]
    static var mirrored = false
    static var builtIn = true
    var deviceDescription = ["NSScreenNumber": UInt32(1) as Any]
}
typealias NSDeviceDescriptionKey = String
func CGDisplayIsBuiltin(_ id: UInt32) -> Int { NSScreen.builtIn ? 1 : 0 }
func CGDisplayIsInMirrorSet(_ id: UInt32) -> Int { NSScreen.mirrored ? 1 : 0 }

protocol NSApplicationDelegate: AnyObject {}
protocol NSPopoverDelegate: AnyObject {}
let NSApp = NSApplication()
struct NSApplication {
    static let didChangeScreenParametersNotification = Notification.Name("test.screens")
    func activate(ignoringOtherApps: Bool = false) {}
}
final class NSStatusBar {
    static let system = NSStatusBar()
    func statusItem(withLength: Int) -> NSStatusItem { NSStatusItem() }
}
struct NSStatusItem {
    static let squareLength = 1
    let button: Button? = Button()
    final class Button {
        var action: Selector?
        weak var target: AnyObject?
        var image: NSImage?
        var toolTip: String?
        var bounds = 0
    }
}
final class NSImage {
    var isTemplate = false
    init?(systemSymbolName: String, accessibilityDescription: String) {}
}
enum StatusIcon {
    static func image(enabled: Bool) -> NSImage {
        NSImage(systemSymbolName: enabled ? "on" : "off", accessibilityDescription: "Skymra")!
    }
}
struct SkymraPopover { let model: PanelModel }
final class NSHostingController {
    enum Size { case preferredContentSize }
    var sizingOptions: [Size] = []
    init(rootView: SkymraPopover) {}
}
final class NSPopover {
    static weak var current: NSPopover?
    init() { Self.current = self }
    enum Behavior { case transient }
    enum Edge { case minY }
    var contentViewController: NSHostingController?
    var behavior = Behavior.transient
    weak var delegate: NSPopoverDelegate?
    var isShown = false
    var animates = false
    func performClose(_ sender: Any?) { isShown = false }
    func show(relativeTo: Int, of: NSStatusItem.Button, preferredEdge: Edge) { isShown = true }
}
