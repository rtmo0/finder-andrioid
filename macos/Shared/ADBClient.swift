import Foundation

public struct ADBDevice: Hashable, Identifiable, Sendable {
    public let serial: String
    /// "device", "unauthorized", "offline", "recovery", ...
    public let state: String
    public let properties: [String: String]

    public var id: String { serial }
    public var isOnline: Bool { state == "device" }
    public var isUnauthorized: Bool { state == "unauthorized" }
    public var displayName: String {
        (properties["model"] ?? properties["device"] ?? serial).replacingOccurrences(of: "_", with: " ")
    }
    public var isWireless: Bool { serial.contains(":") || serial.contains("._adb-tls-") }
}

/// Client for the adb host protocol. Talks to the adb server over TCP, so it works
/// from the sandboxed File Provider extension as well as from the app.
public final class ADBClient: @unchecked Sendable {
    public static let shared = ADBClient()

    /// Android "primary shared storage" — the same thing the user sees as internal memory.
    public static let storageRoot = "/storage/emulated/0"

    public let host: String
    public let port: UInt16

    public init(host: String = "127.0.0.1", port: UInt16 = 5037) {
        self.host = host
        self.port = port
    }

    private func connect() throws -> ADBSocket {
        try ADBSocket(host: host, port: port)
    }

    // MARK: Host services

    public func serverVersion() throws -> Int {
        let socket = try connect()
        try socket.sendRequest("host:version")
        try socket.readStatus()
        let text = try socket.readLengthPrefixedString()
        return Int(text, radix: 16) ?? 0
    }

    public func devices() throws -> [ADBDevice] {
        let socket = try connect()
        try socket.sendRequest("host:devices-l")
        try socket.readStatus()
        return Self.parseDevices(try socket.readLengthPrefixedString())
    }

    /// Blocks and calls `handler` every time the device list changes. Returns when the server goes away.
    public func trackDevices(_ handler: ([ADBDevice]) -> Void) throws {
        let socket = try connect()
        try socket.sendRequest("host:track-devices-l")
        try socket.readStatus()
        while true {
            handler(Self.parseDevices(try socket.readLengthPrefixedString()))
        }
    }

    static func parseDevices(_ text: String) -> [ADBDevice] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else { return nil }
            var properties: [String: String] = [:]
            for part in parts.dropFirst(2) {
                let kv = part.split(separator: ":", maxSplits: 1)
                if kv.count == 2 { properties[String(kv[0])] = String(kv[1]) }
            }
            return ADBDevice(serial: String(parts[0]), state: String(parts[1]), properties: properties)
        }
    }

    // MARK: Device services

    private func transport(_ serial: String) throws -> ADBSocket {
        let socket = try connect()
        try socket.sendRequest("host:transport:\(serial)")
        try socket.readStatus()
        return socket
    }

    /// Runs a command on the device without a pty (binary-safe output, no exit code).
    public func execData(_ serial: String, _ command: String) throws -> Data {
        let socket = try transport(serial)
        try socket.sendRequest("exec:\(command)")
        try socket.readStatus()
        return try socket.readToEnd()
    }

    public func exec(_ serial: String, _ command: String) throws -> String {
        String(decoding: try execData(serial, command), as: UTF8.self)
    }

    /// Runs a command and throws with its output if it exits with a non-zero status.
    @discardableResult
    public func run(_ serial: String, _ command: String) throws -> String {
        let marker = "__FINDERDROID_OK__"
        let output = try exec(serial, "(\(command)) 2>&1 && echo \(marker)")
        guard output.contains(marker) else {
            throw ADBError.commandFailed(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output.replacingOccurrences(of: marker, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func sync(_ serial: String) throws -> SyncSession {
        let socket = try transport(serial)
        try socket.sendRequest("sync:")
        try socket.readStatus()
        return SyncSession(socket: socket)
    }

    public func withSync<T>(_ serial: String, _ body: (SyncSession) throws -> T) throws -> T {
        let session = try sync(serial)
        defer { session.close() }
        return try body(session)
    }
}

// MARK: - Shell helpers

public extension String {
    /// Single-quotes a string for /system/bin/sh.
    var shellQuoted: String {
        "'" + replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

public enum RemotePath {
    /// Joins a path relative to the storage root, refusing anything that escapes it.
    public static func absolute(_ relative: String) throws -> String {
        let components = relative.split(separator: "/").map(String.init)
        guard !components.contains(where: { $0 == ".." || $0 == "." }) else {
            throw ADBError.protocolError("invalid path \(relative)")
        }
        return components.isEmpty
            ? ADBClient.storageRoot
            : ADBClient.storageRoot + "/" + components.joined(separator: "/")
    }

    public static func join(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : parent + "/" + name
    }

    public static func parent(of relative: String) -> String {
        guard let slash = relative.lastIndex(of: "/") else { return "" }
        return String(relative[..<slash])
    }

    public static func name(of relative: String) -> String {
        guard let slash = relative.lastIndex(of: "/") else { return relative }
        return String(relative[relative.index(after: slash)...])
    }
}
