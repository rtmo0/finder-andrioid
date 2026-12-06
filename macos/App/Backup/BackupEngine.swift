import Foundation

struct BackupOptions: Sendable {
    var includeFiles = true
    var includeApps = true
}

struct BackupProgress: Sendable {
    var phase: String
    var fraction: Double?
    var detail: String = ""
}

struct BackupCancelled: LocalizedError {
    var errorDescription: String? { "Operation cancelled" }
}

/// Incremental backup / restore of an Android device's shared storage and user-installed APKs.
/// Runs synchronously on a background thread; reports progress through `report`.
final class BackupEngine: @unchecked Sendable {
    /// Paths (relative to the storage root) that are skipped: unreadable without root, or caches.
    static let excludedPaths: Set<String> = ["Android/data", "Android/obb"]
    static let excludedNames: Set<String> = [".thumbnails", ".Trash", ".trash-storage", ".DS_Store"]
    static let excludedPrefixes = [".trashed-", ".pending-"]

    private let client: ADBClient
    private let serial: String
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

    // MARK: Backup

    func backup(options: BackupOptions) throws -> BackupSnapshot {
        report(BackupProgress(phase: "Preparing…", fraction: nil))
        let info = try DeviceInfo.load(serial: serial, client: client)
        let serialNumber = try client.exec(serial, "getprop ro.serialno").trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceKey = serialNumber.isEmpty ? serial : serialNumber

        let previous = BackupStore.latest(forDeviceKey: deviceKey)
        let deviceDir = BackupStore.directory(forDeviceKey: deviceKey)
        let date = Date()
        let name = BackupStore.folderDateFormatter.string(from: date)
        let workDir = deviceDir.appendingPathComponent(name + ".inprogress", isDirectory: true)
        let finalDir = deviceDir.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

        do {
            var manifest = BackupManifest(deviceKey: deviceKey, deviceName: info.title,
                                          androidVersion: info.androidVersion, createdAt: date,
                                          fileCount: 0, totalBytes: 0, transferredBytes: 0, apps: [])
            try client.withSync(serial) { sync in
                if options.includeFiles {
                    try backupFiles(sync: sync, into: workDir.appendingPathComponent("files"),
                                    previous: previous?.filesURL, manifest: &manifest)
                }
                if options.includeApps {
                    try backupApps(sync: sync, into: workDir.appendingPathComponent("apps"),
                                   previous: previous?.appsURL, manifest: &manifest)
                }
            }
            let data = try BackupStore.encoder.encode(manifest)
            try data.write(to: workDir.appendingPathComponent(BackupStore.manifestName))
            try fm.moveItem(at: workDir, to: finalDir)
            report(BackupProgress(phase: "Done", fraction: 1))
            return BackupSnapshot(url: finalDir, manifest: manifest)
        } catch {
            try? fm.removeItem(at: workDir)
            throw error
        }
    }

    private struct RemoteFile {
        let path: String
        let stat: RemoteFileStat
    }

    private func scan(sync: SyncSession) throws -> (files: [RemoteFile], directories: [String]) {
        var files: [RemoteFile] = []
        var directories: [String] = []
        var queue = [""]
        while let directory = queue.popLast() {
            try checkCancelled()
            report(BackupProgress(phase: "Scanning files…", fraction: nil,
                                  detail: "\(files.count) files · \(directory.isEmpty ? "/" : directory)"))
            let absolute = try RemotePath.absolute(directory) + "/"
            for entry in try sync.list(absolute) {
                let path = RemotePath.join(directory, entry.name)
                if Self.excludedPaths.contains(path) || Self.excludedNames.contains(entry.name)
                    || Self.excludedPrefixes.contains(where: entry.name.hasPrefix) {
                    continue
                }
                if entry.stat.isDirectory {
                    directories.append(path)
                    queue.append(path)
                } else if entry.stat.isRegularFile {
                    files.append(RemoteFile(path: path, stat: entry.stat))
                }
            }
        }
        return (files, directories)
    }

    private func backupFiles(sync: SyncSession, into destination: URL, previous: URL?,
                             manifest: inout BackupManifest) throws {
        let (files, directories) = try scan(sync: sync)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        for directory in directories {
            try fm.createDirectory(at: destination.appendingPathComponent(directory), withIntermediateDirectories: true)
        }

        let total = files.reduce(Int64(0)) { $0 + Int64($1.stat.size) }
        var done: Int64 = 0
        for (index, file) in files.enumerated() {
            try checkCancelled()
            report(BackupProgress(phase: "Copying files (\(index + 1) of \(files.count))",
                                  fraction: total > 0 ? Double(done) / Double(total) : nil, detail: file.path))
            let local = destination.appendingPathComponent(file.path)
            let base = done
            let transferred = try copy(remote: try RemotePath.absolute(file.path), stat: file.stat, to: local,
                                       previous: previous?.appendingPathComponent(file.path), sync: sync) { bytes in
                self.report(BackupProgress(phase: "Copying files (\(index + 1) of \(files.count))",
                                           fraction: total > 0 ? Double(base + bytes) / Double(total) : nil,
                                           detail: file.path))
            }
            done += Int64(file.stat.size)
            manifest.fileCount += 1
            manifest.totalBytes += Int64(file.stat.size)
            if transferred { manifest.transferredBytes += Int64(file.stat.size) }
        }
    }

    private func backupApps(sync: SyncSession, into destination: URL, previous: URL?,
                            manifest: inout BackupManifest) throws {
        report(BackupProgress(phase: "Listing apps…", fraction: nil))
        let packages = try client.exec(serial, "pm list packages -3")
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> String? in
                line.hasPrefix("package:") ? String(line.dropFirst("package:".count)).trimmingCharacters(in: .whitespaces) : nil
            }
            .sorted()

        for (index, package) in packages.enumerated() {
            try checkCancelled()
            report(BackupProgress(phase: "Apps (\(index + 1) of \(packages.count))",
                                  fraction: Double(index) / Double(max(packages.count, 1)), detail: package))
            let apks = try client.exec(serial, "pm path \(package.shellQuoted)")
                .split(whereSeparator: \.isNewline)
                .compactMap { line -> String? in
                    line.hasPrefix("package:") ? String(line.dropFirst("package:".count)) : nil
                }
            guard !apks.isEmpty else { continue }
            let packageDir = destination.appendingPathComponent(package, isDirectory: true)
            try fm.createDirectory(at: packageDir, withIntermediateDirectories: true)
            for apk in apks {
                guard let stat = try sync.stat(apk) else { continue }
                let filename = (apk as NSString).lastPathComponent
                let transferred = try copy(remote: apk, stat: stat, to: packageDir.appendingPathComponent(filename),
                                           previous: previous?.appendingPathComponent("\(package)/\(filename)"),
                                           sync: sync, progress: nil)
                manifest.totalBytes += Int64(stat.size)
                if transferred { manifest.transferredBytes += Int64(stat.size) }
            }
            manifest.apps.append(package)
        }
    }

    /// Hard-links the file from the previous backup when unchanged, otherwise pulls it.
    /// Returns true if bytes were transferred.
    private func copy(remote: String, stat: RemoteFileStat, to local: URL, previous: URL?,
                      sync: SyncSession, progress: ((Int64) -> Void)?) throws -> Bool {
        if let previous, let attributes = try? fm.attributesOfItem(atPath: previous.path),
           (attributes[.size] as? NSNumber)?.uint64Value == stat.size,
           let modified = attributes[.modificationDate] as? Date,
           Int(modified.timeIntervalSince1970) == Int(stat.modificationDate.timeIntervalSince1970),
           (try? fm.linkItem(at: previous, to: local)) != nil {
            return false
        }
        try sync.pull(remote, to: local, progress: progress)
        try fm.setAttributes([.modificationDate: stat.modificationDate], ofItemAtPath: local.path)
        return true
    }

    // MARK: Restore

    func restore(_ snapshot: BackupSnapshot, options: BackupOptions) throws {
        if options.includeFiles, fm.fileExists(atPath: snapshot.filesURL.path) {
            try restoreFiles(from: snapshot.filesURL)
        }
        if options.includeApps, fm.fileExists(atPath: snapshot.appsURL.path) {
            try restoreApps(from: snapshot.appsURL)
        }
        report(BackupProgress(phase: "Restore complete", fraction: 1))
    }

    private func restoreFiles(from root: URL) throws {
        report(BackupProgress(phase: "Preparing files…", fraction: nil))
        var files: [(path: String, url: URL, size: Int64, modified: Date)] = []
        var directories: [String] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let rootPath = root.standardizedFileURL.path
        if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: keys) {
            for case let url as URL in enumerator {
                let values = try url.resourceValues(forKeys: Set(keys))
                let relative = String(url.standardizedFileURL.path.dropFirst(rootPath.count + 1))
                if values.isDirectory == true {
                    directories.append(relative)
                } else {
                    files.append((relative, url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? Date()))
                }
            }
        }

        // Create directories in batches to keep the command line short.
        for batch in stride(from: 0, to: directories.count, by: 40) {
            try checkCancelled()
            let quoted = try directories[batch..<min(batch + 40, directories.count)]
                .map { try RemotePath.absolute($0).shellQuoted }
            try client.run(serial, "mkdir -p \(quoted.joined(separator: " "))")
        }

        let total = files.reduce(Int64(0)) { $0 + $1.size }
        var done: Int64 = 0
        try client.withSync(serial) { sync in
            for (index, file) in files.enumerated() {
                try checkCancelled()
                let phase = "Restoring files (\(index + 1) of \(files.count))"
                report(BackupProgress(phase: phase, fraction: total > 0 ? Double(done) / Double(total) : nil,
                                      detail: file.path))
                let remote = try RemotePath.absolute(file.path)
                let existing = try sync.stat(remote)
                let unchanged = existing.map {
                    Int64($0.size) == file.size
                        && Int($0.modificationDate.timeIntervalSince1970) == Int(file.modified.timeIntervalSince1970)
                } ?? false
                if !unchanged {
                    let base = done
                    try sync.push(file.url, to: remote, modificationDate: file.modified) { bytes in
                        self.report(BackupProgress(phase: phase,
                                                   fraction: total > 0 ? Double(base + bytes) / Double(total) : nil,
                                                   detail: file.path))
                    }
                }
                done += file.size
            }
        }
    }

    private func restoreApps(from root: URL) throws {
        let installed = Set(try client.exec(serial, "pm list packages")
            .split(whereSeparator: \.isNewline)
            .map { $0.replacingOccurrences(of: "package:", with: "").trimmingCharacters(in: .whitespaces) })
        let packages = try fm.contentsOfDirectory(atPath: root.path).filter { !$0.hasPrefix(".") }.sorted()
        var failures: [String] = []
        for (index, package) in packages.enumerated() {
            try checkCancelled()
            report(BackupProgress(phase: "Installing apps (\(index + 1) of \(packages.count))",
                                  fraction: Double(index) / Double(max(packages.count, 1)), detail: package))
            guard !installed.contains(package) else { continue }
            let dir = root.appendingPathComponent(package)
            let apks = try fm.contentsOfDirectory(atPath: dir.path)
                .filter { $0.hasSuffix(".apk") }
                .map { dir.appendingPathComponent($0).path }
            guard !apks.isEmpty else { continue }
            do {
                try ADBTool.run(["-s", serial, apks.count > 1 ? "install-multiple" : "install", "-r"] + apks)
            } catch {
                failures.append(package)
            }
        }
        if !failures.isEmpty {
            throw ADBError.commandFailed("Failed to install: \(failures.joined(separator: ", "))")
        }
    }
}
