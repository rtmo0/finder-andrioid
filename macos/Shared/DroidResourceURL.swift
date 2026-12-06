import Foundation

/// Resource URL format: finderdroid://device?serial=<adb serial>&name=<volume name>
enum DroidResourceURL {
    static let scheme = "finderdroid"

    static func make(serial: String, name: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "device"
        components.queryItems = [URLQueryItem(name: "serial", value: serial), URLQueryItem(name: "name", value: name)]
        return components.url!
    }

    static func parse(_ url: URL) -> (serial: String, name: String)? {
        guard url.scheme?.lowercased() == scheme,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let serial = items.first(where: { $0.name == "serial" })?.value, !serial.isEmpty else { return nil }
        let name = items.first(where: { $0.name == "name" })?.value ?? "Android"
        return (serial, name)
    }
}
