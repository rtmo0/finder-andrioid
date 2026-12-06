import Foundation

/// File metadata as reported by the adb sync protocol (v1: sizes are 32-bit).
public struct RemoteFileStat: Hashable, Sendable {
    public let mode: UInt32
    public let size: UInt64
    public let modificationDate: Date

    public var exists: Bool { mode != 0 }
    public var isDirectory: Bool { mode & 0o170000 == 0o040000 }
    public var isRegularFile: Bool { mode & 0o170000 == 0o100000 }
    public var isSymlink: Bool { mode & 0o170000 == 0o120000 }
    public var permissions: UInt32 { mode & 0o7777 }

    public init(mode: UInt32, size: UInt64, modificationDate: Date) {
        self.mode = mode
        self.size = size
        self.modificationDate = modificationDate
    }
}

public struct RemoteDirectoryEntry: Hashable, Sendable {
    public let name: String
    public let stat: RemoteFileStat
}

/// A session of the adb "sync:" service: LIST / STAT / RECV / SEND.
/// See https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/SYNC.TXT
public final class SyncSession {
    private let socket: ADBSocket
    private static let maxChunk = 64 * 1024

    init(socket: ADBSocket) {
        self.socket = socket
    }

    deinit { close() }

    public func close() {
        var quit = Data("QUIT".utf8)
        quit.appendLE(0)
        try? socket.write(quit)
        socket.close()
    }

    private func sendCommand(_ id: String, _ argument: String) throws {
        let payload = Data(argument.utf8)
        guard payload.count <= 1024 else { throw ADBError.protocolError("path too long") }
        var message = Data(id.utf8)
        message.appendLE(UInt32(payload.count))
        message.append(payload)
        try socket.write(message)
    }

    private func readFailMessage(length: UInt32) throws -> String {
        String(decoding: try socket.read(exactly: Int(length)), as: UTF8.self)
    }

    public func list(_ path: String) throws -> [RemoteDirectoryEntry] {
        try sendCommand("LIST", path)
        var entries: [RemoteDirectoryEntry] = []
        while true {
            let header = try socket.read(exactly: 20)
            let id = String(decoding: header.prefix(4), as: UTF8.self)
            switch id {
            case "DENT":
                let mode = header.readLE(at: 4)
                let size = header.readLE(at: 8)
                let time = header.readLE(at: 12)
                let nameLength = header.readLE(at: 16)
                let name = String(decoding: try socket.read(exactly: Int(nameLength)), as: UTF8.self)
                guard name != "." && name != ".." else { continue }
                entries.append(RemoteDirectoryEntry(
                    name: name,
                    stat: RemoteFileStat(mode: mode, size: UInt64(size),
                                         modificationDate: Date(timeIntervalSince1970: TimeInterval(time)))
                ))
            case "DONE":
                return entries
            case "FAIL":
                // FAIL carries its length in the second word; the rest of the header is the message start.
                throw ADBError.serverFailure("LIST \(path)")
            default:
                throw ADBError.protocolError("LIST: unexpected response \(id)")
            }
        }
    }

    /// Returns nil when the path does not exist.
    public func stat(_ path: String) throws -> RemoteFileStat? {
        try sendCommand("STAT", path)
        let response = try socket.read(exactly: 16)
        let id = String(decoding: response.prefix(4), as: UTF8.self)
        guard id == "STAT" else { throw ADBError.protocolError("STAT: unexpected response \(id)") }
        let stat = RemoteFileStat(
            mode: response.readLE(at: 4),
            size: UInt64(response.readLE(at: 8)),
            modificationDate: Date(timeIntervalSince1970: TimeInterval(response.readLE(at: 12)))
        )
        return stat.exists ? stat : nil
    }

    /// Downloads a remote file into `localURL` (overwriting it).
    public func pull(_ remotePath: String, to localURL: URL, progress: ((Int64) -> Void)? = nil) throws {
        FileManager.default.createFile(atPath: localURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: localURL)
        defer { try? handle.close() }

        try sendCommand("RECV", remotePath)
        var received: Int64 = 0
        while true {
            let header = try socket.read(exactly: 8)
            let id = String(decoding: header.prefix(4), as: UTF8.self)
            let length = header.readLE(at: 4)
            switch id {
            case "DATA":
                let chunk = try socket.read(exactly: Int(length))
                try handle.write(contentsOf: chunk)
                received += Int64(chunk.count)
                progress?(received)
            case "DONE":
                return
            case "FAIL":
                let message = try readFailMessage(length: length)
                if message.localizedCaseInsensitiveContains("no such file") {
                    throw ADBError.noSuchFile(remotePath)
                }
                throw ADBError.serverFailure(message)
            default:
                throw ADBError.protocolError("RECV: unexpected response \(id)")
            }
        }
    }

    /// Uploads `localURL` to `remotePath` (overwriting it).
    public func push(_ localURL: URL, to remotePath: String, permissions: UInt32 = 0o644,
                     modificationDate: Date = Date(), progress: ((Int64) -> Void)? = nil) throws {
        let handle = try FileHandle(forReadingFrom: localURL)
        defer { try? handle.close() }

        try sendCommand("SEND", "\(remotePath),\(0o100000 | permissions)")
        var sent: Int64 = 0
        while let chunk = try handle.read(upToCount: Self.maxChunk), !chunk.isEmpty {
            var message = Data("DATA".utf8)
            message.appendLE(UInt32(chunk.count))
            message.append(chunk)
            try socket.write(message)
            sent += Int64(chunk.count)
            progress?(sent)
        }
        var done = Data("DONE".utf8)
        done.appendLE(UInt32(max(0, modificationDate.timeIntervalSince1970)))
        try socket.write(done)

        let response = try socket.read(exactly: 8)
        let id = String(decoding: response.prefix(4), as: UTF8.self)
        switch id {
        case "OKAY": return
        case "FAIL": throw ADBError.serverFailure(try readFailMessage(length: response.readLE(at: 4)))
        default: throw ADBError.protocolError("SEND: unexpected response \(id)")
        }
    }
}
