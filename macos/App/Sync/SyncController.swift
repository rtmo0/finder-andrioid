import AppKit
import Observation

/// Runs media sync for one device and holds its settings and progress for the device window.
@MainActor
@Observable
final class SyncController {
    let serial: String
    private(set) var deviceKey: String
    var settings: SyncSettings {
        didSet { settings.save(deviceKey: deviceKey) }
    }
    private(set) var progress: BackupProgress?
    private(set) var lastMessage: String?
    private(set) var lastSync: Date?
    private let cancelFlag = CancelFlag()

    var isRunning: Bool { progress != nil }

    init(serial: String, deviceKey: String) {
        self.serial = serial
        self.deviceKey = deviceKey
        settings = SyncSettings.load(deviceKey: deviceKey)
        lastSync = UserDefaults.standard.object(forKey: "sync.\(deviceKey).last") as? Date
    }

    /// Switches to the stable hardware serial once it is known, keeping the same settings across USB/Wi-Fi.
    func adopt(deviceKey newKey: String) {
        guard !newKey.isEmpty, newKey != deviceKey else { return }
        deviceKey = newKey
        settings = SyncSettings.load(deviceKey: newKey)
        lastSync = UserDefaults.standard.object(forKey: "sync.\(newKey).last") as? Date
    }

    func chooseFolder(for keyPath: WritableKeyPath<SyncSettings, SyncSettings.Pair>, prompt: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = prompt
        if let current = settings[keyPath: keyPath].macFolder {
            panel.directoryURL = URL(fileURLWithPath: current)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings[keyPath: keyPath].macFolder = url.path
        settings[keyPath: keyPath].enabled = true
    }

    func sync(onFinished: @escaping @MainActor () -> Void = {}) {
        guard !isRunning, settings.isAnythingEnabled else { return }
        progress = BackupProgress(phase: "Preparing…", fraction: nil)
        lastMessage = nil
        cancelFlag.set(false)
        let settings = settings
        let serial = serial
        let flag = cancelFlag

        Task.detached {
            let engine = MediaSyncEngine(serial: serial, isCancelled: { flag.get() }) { progress in
                Task { @MainActor in
                    if self.progress != nil { self.progress = progress }
                }
            }
            let message: String
            let succeeded: Bool
            do {
                message = try engine.run(settings).description
                succeeded = true
            } catch {
                message = error.localizedDescription
                succeeded = false
            }
            await MainActor.run {
                self.progress = nil
                self.lastMessage = message
                if succeeded {
                    self.lastSync = Date()
                    UserDefaults.standard.set(self.lastSync, forKey: "sync.\(self.deviceKey).last")
                }
                onFinished()
            }
        }
    }

    func cancel() {
        cancelFlag.set(true)
    }
}
