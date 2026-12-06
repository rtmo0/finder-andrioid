import Foundation

public enum ADBError: Error, LocalizedError {
    case connectionFailed(String)
    case serverFailure(String)
    case protocolError(String)
    case connectionClosed
    case commandFailed(String)
    case noSuchFile(String)

    public var errorDescription: String? {
        switch self {
        case .connectionFailed(let msg): return "Cannot connect to the adb server: \(msg)"
        case .serverFailure(let msg): return "adb: \(msg)"
        case .protocolError(let msg): return "adb protocol error: \(msg)"
        case .connectionClosed: return "adb connection closed"
        case .commandFailed(let msg): return "Command failed: \(msg)"
        case .noSuchFile(let path): return "File not found: \(path)"
        }
    }
}

/// Minimal blocking TCP socket used to talk to the local adb server (default 127.0.0.1:5037).
/// Every high-level operation opens its own socket, so instances are never shared between threads.
final class ADBSocket {
    private var fd: Int32 = -1

    init(host: String, port: UInt16) throws {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ADBError.connectionFailed(Self.lastError()) }

        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr(host)

        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            let message = Self.lastError()
            close()
            throw ADBError.connectionFailed(message)
        }
    }

    deinit { close() }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    // MARK: Raw IO

    func write(_ data: Data) throws {
        guard !data.isEmpty else { return }
        try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                let n = Darwin.write(fd, base + offset, buffer.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ADBError.connectionFailed(Self.lastError())
                }
                offset += n
            }
        }
    }

    func read(exactly count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            let base = buffer.baseAddress!
            var offset = 0
            while offset < count {
                let n = Darwin.read(fd, base + offset, count - offset)
                if n == 0 { throw ADBError.connectionClosed }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw ADBError.connectionFailed(Self.lastError())
                }
                offset += n
            }
        }
        return data
    }

    func readToEnd() throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = Darwin.read(fd, &buffer, buffer.count)
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                throw ADBError.connectionFailed(Self.lastError())
            }
            result.append(buffer, count: n)
        }
        return result
    }

    // MARK: adb host protocol

    /// Sends a host request: 4 hex digits of length followed by the payload.
    func sendRequest(_ request: String) throws {
        let payload = Data(request.utf8)
        let header = String(format: "%04x", payload.count)
        try write(Data(header.utf8) + payload)
    }

    /// Reads "OKAY" or "FAIL" + length-prefixed message.
    func readStatus() throws {
        let status = String(decoding: try read(exactly: 4), as: UTF8.self)
        switch status {
        case "OKAY": return
        case "FAIL": throw ADBError.serverFailure(try readLengthPrefixedString())
        default: throw ADBError.protocolError("unexpected response \(status)")
        }
    }

    func readLengthPrefixedString() throws -> String {
        let lengthText = String(decoding: try read(exactly: 4), as: UTF8.self)
        guard let length = Int(lengthText, radix: 16) else {
            throw ADBError.protocolError("invalid length \(lengthText)")
        }
        return String(decoding: try read(exactly: length), as: UTF8.self)
    }

    private static func lastError() -> String {
        String(cString: strerror(errno))
    }
}

// MARK: - Little-endian helpers for the sync protocol

extension Data {
    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readLE(at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for i in 0..<4 {
            value |= UInt32(self[self.startIndex + offset + i]) << (8 * UInt32(i))
        }
        return value
    }
}
