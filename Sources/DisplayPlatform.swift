import Foundation
import Darwin

/// Only the live app links these platform calls. Offline tests supply a separate implementation.
enum DisplayPlatform {
    static let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Skymra", isDirectory: true)
    static let version = ProcessInfo.processInfo.operatingSystemVersion
    static let build = systemBuild()

    /// Keep one reference for the process lifetime, even across repeated status reads.
    private static let framework = dlopen(
        "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
    static func load() -> Bool { framework != nil }

    static func resolve(_ name: String) -> AnyClass? { NSClassFromString(name) }

    static func method(_ cls: NSObject.Type, _ name: String) -> Method? {
        class_getInstanceMethod(cls, NSSelectorFromString(name))
    }

    static func settle(_ microseconds: UInt32) { usleep(microseconds) }

    private static func systemBuild() -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        var size = buffer.count
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0,
            size > 1, size <= buffer.count, buffer[size - 1] == 0
        else { return nil }
        return String(validatingUTF8: buffer)
    }
}
