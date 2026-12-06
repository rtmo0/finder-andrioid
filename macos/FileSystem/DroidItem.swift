import FSKit
import Foundation

/// A file or directory on the phone, addressed by its path relative to /storage/emulated/0.
final class DroidItem: FSItem {
    let id: UInt64
    var path: String
    var parentID: UInt64

    /// Last known metadata from the device and when it was fetched.
    var stat: RemoteFileStat?
    var statDate: Date = .distantPast

    /// Local copy used for writes (and for local-only items). Pushed to the phone on close.
    var localURL: URL?
    var dirty = false
    var openWriters = 0

    /// Items that live only on the Mac: Finder metadata (.DS_Store, AppleDouble) and the volume icon.
    var isLocalOnly = false
    var virtualContents: Data?

    /// Extended attributes are kept in memory (Android storage has none).
    var xattrs: [String: Data] = [:]

    /// Directory listing snapshot used across paged enumerateDirectory calls.
    var listing: [DroidItem] = []
    var listingVerifier: UInt64 = 0

    init(id: UInt64, path: String, parentID: UInt64) {
        self.id = id
        self.path = path
        self.parentID = parentID
        super.init()
    }

    var name: String { path.isEmpty ? "" : RemotePath.name(of: path) }
    var isRoot: Bool { path.isEmpty }
    var isDirectory: Bool { isRoot || (stat?.isDirectory ?? false) }

    static func isMacMetadata(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._") || name == ".localized"
            || name == ".fseventsd" || name == ".Spotlight-V100" || name == ".Trashes"
    }
}
