import Foundation
import Observation
import ServiceManagement

/// "Open at Login" via SMAppService. FinderDroid has to be running to notice phones being
/// plugged in and add them to Finder, so it enables itself on first launch; the user can turn it off.
@MainActor
@Observable
final class LaunchAtLogin {
    private static let configuredKey = "launchAtLoginConfigured"

    private(set) var isEnabled = false
    var lastError: String?

    init() {
        // Only the installed copy enables itself; debug builds from DerivedData stay out of Login Items.
        let installed = Bundle.main.bundlePath.hasPrefix("/Applications/")
        if installed, !UserDefaults.standard.bool(forKey: Self.configuredKey) {
            UserDefaults.standard.set(true, forKey: Self.configuredKey)
            set(true)
        }
        refresh()
    }

    func refresh() {
        isEnabled = SMAppService.mainApp.status == .enabled
    }

    func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lastError = nil
        } catch {
            lastError = "Open at Login: \(error.localizedDescription)"
        }
        refresh()
    }
}
