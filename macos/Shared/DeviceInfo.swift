import Foundation

/// Human-facing summary of an Android device, gathered via getprop / dumpsys / df.
public struct DeviceInfo: Hashable, Sendable {
    public var manufacturer: String = ""
    public var model: String = ""
    public var androidVersion: String = ""
    public var sdk: String = ""
    public var batteryLevel: Int?
    public var isCharging: Bool = false
    public var storageTotal: Int64?
    public var storageFree: Int64?

    public var title: String {
        let name = [manufacturer.capitalized, model].filter { !$0.isEmpty }.joined(separator: " ")
        return name.isEmpty ? "Android" : name
    }

    public static func load(serial: String, client: ADBClient = .shared) throws -> DeviceInfo {
        var info = DeviceInfo()
        let props = parseGetprop(try client.exec(serial, "getprop"))
        info.manufacturer = props["ro.product.manufacturer"] ?? ""
        info.model = props["ro.product.model"] ?? ""
        info.androidVersion = props["ro.build.version.release"] ?? ""
        info.sdk = props["ro.build.version.sdk"] ?? ""

        if let battery = try? client.exec(serial, "dumpsys battery") {
            let values = parseColonPairs(battery)
            info.batteryLevel = values["level"].flatMap { Int($0) }
            // status 2 = charging, 5 = full
            info.isCharging = values["status"] == "2"
        }

        if let df = try? client.exec(serial, "df -k \(ADBClient.storageRoot)") {
            let lines = df.split(whereSeparator: \.isNewline)
            if let last = lines.last {
                let columns = last.split(separator: " ", omittingEmptySubsequences: true)
                if columns.count >= 4, let total = Int64(columns[1]), let free = Int64(columns[3]) {
                    info.storageTotal = total * 1024
                    info.storageFree = free * 1024
                }
            }
        }
        return info
    }

    static func parseGetprop(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            // [key]: [value]
            guard line.hasPrefix("["), let sep = line.range(of: "]: [") else { continue }
            let key = line[line.index(after: line.startIndex)..<sep.lowerBound]
            var value = line[sep.upperBound...]
            if value.hasSuffix("]") { value = value.dropLast() }
            result[String(key)] = String(value)
        }
        return result
    }

    static func parseColonPairs(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let kv = line.split(separator: ":", maxSplits: 1)
            guard kv.count == 2 else { continue }
            result[kv[0].trimmingCharacters(in: .whitespaces)] = kv[1].trimmingCharacters(in: .whitespaces)
        }
        return result
    }
}
