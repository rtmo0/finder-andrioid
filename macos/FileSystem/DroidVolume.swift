import CryptoKit
import FSKit
import Foundation

/// An FSKit volume backed by an Android phone's shared storage (/storage/emulated/0), reached through the adb server.
///
/// Reads are served in ranges straight from the phone (`dd`), so large videos open instantly.
/// Writes go to a local file and are pushed to the phone when the file is closed.
final class DroidVolume: FSVolume, @unchecked Sendable {
    static let iconFileName = ".VolumeIcon.icns"
    private static let statTTL: TimeInterval = 2
    private static let readChunk = 4 * 1024 * 1024

    let serial: String
    private let client = ADBClient.shared
    private let queue = DispatchQueue(label: "finderdroid.fs", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSRecursiveLock()

    private var items: [UInt64: DroidItem] = [:]
    private var byPath: [String: DroidItem] = [:]
    private var nextID: UInt64 = 100
    private var verifierCounter: UInt64 = 1
    private let root: DroidItem
    private let cacheDirectory: URL

    private var statfsCache: (date: Date, total: UInt64, free: UInt64)?
    /// Small read cache: (item id, chunk index) -> data.
    private var chunkCache: [String: Data] = [:]
    private var chunkOrder: [String] = []

    init(serial: String, name: String) {
        self.serial = serial
        root = DroidItem(id: FSItem.Identifier.rootDirectory.rawValue, path: "",
                         parentID: FSItem.Identifier.parentOfRoot.rawValue)
        root.stat = RemoteFileStat(mode: 0o040755, size: 0, modificationDate: Date())
        root.statDate = .distantFuture
        // Tell Finder the root folder has a custom icon (kHasCustomIcon in FinderInfo).
        var finderInfo = Data(count: 32)
        finderInfo[8] = 0x04
        root.xattrs["com.apple.FinderInfo"] = finderInfo

        cacheDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FinderDroid-\(Self.safeName(serial))", isDirectory: true)
        try? FileManager.default.removeItem(at: cacheDirectory)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        super.init(volumeID: FSVolume.Identifier(uuid: Self.uuid(for: serial)), volumeName: FSFileName(string: name))

        items[root.id] = root
        byPath[""] = root

        if let iconURL = Bundle.main.url(forResource: "VolumeIcon", withExtension: "icns"),
           let data = try? Data(contentsOf: iconURL) {
            let icon = makeItem(path: Self.iconFileName)
            icon.isLocalOnly = true
            icon.virtualContents = data
            icon.stat = RemoteFileStat(mode: 0o100444, size: UInt64(data.count), modificationDate: Date())
            icon.statDate = .distantFuture
        }
    }

    static func uuid(for serial: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data(("finderdroid:" + serial).utf8)))
        return UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                           digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
    }

    private static func safeName(_ s: String) -> String {
        String(s.map { $0.isLetter || $0.isNumber ? $0 : "_" })
    }

    // MARK: - Item bookkeeping

    @discardableResult
    private func makeItem(path: String) -> DroidItem {
        lock.withLock {
            if let existing = byPath[path] { return existing }
            let parent = byPath[RemotePath.parent(of: path)] ?? root
            let item = DroidItem(id: nextID, path: path, parentID: parent.id)
            nextID += 1
            items[item.id] = item
            byPath[path] = item
            return item
        }
    }

    private func forget(_ item: DroidItem) {
        lock.withLock {
            let prefix = item.path + "/"
            for (path, child) in byPath where path == item.path || path.hasPrefix(prefix) {
                byPath[path] = nil
                items[child.id] = nil
                if let url = child.localURL { try? FileManager.default.removeItem(at: url) }
            }
        }
    }

    private func invalidateListing(of directoryPath: String) {
        lock.withLock { byPath[directoryPath]?.listing = [] }
    }

    private func dropChunks(of item: DroidItem) {
        lock.withLock {
            let prefix = "\(item.id):"
            chunkOrder.removeAll { $0.hasPrefix(prefix) }
            chunkCache = chunkCache.filter { !$0.key.hasPrefix(prefix) }
        }
    }

    private func absolute(_ item: DroidItem) throws -> String {
        try RemotePath.absolute(item.path)
    }

    private func isLocalOnlyName(_ path: String) -> Bool {
        DroidItem.isMacMetadata(RemotePath.name(of: path))
    }

    // MARK: - Metadata

    /// Current metadata, refreshed from the phone when older than `statTTL`.
    private func currentStat(_ item: DroidItem) throws -> RemoteFileStat {
        if item.isLocalOnly || item.dirty, let url = item.localURL {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            return RemoteFileStat(mode: item.stat?.mode ?? 0o100644, size: size,
                                  modificationDate: attributes[.modificationDate] as? Date ?? Date())
        }
        if let stat = item.stat, item.isLocalOnly || Date().timeIntervalSince(item.statDate) < Self.statTTL {
            return stat
        }
        let path = try absolute(item) + (item.isRoot ? "/" : "")
        guard let stat = try client.withSync(serial, { try $0.stat(path) }) else {
            forget(item)
            throw POSIXError(.ENOENT)
        }
        if let old = item.stat, old.size != stat.size || old.modificationDate != stat.modificationDate {
            dropChunks(of: item)
        }
        item.stat = stat
        item.statDate = Date()
        return stat
    }

    private func makeAttributes(_ item: DroidItem, _ stat: RemoteFileStat) -> FSItem.Attributes {
        let attributes = FSItem.Attributes()
        let isDirectory = item.isRoot || stat.isDirectory
        attributes.type = isDirectory ? .directory : .file
        attributes.mode = isDirectory ? UInt32(S_IFDIR) | 0o755 : UInt32(S_IFREG) | 0o644
        attributes.linkCount = isDirectory ? 2 : 1
        attributes.uid = getuid()
        attributes.gid = getgid()
        attributes.size = isDirectory ? 0 : stat.size
        attributes.allocSize = isDirectory ? 0 : (stat.size + 4095) / 4096 * 4096
        attributes.fileID = FSItem.Identifier(rawValue: item.id) ?? .invalid
        attributes.parentID = FSItem.Identifier(rawValue: item.parentID) ?? .invalid
        attributes.flags = item.path == Self.iconFileName ? UInt32(UF_HIDDEN) : 0
        let time = timespec(tv_sec: Int(stat.modificationDate.timeIntervalSince1970), tv_nsec: 0)
        attributes.modifyTime = time
        attributes.changeTime = time
        attributes.accessTime = time
        attributes.birthTime = time
        return attributes
    }

    /// Runs blocking adb work off the FSKit callback threads.
    private func blocking<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try body() }.mapError(Self.posixError))
            }
        }
    }

    static func posixError(_ error: Error) -> Error {
        if error is POSIXError { return error }
        switch error as? ADBError {
        case .noSuchFile: return POSIXError(.ENOENT)
        case .connectionFailed, .connectionClosed: return POSIXError(.ENXIO)
        case .commandFailed(let output):
            if output.contains("No such file") { return POSIXError(.ENOENT) }
            if output.contains("not empty") { return POSIXError(.ENOTEMPTY) }
            if output.contains("Permission denied") || output.contains("Read-only") { return POSIXError(.EACCES) }
            if output.contains("exists") { return POSIXError(.EEXIST) }
            return POSIXError(.EIO)
        case .serverFailure(let message):
            if message.contains("not found") || message.contains("offline") { return POSIXError(.ENXIO) }
            return POSIXError(.EIO)
        default:
            return POSIXError(.EIO)
        }
    }

    // MARK: - Data transfer helpers

    /// Makes sure `item` has an up-to-date local copy to write into.
    private func ensureLocalCopy(_ item: DroidItem) throws -> URL {
        if let url = item.localURL { return url }
        let url = cacheDirectory.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        if !item.isLocalOnly, let stat = try? currentStat(item), stat.size > 0 {
            let path = try absolute(item)
            try client.withSync(serial) { try $0.pull(path, to: url) }
        }
        item.localURL = url
        return url
    }

    /// Uploads a dirty local copy to the phone.
    private func flush(_ item: DroidItem) throws {
        guard item.dirty, !item.isLocalOnly, let url = item.localURL else { return }
        let path = try absolute(item)
        try client.withSync(serial) { try $0.push(url, to: path, modificationDate: Date()) }
        item.dirty = false
        item.statDate = .distantPast
        dropChunks(of: item)
        if item.openWriters <= 0 {
            try? FileManager.default.removeItem(at: url)
            item.localURL = nil
        }
        invalidateListing(of: RemotePath.parent(of: item.path))
    }

    private func readRemote(_ item: DroidItem, offset: Int64, length: Int) throws -> Data {
        let path = try absolute(item)
        let chunkSize = Int64(Self.readChunk)
        var result = Data()
        var position = offset
        let end = offset + Int64(length)
        while position < end {
            let index = position / chunkSize
            let key = "\(item.id):\(index)"
            let chunk: Data
            if let cached = lock.withLock({ chunkCache[key] }) {
                chunk = cached
            } else {
                let command = "dd if=\(path.shellQuoted) bs=1048576 iflag=skip_bytes,count_bytes skip=\(index * chunkSize) count=\(chunkSize) 2>/dev/null"
                chunk = try client.execData(serial, command)
                lock.withLock {
                    chunkCache[key] = chunk
                    chunkOrder.append(key)
                    while chunkOrder.count > 16 { chunkCache[chunkOrder.removeFirst()] = nil }
                }
            }
            let start = Int(position - index * chunkSize)
            guard start < chunk.count else { break }
            let take = min(chunk.count - start, Int(end - position))
            result.append(chunk[chunk.startIndex + start ..< chunk.startIndex + start + take])
            position += Int64(take)
            if chunk.count < Int(chunkSize) { break } // end of file
        }
        return result
    }

    private func diskSpace() -> (total: UInt64, free: UInt64) {
        if let cached = lock.withLock({ statfsCache }), Date().timeIntervalSince(cached.date) < 30 {
            return (cached.total, cached.free)
        }
        var total: UInt64 = 0
        var free: UInt64 = 0
        if let df = try? client.exec(serial, "df -k \(ADBClient.storageRoot)"),
           let last = df.split(whereSeparator: \.isNewline).last {
            let columns = last.split(separator: " ", omittingEmptySubsequences: true)
            if columns.count >= 4 {
                total = (UInt64(columns[1]) ?? 0) * 1024
                free = (UInt64(columns[3]) ?? 0) * 1024
            }
        }
        lock.withLock { statfsCache = (Date(), total, free) }
        return (total, free)
    }
}

// MARK: - FSVolume.Operations

extension DroidVolume: FSVolume.Operations {
    var maximumLinkCount: Int { 1 }
    var maximumNameLength: Int { 255 }
    var restrictsOwnershipChanges: Bool { true }
    var truncatesLongNames: Bool { false }

    var supportedVolumeCapabilities: FSVolume.SupportedCapabilities {
        let capabilities = FSVolume.SupportedCapabilities()
        capabilities.supportsHardLinks = false
        capabilities.supportsSymbolicLinks = false
        capabilities.supportsPersistentObjectIDs = false
        capabilities.supports64BitObjectIDs = true
        capabilities.supportsHiddenFiles = true
        capabilities.supports2TBFiles = true
        capabilities.doesNotSupportSettingFilePermissions = true
        capabilities.doesNotSupportImmutableFiles = true
        capabilities.caseFormat = .insensitiveCasePreserving
        return capabilities
    }

    var volumeStatistics: FSStatFSResult {
        let (total, free) = diskSpace()
        let result = FSStatFSResult(fileSystemTypeName: "droidfs")
        result.blockSize = 4096
        result.ioSize = 1024 * 1024
        result.totalBytes = total
        result.freeBytes = free
        result.availableBytes = free
        result.usedBytes = total > free ? total - free : 0
        result.totalBlocks = total / 4096
        result.freeBlocks = free / 4096
        result.availableBlocks = free / 4096
        result.usedBlocks = result.usedBytes / 4096
        return result
    }

    func activate(options: FSTaskOptions) async throws -> FSItem { root }

    func deactivate(options: FSDeactivateOptions = []) async throws {}

    func mount(options: FSTaskOptions) async throws {}

    func unmount() async {
        let dirty = lock.withLock { items.values.filter(\.dirty) }
        for item in dirty { try? flush(item) }
        try? FileManager.default.removeItem(at: cacheDirectory)
    }

    func synchronize(flags: FSSyncFlags) async throws {
        let dirty = lock.withLock { items.values.filter { $0.dirty && $0.openWriters <= 0 } }
        guard !dirty.isEmpty else { return }
        try await blocking { for item in dirty { try self.flush(item) } }
    }

    func reclaimItem(_ item: FSItem) async throws {
        guard let item = item as? DroidItem, !item.isRoot, !item.dirty, item.virtualContents == nil else { return }
        lock.withLock {
            if byPath[item.path] === item { byPath[item.path] = nil }
            items[item.id] = nil
        }
        if let url = item.localURL, !item.isLocalOnly { try? FileManager.default.removeItem(at: url) }
        dropChunks(of: item)
    }

    func lookupItem(named name: FSFileName, inDirectory directory: FSItem) async throws -> (FSItem, FSFileName) {
        guard let directory = directory as? DroidItem, let name = name.string else { throw POSIXError(.ENOENT) }
        let path = RemotePath.join(directory.path, name)
        if let known = lock.withLock({ byPath[path] }), known.isLocalOnly {
            return (known, FSFileName(string: name))
        }
        if isLocalOnlyName(path) { throw POSIXError(.ENOENT) }
        return try await blocking {
            let item = self.makeItem(path: path)
            item.statDate = .distantPast
            _ = try self.currentStat(item)
            return (item, FSFileName(string: name))
        }
    }

    func attributes(_ desiredAttributes: FSItem.GetAttributesRequest, of item: FSItem) async throws -> FSItem.Attributes {
        guard let item = item as? DroidItem else { throw POSIXError(.EINVAL) }
        return try await blocking { self.makeAttributes(item, try self.currentStat(item)) }
    }

    func setAttributes(_ newAttributes: FSItem.SetAttributesRequest, on item: FSItem) async throws -> FSItem.Attributes {
        guard let item = item as? DroidItem else { throw POSIXError(.EINVAL) }
        return try await blocking {
            var consumed: FSItem.Attribute = []
            if newAttributes.isValid(.size), !item.isDirectory {
                let url = try self.ensureLocalCopy(item)
                let handle = try FileHandle(forWritingTo: url)
                try handle.truncate(atOffset: newAttributes.size)
                try handle.close()
                item.dirty = !item.isLocalOnly
                consumed.insert(.size)
                if item.openWriters <= 0 { try self.flush(item) }
            }
            // Ownership, permissions and timestamps are not stored on Android shared storage.
            for attribute: FSItem.Attribute in [.mode, .uid, .gid, .flags, .accessTime, .modifyTime,
                                                .changeTime, .birthTime, .backupTime, .addedTime]
            where newAttributes.isValid(attribute) {
                consumed.insert(attribute)
            }
            newAttributes.consumedAttributes = consumed
            return self.makeAttributes(item, try self.currentStat(item))
        }
    }

    func createItem(named name: FSFileName, type: FSItem.ItemType, inDirectory directory: FSItem,
                    attributes newAttributes: FSItem.SetAttributesRequest) async throws -> (FSItem, FSFileName) {
        guard let directory = directory as? DroidItem, let name = name.string else { throw POSIXError(.EINVAL) }
        guard type == .file || type == .directory else { throw POSIXError(.ENOTSUP) }
        let path = RemotePath.join(directory.path, name)
        return try await blocking {
            if let existing = self.lock.withLock({ self.byPath[path] }), (try? self.currentStat(existing)) != nil {
                throw POSIXError(.EEXIST)
            }
            let item = self.makeItem(path: path)
            if self.isLocalOnlyName(path) {
                guard type == .file else { throw POSIXError(.ENOTSUP) }
                item.isLocalOnly = true
                item.stat = RemoteFileStat(mode: 0o100644, size: 0, modificationDate: Date())
                _ = try self.ensureLocalCopy(item)
                return (item, FSFileName(string: name))
            }
            let absolute = try RemotePath.absolute(path)
            if type == .directory {
                try self.client.run(self.serial, "mkdir \(absolute.shellQuoted)")
            } else {
                try self.client.run(self.serial, "touch \(absolute.shellQuoted)")
            }
            item.statDate = .distantPast
            _ = try self.currentStat(item)
            self.invalidateListing(of: directory.path)
            return (item, FSFileName(string: name))
        }
    }

    func createSymbolicLink(named name: FSFileName, inDirectory directory: FSItem,
                            attributes newAttributes: FSItem.SetAttributesRequest,
                            linkContents contents: FSFileName) async throws -> (FSItem, FSFileName) {
        throw POSIXError(.ENOTSUP)
    }

    func createLink(to item: FSItem, named name: FSFileName, inDirectory directory: FSItem) async throws -> FSFileName {
        throw POSIXError(.ENOTSUP)
    }

    func removeItem(_ item: FSItem, named name: FSFileName, fromDirectory directory: FSItem) async throws {
        guard let item = item as? DroidItem, !item.isRoot else { throw POSIXError(.EPERM) }
        try await blocking {
            if !item.isLocalOnly {
                let path = try self.absolute(item)
                let isDirectory = try self.currentStat(item).isDirectory
                try self.client.run(self.serial, isDirectory ? "rmdir \(path.shellQuoted)" : "rm -f \(path.shellQuoted)")
            }
            self.forget(item)
            self.invalidateListing(of: RemotePath.parent(of: item.path))
        }
    }

    func renameItem(_ item: FSItem, inDirectory sourceDirectory: FSItem, named sourceName: FSFileName,
                    to destinationName: FSFileName, inDirectory destinationDirectory: FSItem,
                    overItem: FSItem?) async throws -> FSFileName {
        guard let item = item as? DroidItem, !item.isRoot,
              let destination = destinationDirectory as? DroidItem,
              let newName = destinationName.string else { throw POSIXError(.EINVAL) }
        let oldPath = item.path
        let newPath = RemotePath.join(destination.path, newName)
        return try await blocking {
            if !item.isLocalOnly {
                if self.isLocalOnlyName(newPath) { throw POSIXError(.EINVAL) }
                try self.flush(item)
                try self.client.run(self.serial, "mv -f \(try RemotePath.absolute(oldPath).shellQuoted) \(try RemotePath.absolute(newPath).shellQuoted)")
            }
            if let over = overItem as? DroidItem, over !== item { self.forget(over) }
            self.lock.withLock {
                let prefix = oldPath + "/"
                for (path, moved) in self.byPath where path == oldPath || path.hasPrefix(prefix) {
                    self.byPath[path] = nil
                    moved.path = newPath + path.dropFirst(oldPath.count)
                    self.byPath[moved.path] = moved
                }
                item.parentID = destination.id
            }
            item.statDate = .distantPast
            self.invalidateListing(of: RemotePath.parent(of: oldPath))
            self.invalidateListing(of: destination.path)
            return FSFileName(string: newName)
        }
    }

    func enumerateDirectory(_ directory: FSItem, startingAt cookie: FSDirectoryCookie, verifier: FSDirectoryVerifier,
                            attributes: FSItem.GetAttributesRequest?,
                            packer: FSDirectoryEntryPacker) async throws -> FSDirectoryVerifier {
        guard let directory = directory as? DroidItem else { throw POSIXError(.ENOTDIR) }
        return try await blocking {
            if cookie == .initial || directory.listing.isEmpty || directory.listingVerifier != verifier.rawValue {
                if cookie != .initial, directory.listingVerifier != 0, directory.listingVerifier != verifier.rawValue {
                    // The listing changed between pages; restart is the caller's job.
                }
                let absolute = try self.absolute(directory) + "/"
                let entries = try self.client.withSync(self.serial) { try $0.list(absolute) }
                var children: [DroidItem] = []
                for entry in entries where entry.stat.isDirectory || entry.stat.isRegularFile {
                    let child = self.makeItem(path: RemotePath.join(directory.path, entry.name))
                    if let old = child.stat, old.size != entry.stat.size || old.modificationDate != entry.stat.modificationDate {
                        self.dropChunks(of: child)
                    }
                    if !child.dirty {
                        child.stat = entry.stat
                        child.statDate = Date()
                    }
                    children.append(child)
                }
                // Mac-only items (volume icon, .DS_Store) are listed too so Finder sees them.
                let localOnly = self.lock.withLock {
                    self.items.values.filter { $0.isLocalOnly && RemotePath.parent(of: $0.path) == directory.path && !$0.isRoot }
                }
                children.append(contentsOf: localOnly.filter { item in !children.contains { $0 === item } })
                self.lock.withLock {
                    self.verifierCounter += 1
                    directory.listing = children
                    directory.listingVerifier = self.verifierCounter
                }
            }

            let listing = directory.listing
            var entries: [(name: String, type: FSItem.ItemType, id: UInt64, item: DroidItem?)] = []
            if attributes == nil {
                entries.append((".", .directory, directory.id, nil))
                entries.append(("..", .directory, directory.parentID, nil))
            }
            for child in listing {
                entries.append((child.name, child.isDirectory ? .directory : .file, child.id, child))
            }

            let start = Int(cookie.rawValue)
            guard start <= entries.count else { throw POSIXError(.EINVAL) }
            for index in start..<entries.count {
                let entry = entries[index]
                var entryAttributes: FSItem.Attributes?
                if attributes != nil, let item = entry.item, let stat = (item.dirty || item.isLocalOnly) ? try? self.currentStat(item) : item.stat {
                    entryAttributes = self.makeAttributes(item, stat)
                }
                let packed = packer.packEntry(name: FSFileName(string: entry.name), itemType: entry.type,
                                              itemID: FSItem.Identifier(rawValue: entry.id) ?? .invalid,
                                              nextCookie: FSDirectoryCookie(UInt64(index + 1)),
                                              attributes: entryAttributes)
                if !packed { break }
            }
            return FSDirectoryVerifier(directory.listingVerifier)
        }
    }

    func readSymbolicLink(_ item: FSItem) async throws -> FSFileName {
        throw POSIXError(.EINVAL)
    }
}

// MARK: - Open / close, read / write

extension DroidVolume: FSVolume.OpenCloseOperations {
    func openItem(_ item: FSItem, modes: FSVolume.OpenModes) async throws {
        guard let item = item as? DroidItem else { return }
        if modes.contains(.write) {
            lock.withLock { item.openWriters += 1 }
        }
    }

    func closeItem(_ item: FSItem, modes: FSVolume.OpenModes) async throws {
        guard let item = item as? DroidItem, modes.contains(.write) else { return }
        let shouldFlush = lock.withLock { () -> Bool in
            item.openWriters = max(0, item.openWriters - 1)
            return item.openWriters == 0 && item.dirty
        }
        if shouldFlush {
            try await blocking { try self.flush(item) }
        }
    }
}

extension DroidVolume: FSVolume.ReadWriteOperations {
    func read(from item: FSItem, at offset: off_t, length: Int,
              into buffer: FSMutableFileDataBuffer) async throws -> Int {
        guard let item = item as? DroidItem else { throw POSIXError(.EINVAL) }
        let data: Data = try await blocking {
            if let contents = item.virtualContents {
                guard offset < contents.count else { return Data() }
                return contents.subdata(in: Int(offset)..<min(contents.count, Int(offset) + length))
            }
            if let url = item.localURL {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                try handle.seek(toOffset: UInt64(offset))
                return try handle.read(upToCount: length) ?? Data()
            }
            let size = Int64(try self.currentStat(item).size)
            guard offset < size else { return Data() }
            return try self.readRemote(item, offset: offset, length: min(length, Int(size - offset)))
        }
        let count = min(data.count, buffer.length)
        _ = buffer.withUnsafeMutableBytes { pointer in
            data.copyBytes(to: pointer.bindMemory(to: UInt8.self), count: count)
        }
        return count
    }

    func write(contents: Data, to item: FSItem, at offset: off_t) async throws -> Int {
        guard let item = item as? DroidItem, item.virtualContents == nil else { throw POSIXError(.EACCES) }
        return try await blocking {
            let url = try self.ensureLocalCopy(item)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: contents)
            if !item.isLocalOnly { item.dirty = true }
            return contents.count
        }
    }
}

// MARK: - Extended attributes (kept in memory)

extension DroidVolume: FSVolume.XattrOperations {
    func xattr(named name: FSFileName, of item: FSItem) async throws -> Data {
        guard let item = item as? DroidItem, let key = name.string else { throw POSIXError(.EINVAL) }
        guard let value = lock.withLock({ item.xattrs[key] }) else { throw POSIXError(.ENOATTR) }
        return value
    }

    func setXattr(named name: FSFileName, to value: Data?, on item: FSItem, policy: FSVolume.SetXattrPolicy) async throws {
        guard let item = item as? DroidItem, let key = name.string else { throw POSIXError(.EINVAL) }
        try lock.withLock {
            let exists = item.xattrs[key] != nil
            switch policy {
            case .mustCreate where exists: throw POSIXError(.EEXIST)
            case .mustReplace where !exists: throw POSIXError(.ENOATTR)
            case .delete:
                guard exists else { throw POSIXError(.ENOATTR) }
                item.xattrs[key] = nil
            default:
                item.xattrs[key] = value ?? Data()
            }
        }
    }

    func xattrs(of item: FSItem) async throws -> [FSFileName] {
        guard let item = item as? DroidItem else { throw POSIXError(.EINVAL) }
        return lock.withLock { item.xattrs.keys.sorted().map { FSFileName(string: $0) } }
    }
}
