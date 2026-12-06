import Foundation

/// Everything shown on the device page: identity, software, hardware, battery and storage breakdown.
struct DeviceDetails: Sendable {
    struct StorageCategory: Identifiable, Sendable {
        enum Kind: String, CaseIterable, Sendable {
            case photos = "Photos"
            case videos = "Videos"
            case music = "Audio"
            case documents = "Documents"
            case system = "Apps & System"
        }
        let kind: Kind
        let bytes: Int64
        var id: String { kind.rawValue }
    }

    var serial = ""
    var serialNumber = ""
    var manufacturer = ""
    var model = ""
    var deviceCode = ""
    var androidVersion = ""
    var sdk = ""
    var securityPatch = ""
    var buildNumber = ""
    var chipset = ""
    var memoryBytes: Int64?
    var screen = ""
    var batteryLevel: Int?
    var isCharging = false
    var batteryHealth = ""
    var batteryTemperature: Double?
    var storageTotal: Int64 = 0
    var storageFree: Int64 = 0
    var categories: [StorageCategory] = []

    var title: String {
        model.isEmpty ? "Android" : model
    }

    var subtitle: String {
        var parts: [String] = []
        if !manufacturer.isEmpty { parts.append(manufacturer.capitalized) }
        if storageTotal > 0 { parts.append(ByteCountFormatter.string(fromByteCount: Self.marketingCapacity(storageTotal), countStyle: .file)) }
        if let batteryLevel { parts.append("Battery \(batteryLevel)%\(isCharging ? " ⚡︎" : "")") }
        return parts.joined(separator: " · ")
    }

    /// Rounds the usable capacity up to the size printed on the box (64, 128, 256 GB…).
    static func marketingCapacity(_ bytes: Int64) -> Int64 {
        var size: Int64 = 8_000_000_000
        while size < bytes { size *= 2 }
        return size
    }

    static func load(serial: String, client: ADBClient = .shared) throws -> DeviceDetails {
        var details = DeviceDetails()
        details.serial = serial
        let props = DeviceInfo.parseGetprop(try client.exec(serial, "getprop"))
        func prop(_ keys: String...) -> String {
            keys.lazy.compactMap { props[$0] }.first { !$0.isEmpty } ?? ""
        }
        details.serialNumber = prop("ro.serialno", "ro.boot.serialno")
        details.manufacturer = prop("ro.product.manufacturer", "ro.product.vendor.manufacturer")
        details.model = prop("ro.product.marketname", "ro.product.vendor.marketname", "ro.product.model")
        details.deviceCode = prop("ro.product.device")
        details.androidVersion = prop("ro.build.version.release")
        details.sdk = prop("ro.build.version.sdk")
        details.securityPatch = prop("ro.build.version.security_patch")
        details.buildNumber = prop("ro.build.display.id", "ro.build.id")
        let socMaker = prop("ro.soc.manufacturer")
        let socModel = prop("ro.soc.model", "ro.board.platform", "ro.hardware")
        details.chipset = [socMaker, socModel].filter { !$0.isEmpty }.joined(separator: " ")

        if let meminfo = try? client.exec(serial, "grep MemTotal /proc/meminfo"),
           let kb = meminfo.split(separator: " ", omittingEmptySubsequences: true).dropFirst().first.flatMap({ Int64($0) }) {
            details.memoryBytes = kb * 1024
        }
        if let size = try? client.exec(serial, "wm size") {
            details.screen = size.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }

        if let battery = try? client.exec(serial, "dumpsys battery") {
            let values = DeviceInfo.parseColonPairs(battery)
            details.batteryLevel = values["level"].flatMap { Int($0) }
            details.isCharging = values["status"] == "2"
            details.batteryHealth = Self.batteryHealth(values["health"])
            details.batteryTemperature = values["temperature"].flatMap { Double($0) }.map { $0 / 10 }
        }

        if let df = try? client.exec(serial, "df -k \(ADBClient.storageRoot)"),
           let last = df.split(whereSeparator: \.isNewline).last {
            let columns = last.split(separator: " ", omittingEmptySubsequences: true)
            if columns.count >= 4 {
                details.storageTotal = (Int64(columns[1]) ?? 0) * 1024
                details.storageFree = (Int64(columns[3]) ?? 0) * 1024
            }
        }
        details.categories = Self.loadCategories(serial: serial, client: client,
                                                 used: details.storageTotal - details.storageFree)
        return details
    }

    private static func loadCategories(serial: String, client: ADBClient, used: Int64) -> [StorageCategory] {
        let folders: [(StorageCategory.Kind, [String])] = [
            (.photos, ["DCIM", "Pictures"]),
            (.videos, ["Movies"]),
            (.music, ["Music", "Podcasts", "Audiobooks", "Recordings", "Ringtones", "Notifications", "Alarms"]),
            (.documents, ["Download", "Documents"]),
        ]
        let all = folders.flatMap(\.1).map { $0.shellQuoted }.joined(separator: " ")
        guard let output = try? client.exec(serial, "cd \(ADBClient.storageRoot) && du -sk \(all) 2>/dev/null") else { return [] }
        var sizes: [String: Int64] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "\t", maxSplits: 1)
            if parts.count == 2, let kb = Int64(parts[0].trimmingCharacters(in: .whitespaces)) {
                sizes[String(parts[1])] = kb * 1024
            }
        }
        var result = folders.map { kind, names in
            StorageCategory(kind: kind, bytes: names.reduce(0) { $0 + (sizes[$1] ?? 0) })
        }
        let media = result.reduce(0) { $0 + $1.bytes }
        result.append(StorageCategory(kind: .system, bytes: max(0, used - media)))
        return result
    }

    private static func batteryHealth(_ code: String?) -> String {
        switch code {
        case "2": return "Good"
        case "3": return "Overheat"
        case "4": return "Dead"
        case "5": return "Over voltage"
        case "6": return "Failure"
        case "7": return "Cold"
        case nil: return "Unknown"
        default: return "Code \(code!)"
        }
    }
}
