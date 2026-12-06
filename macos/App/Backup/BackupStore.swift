import Foundation

struct BackupManifest: Codable, Hashable {
    var formatVersion = 1
    /// Stable device key (ro.serialno), shared between USB and Wi-Fi connections.
    var deviceKey: String
    var deviceName: String
    var androidVersion: String
    var createdAt: Date
    var fileCount: Int
    var totalBytes: Int64
    /// Bytes actually transferred (the rest was hard-linked from the previous backup).
    var transferredBytes: Int64
    var apps: [String]
}

struct BackupSnapshot: Identifiable, Hashable {
    let url: URL
    let manifest: BackupManifest

    var id: String { url.path }
    var filesURL: URL { url.appendingPathComponent("files", isDirectory: true) }
    var appsURL: URL { url.appendingPathComponent("apps", isDirectory: true) }
}

/// Layout: ~/Library/Application Support/FinderDroid/Backups/<deviceKey>/<yyyy-MM-dd_HH-mm-ss>/
///   manifest.json, files/<path on device>, apps/<package>/*.apk
/// Unfinished backups live in "<date>.inprogress" and are ignored.
enum BackupStore {
    static var root: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("FinderDroid/Backups", isDirectory: true)
    }

    static let manifestName = "manifest.json"

    static func directory(forDeviceKey key: String) -> URL {
        let safe = key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        return root.appendingPathComponent(String(safe), isDirectory: true)
    }

    static func snapshots() -> [BackupSnapshot] {
        let fm = FileManager.default
        guard let devices = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var result: [BackupSnapshot] = []
        for device in devices {
            guard let entries = try? fm.contentsOfDirectory(at: device, includingPropertiesForKeys: nil) else { continue }
            for entry in entries where entry.pathExtension != "inprogress" {
                if let snapshot = load(entry) { result.append(snapshot) }
            }
        }
        return result.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    static func load(_ url: URL) -> BackupSnapshot? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent(manifestName)),
              let manifest = try? decoder.decode(BackupManifest.self, from: data) else { return nil }
        return BackupSnapshot(url: url, manifest: manifest)
    }

    static func latest(forDeviceKey key: String) -> BackupSnapshot? {
        snapshots().first { $0.manifest.deviceKey == key }
    }

    static func delete(_ snapshot: BackupSnapshot) throws {
        try FileManager.default.removeItem(at: snapshot.url)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static let folderDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter
    }()
}
