import SwiftUI
import ServiceManagement

@main
struct FinderDroidApp: App {
    @State private var model: AppModel
    @State private var updater = Updater()
    @State private var launchAtLogin = LaunchAtLogin()

    init() {
        if CommandLine.arguments.contains("--uninstall") { Self.uninstall() }
        let model = AppModel()
        model.start()
        _model = State(initialValue: model)
    }

    /// Removes the login item registration, then quits.
    private static func uninstall() -> Never {
        try? SMAppService.mainApp.unregister()
        exit(0)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent(updater: updater, launchAtLogin: launchAtLogin)
                .environment(model)
        } label: {
            Image(systemName: model.onlineDevices.isEmpty ? "smartphone" : "smartphone.radiowaves.left.and.right")
        }
        .menuBarExtraStyle(.window)
    }
}
