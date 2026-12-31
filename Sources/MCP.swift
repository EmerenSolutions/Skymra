import Foundation

/// Newline-delimited JSON-RPC. The client owns the child and its pipes.
/// Only the menu app controls the display. Discovery requires no menu or sensors.
enum MCP {
    typealias Object = [String: Any]
    static let status = "skymra_status"
    static let settings = "skymra_settings"
    static let diagnostics = "skymra_diagnostics"
    static let limits = ["evening": 3000...5000, "night": 1900...3000]
    static let action = "skymra_action"
    static let connect = "connect"  // Internal handshake, never an MCP tool.
    static let names = [status, diagnostics, settings, action]

    enum Action: String, CaseIterable {
        case showMenu, showSettings, closeMenu, retry, openLocationServices, openLoginItems, quit
    }
    static func writes(_ name: String) -> Bool { name == settings || name == action }

    /// One budget in the menu process covers all clients. Reads and
    /// writes have separate allowances. The menu controls do not use them.
    struct RateLimit {
        private var reads: [TimeInterval] = []
        private var writes: [TimeInterval] = []

        mutating func accept(write: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
            func take(_ times: inout [TimeInterval], limit: Int) -> Bool {
                times.removeAll { now - $0 >= 1 }
                guard times.count < limit else { return false }
                times.append(now)
                return true
            }
            return write ? take(&writes, limit: 6) : take(&reads, limit: 12)
        }
    }

    enum Refusal: String {
        case unavailable = "This action is unavailable in the current menu state."
        case pending = "Waiting for local approval in Skymra. No action was taken. Retry after approval."
        case denied = "Skymra access denied. Reconnect to request a new decision."
        case busy = "Too many requests. Wait one second and check status before retrying."

        var reply: Object { ["refusal": rawValue] }
    }

    static func encode(_ object: Object) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
    }

    static func boolean(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

    /// A missing sensor reading must stay distinct from minimum brightness.
    static func brightnessPercent(_ raw: Any?) -> Int? {
        guard let n = raw as? NSNumber, !boolean(n), (0...1).contains(n.doubleValue) else { return nil }
        return Int((n.doubleValue * 100).rounded())
    }

    /// Validate the complete patch before changing even one setting.
    static func valid(_ name: String, _ arguments: Object) -> Bool {
        if name == action {
            guard arguments.count == 1, let value = arguments["action"] as? String else { return false }
            return Action(rawValue: value) != nil
        }
        guard name == settings else { return names.contains(name) && arguments.isEmpty }
        return !arguments.isEmpty
            && arguments.allSatisfy { key, value in
                guard let n = value as? NSNumber else { return false }
                if let range = limits[key] {
                    guard !boolean(n), let k = Int(exactly: n.doubleValue) else { return false }
                    return range.contains(k) && k % 100 == 0
                }
                return (key == "enabled" || key == "login") && boolean(n)
            }
    }

    static var tools: [Object] {
        var properties: Object = ["enabled": ["type": "boolean"], "login": ["type": "boolean"]]
        for (key, range) in limits {
            properties[key] =
                ["type": "integer", "minimum": range.lowerBound, "maximum": range.upperBound, "multipleOf": 100]
                as Object
        }
        return zip(
            names,
            [
                "Read automatic warmth, confirmed menu target in kelvin, brightness percent, solar times and location availability.",
                "Read display health, recovery and login status. No display changes.",
                "Request changes to automatic warmth, open at login, evening or night kelvin. Check status for confirmation.",
                "Show or close the menu, open settings, perform an available recovery or permission action, or quit Skymra.",
            ]
        ).map { name, description in
            let write = writes(name)
            var schema: Object = [
                "type": "object", "properties": write ? properties : [:],
                "minProperties": write ? 1 : 0, "additionalProperties": false,
            ]
            if name == action {
                schema["properties"] = [
                    "action": ["type": "string", "enum": Action.allCases.map(\.rawValue)] as Object
                ]
                schema["required"] = ["action"]
            }
            return [
                "name": name, "description": description, "inputSchema": schema,
                "annotations": ["readOnlyHint": !write, "destructiveHint": write],
            ]
        }
    }

    struct Session {
        private var initialized = false
        private var ready = false
        let call: (String, Object) -> Object?

        init(call: @escaping (String, Object) -> Object?) { self.call = call }

        mutating func reply(_ data: Data) -> Object? {
            var id: Any = NSNull()
            func error(_ code: Int, _ text: String) -> Object {
                ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text] as Object]
            }
            func result(_ object: Object) -> Object { ["jsonrpc": "2.0", "id": id, "result": object] }
            guard let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
            else { return error(-32700, "Parse error") }
            guard let request = json as? Object, request["jsonrpc"] as? String == "2.0",
                let method = request["method"] as? String
            else { return error(-32600, "Invalid Request") }
            guard let value = request["id"] else {
                if initialized && !ready && method == "notifications/initialized" {
                    ready = true
                    _ = call(MCP.connect, [:])
                }
                return nil
            }
            guard
                value is String
                    || (value as? NSNumber).map({ !MCP.boolean($0) && Int(exactly: $0.doubleValue) != nil }) == true
            else { return error(-32600, "Invalid id") }
            id = value
            guard let params = (request["params"] ?? Object()) as? Object else {
                return error(-32602, "Invalid params")
            }
            if method == "ping" { return result([:]) }
            if method == "initialize" {
                guard !initialized, let version = params["protocolVersion"] as? String else {
                    return error(-32602, "Invalid initialization")
                }
                initialized = true
                let supported = ["2025-11-25", "2025-06-18", "2024-11-05"]
                return result([
                    "protocolVersion": supported.contains(version) ? version : supported[0],
                    "capabilities": ["tools": Object()],
                    "serverInfo": [
                        "name": "Skymra",
                        "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev",
                    ],
                ])
            }
            guard ready else { return error(-32002, "Initialize first") }
            if method == "tools/list" { return result(["tools": MCP.tools]) }
            guard method == "tools/call" else { return error(-32601, "Method not found") }
            guard let name = params["name"] as? String,
                let args = (params["arguments"] ?? Object()) as? Object, MCP.valid(name, args)
            else { return error(-32602, "Unknown tool or invalid arguments") }
            let answer = call(name, args)
            let refusal = (answer?["refusal"] as? String).flatMap(Refusal.init(rawValue:))
            let text = answer.flatMap(MCP.encode).map { String(decoding: $0, as: UTF8.self) }
            return result([
                "isError": refusal != nil || text == nil,
                "content": [
                    [
                        "type": "text",
                        "text": refusal?.rawValue ?? text
                            ?? "No reply. Open the matching Skymra menu app and check status before retrying.",
                    ]
                ],
            ])
        }
    }

    static func run(_ call: @escaping (String, Object) -> Object?) {
        var session = Session(call: call)
        var line = Data()
        let limit = 65536
        while true {
            let chunk = autoreleasepool { FileHandle.standardInput.availableData }
            if chunk.isEmpty { return }
            for byte in chunk {
                if byte != 10 {
                    if line.count <= limit { line.append(byte) }
                    continue
                }
                if var output = autoreleasepool(invoking: {
                    session.reply(line.count <= limit ? line : Data()).flatMap(encode)
                }) {
                    output.append(10)
                    do { try FileHandle.standardOutput.write(contentsOf: output) } catch { return }
                }
                line.removeAll(keepingCapacity: true)
            }
        }
    }
}
