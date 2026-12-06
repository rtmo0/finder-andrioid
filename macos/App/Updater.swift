import AppKit
import Observation
import Sparkle

/// Sparkle auto-updates from GitHub Releases. The feed is appcast.xml attached to the latest
/// release (SUFeedURL in Info.plist); every update is verified with the EdDSA key SUPublicEDKey.
@MainActor
@Observable
final class Updater {
    private let controller: SPUStandardUpdaterController
    private(set) var canCheckForUpdates = false
    private var observation: NSKeyValueObservation?

    init() {
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let value = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheckForUpdates = value }
        }
    }

    var automaticallyChecks: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    var lastCheck: Date? { controller.updater.lastUpdateCheckDate }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }
}

enum AppLinks {
    static let repository = URL(string: "https://github.com/rtmo0/macos-finder-android")!
    static let releases = URL(string: "https://github.com/rtmo0/macos-finder-android/releases")!
    static let issues = URL(string: "https://github.com/rtmo0/macos-finder-android/issues/new")!

    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }
}
