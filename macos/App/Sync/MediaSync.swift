import Foundation

/// What to sync for one device. Stored per device in UserDefaults.
struct SyncSettings: Codable, Equatable {
    struct Pair: Codable, Equatable {
        var enabled = false
        /// Folder on the Mac (nil until the user picks one).
        var macFolder: String?
        /// Folder on the phone, relative to internal storage.
        var phoneFolder: String
    }

    /// Mac → phone.
    var music = Pair(phoneFolder: "Music")
    /// Mac → phone.
    var movies = Pair(phoneFolder: "Movies")
    /// Phone → Mac (import camera photos and videos).
    var photosToMac = Pair(phoneFolder: "DCIM")
    /// Mac → phone.
    var photosToPhone = Pair(phoneFolder: "Pictures/From Mac")

    /// Options.
    var syncAutomatically = false
    var openWindowOnConnect = true
    var backUpBeforeSync = false

    init() {}

    // Tolerate settings saved by older versions (missing keys fall back to defaults).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SyncSettings()
        music = try c.decodeIfPresent(Pair.self, forKey: .music) ?? d.music
        movies = try c.decodeIfPresent(Pair.self, forKey: .movies) ?? d.movies
        photosToMac = try c.decodeIfPresent(Pair.self, forKey: .photosToMac) ?? d.photosToMac
        photosToPhone = try c.decodeIfPresent(Pair.self, forKey: .photosToPhone) ?? d.photosToPhone
        syncAutomatically = try c.decodeIfPresent(Bool.self, forKey: .syncAutomatically) ?? d.syncAutomatically
        openWindowOnConnect = try c.decodeIfPresent(Bool.self, forKey: .openWindowOnConnect) ?? d.openWindowOnConnect
        backUpBeforeSync = try c.decodeIfPresent(Bool.self, forKey: .backUpBeforeSync) ?? d.backUpBeforeSync
    }

    var isAnythingEnabled: Bool {
        [music, movies, photosToMac, photosToPhone].contains { $0.enabled && $0.macFolder != nil }
    }

    static func load(deviceKey: String) -> SyncSettings {
        guard let data = UserDefaults.standard.data(forKey: "sync.\(deviceKey)"),
              let settings = try? JSONDecoder().decode(SyncSettings.self, from: data) else { return SyncSettings() }
        return settings
    }

    func save(deviceKey: String) {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: "sync.\(deviceKey)")
        }
    }
}

enum MediaKind {
    static let audio: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "ogg", "oga", "opus", "wma", "aif", "aiff", "mka", "alac"]
    static let video: Set<String> = ["mp4", "m4v", "mov", "mkv", "avi", "webm", "3gp", "wmv", "ts"]
    static let image: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "gif", "webp", "dng", "bmp", "tif", "tiff"]
    static let photosAndVideos = image.union(video)
}

struct SyncSummary: Sendable {
    var toPhoneFiles = 0
    var toPhoneBytes: Int64 = 0
    var toMacFiles = 0
    var toMacBytes: Int64 = 0

    var description: String {
        if toPhoneFiles == 0 && toMacFiles == 0 { return "Everything is up to date." }
        var parts: [String] = []
        if toPhoneFiles > 0 {
            parts.append("\(toPhoneFiles) to phone (\(ByteCountFormatter.string(fromByteCount: toPhoneBytes, countStyle: .file)))")
        }
        if toMacFiles > 0 {
            parts.append("\(toMacFiles) to Mac (\(ByteCountFormatter.string(fromByteCount: toMacBytes, countStyle: .file)))")
        }
        return "Synced " + parts.joined(separator: ", ") + "."
    }
}

/// Copies new and changed media between Mac folders and the phone. Never deletes anything.
final class MediaSyncEngine: @unchecked Sendable {
    private let serial: String
    private let client: ADBClient
    private let isCancelled: @Sendable () -> Bool
    private let report: @Sendable (BackupProgress) -> Void
    private let fm = FileManager.default

    init(serial: String, client: ADBClient = .shared,
         isCancelled: @escaping @Sendable () -> Bool,
         report: @escaping @Sendable (BackupProgress) -> Void) {
        self.serial = serial
        self.client = client
        self.isCancelled = isCancelled
        self.report = report
    }

    private func checkCancelled() throws {
        if isCancelled() { throw BackupCancelled() }
    }

    private var step = 0
    private var steps = 0

    private func label(_ name: String) -> String {
        "Syncing (Step \(step) of \(steps)) – \(name)"
    }

    func run(_ settings: SyncSettings) throws -> SyncSummary {
        var summary = SyncSummary()
        steps = [settings.music, settings.movies, settings.photosToPhone, settings.photosToMac]
            .filter { $0.enabled && $0.macFolder != nil }.count
        let sdk = Int((try? client.exec(serial, "getprop ro.build.version.sdk"))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? 0
        try client.withSync(serial) { sync in
            if settings.music.enabled, let folder = settings.music.macFolder {
                try toPhone("Music", from: URL(fileURLWithPath: folder), to: settings.music.phoneFolder,
                            kinds: MediaKind.audio, sync: sync, sdk: sdk, summary: &summary)
            }
            if settings.movies.enabled, let folder = settings.movies.macFolder {
                try toPhone("Movies", from: URL(fileURLWithPath: folder), to: settings.movies.phoneFolder,
                            kinds: MediaKind.video, sync: sync, sdk: sdk, summary: &summary)
            }
            if settings.photosToPhone.enabled, let folder = settings.photosToPhone.macFolder {
                try toPhone("Photos to phone", from: URL(fileURLWithPath: folder), to: settings.photosToPhone.phoneFolder,
                            kinds: MediaKind.photosAndVideos, sync: sync, sdk: sdk, summary: &summary)
            }
            if settings.photosToMac.enabled, let folder = settings.photosToMac.macFolder {
                try toMac("Importing photos", from: settings.photosToMac.phoneFolder, to: URL(fileURLWithPath: folder),
                          kinds: MediaKind.photosAndVideos, sync: sync, summary: &summary)
            }
        }
        report(BackupProgress(phase: "Sync complete", fraction: 1))
        return summary
    }

    // MARK: Mac → phone

    private func toPhone(_ name: String, from local: URL, to phoneFolder: String, kinds: Set<String>,
                         sync: SyncSession, sdk: Int, summary: inout SyncSummary) throws {
        step += 1
        let label = self.label(name)
        report(BackupProgress(phase: "\(label): comparing…", fraction: nil))
        let localFiles = try scanLocal(local, kinds: kinds)
        let remoteRoot = try RemotePath.absolute(phoneFolder)
        let remoteFiles = try scanRemote(sync, root: phoneFolder, kinds: kinds)

        let pending = localFiles.filter { file in
            guard let remote = remoteFiles[file.relative] else { return true }
            return remote.size != UInt64(file.size)
        }
        guard !pending.isEmpty else { return }

        // Create the folders we need in one go.
        let directories = Set(pending.map { RemotePath.parent(of: $0.relative) })
            .map { $0.isEmpty ? remoteRoot : remoteRoot + "/" + $0 }
        for batch in stride(from: 0, to: directories.count, by: 40) {
            let quoted = directories[batch..<min(batch + 40, directories.count)].map(\.shellQuoted)
            try client.run(serial, "mkdir -p \(quoted.joined(separator: " "))")
        }

        let total = pending.reduce(Int64(0)) { $0 + $1.size }
        var done: Int64 = 0
        for (index, file) in pending.enumerated() {
            try checkCancelled()
            let phase = "\(label): copying to phone (\(index + 1) of \(pending.count))"
            let base = done
            report(BackupProgress(phase: phase, fraction: Double(done) / Double(max(total, 1)), detail: file.relative))
            let remote = remoteRoot + "/" + file.relative
            try sync.push(file.url, to: remote, modificationDate: file.modified) { bytes in
                self.report(BackupProgress(phase: phase, fraction: Double(base + bytes) / Double(max(total, 1)),
                                           detail: file.relative))
            }
            // Android 11+ indexes files written through shared storage automatically.
            if sdk > 0 && sdk < 30 {
                _ = try? client.exec(serial, "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d \(("file://" + remote).shellQuoted)")
            }
            done += file.size
            summary.toPhoneFiles += 1
            summary.toPhoneBytes += file.size
        }
    }

    // MARK: Phone → Mac

    private func toMac(_ name: String, from phoneFolder: String, to local: URL, kinds: Set<String>,
                       sync: SyncSession, summary: inout SyncSummary) throws {
        step += 1
        let label = self.label(name)
        report(BackupProgress(phase: "\(label): comparing…", fraction: nil))
        let remoteFiles = try scanRemote(sync, root: phoneFolder, kinds: kinds)
        let remoteRoot = try RemotePath.absolute(phoneFolder)
        let pending = remoteFiles.filter { relative, stat in
            let attributes = try? fm.attributesOfItem(atPath: local.appendingPathComponent(relative).path)
            return (attributes?[.size] as? NSNumber)?.uint64Value != stat.size
        }.sorted { $0.key < $1.key }
        guard !pending.isEmpty else { return }

        let total = pending.reduce(Int64(0)) { $0 + Int64($1.value.size) }
        var done: Int64 = 0
        for (index, entry) in pending.enumerated() {
            try checkCancelled()
            let phase = "\(label): copying to Mac (\(index + 1) of \(pending.count))"
            let base = done
            report(BackupProgress(phase: phase, fraction: Double(done) / Double(max(total, 1)), detail: entry.key))
            let destination = local.appendingPathComponent(entry.key)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Download next to the destination first, so an interrupted copy never looks complete.
            let partial = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).partial")
            try sync.pull(remoteRoot + "/" + entry.key, to: partial) { bytes in
                self.report(BackupProgress(phase: phase, fraction: Double(base + bytes) / Double(max(total, 1)),
                                           detail: entry.key))
            }
            try fm.setAttributes([.modificationDate: entry.value.modificationDate], ofItemAtPath: partial.path)
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: partial, to: destination)
            done += Int64(entry.value.size)
            summary.toMacFiles += 1
            summary.toMacBytes += Int64(entry.value.size)
        }
    }

    // MARK: Scanning

    private struct LocalFile {
        let url: URL
        let relative: String
        let size: Int64
        let modified: Date
    }

    private func scanLocal(_ root: URL, kinds: Set<String>) throws -> [LocalFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey, .isPackageKey]
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys,
                                             options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        let rootPath = root.standardizedFileURL.path
        var files: [LocalFile] = []
        for case let url as URL in enumerator {
            try checkCancelled()
            guard kinds.contains(url.pathExtension.lowercased()) else { continue }
            let values = try url.resourceValues(forKeys: Set(keys))
            guard values.isRegularFile == true, values.isPackage != true else { continue }
            let relative = String(url.standardizedFileURL.path.dropFirst(rootPath.count + 1))
            files.append(LocalFile(url: url, relative: relative, size: Int64(values.fileSize ?? 0),
                                   modified: values.contentModificationDate ?? Date()))
        }
        return files
    }

    /// Lists media files under a phone folder, keyed by path relative to that folder.
    private func scanRemote(_ sync: SyncSession, root: String, kinds: Set<String>) throws -> [String: RemoteFileStat] {
        var result: [String: RemoteFileStat] = [:]
        var queue = [""]
        while let directory = queue.popLast() {
            try checkCancelled()
            let absolute = try RemotePath.absolute(RemotePath.join(root, directory)) + "/"
            for entry in try sync.list(absolute) where !entry.name.hasPrefix(".") {
                let relative = RemotePath.join(directory, entry.name)
                if entry.stat.isDirectory {
                    queue.append(relative)
                } else if entry.stat.isRegularFile, kinds.contains((entry.name as NSString).pathExtension.lowercased()) {
                    result[relative] = entry.stat
                }
            }
        }
        return result
    }
}
