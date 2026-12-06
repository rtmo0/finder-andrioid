import Foundation

/// Locates the `adb` binary and runs it for things that need the CLI (starting the server, installing APKs).
/// The app ships its own copy in Contents/MacOS/adb (see scripts/embed-adb.sh); system installs are a fallback.
enum ADBTool {
    static var executableURL: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates: [String?] = [
            Bundle.main.url(forAuxiliaryExecutable: "adb")?.path,
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "\(home)/Library/Android/sdk/platform-tools/adb",
        ]
        let env = ProcessInfo.processInfo.environment
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] {
            if let sdk = env[key] { candidates.insert("\(sdk)/platform-tools/adb", at: 1) }
        }
        return candidates.compactMap { $0 }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// Makes sure the adb server is listening on 127.0.0.1:5037.
    static func ensureServer(client: ADBClient = .shared) throws {
        if (try? client.serverVersion()) != nil { return }
        guard executableURL != nil else { throw ToolError.notFound }
        _ = try run(["start-server"])
        _ = try client.serverVersion()
    }

    @discardableResult
    static func run(_ arguments: [String]) throws -> String {
        guard let executableURL else { throw ToolError.notFound }
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ToolError.failed(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return output
    }

    enum ToolError: LocalizedError {
        case notFound
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .notFound: return "adb not found. Install it with: brew install android-platform-tools"
            case .failed(let output): return output
            }
        }
    }
}
