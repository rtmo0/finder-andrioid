import AppKit
import Observation

@MainActor
@Observable
final class AppModel {
    enum ADBStatus: Equatable {
        case starting
        case ready
        case failed(String)
    }

    private(set) var devices: [ADBDevice] = []
    private(set) var infos: [String: DeviceInfo] = [:]
    /// Full details for the device window, loaded on demand.
    private(set) var details: [String: DeviceDetails] = [:]
    private var syncControllers: [String: SyncController] = [:]
    private let deviceWindows = DeviceWindows()
    private var knownOnline: Set<String> = []
    private(set) var adbStatus: ADBStatus = .starting
    var lastError: String?

    let backups = BackupManager()
    private let client = ADBClient.shared
    /// Mounts each connected phone as an FSKit volume in Finder.
    private let mounter = VolumeMounter()

    /// How a device currently shows up in Finder.
    enum FinderState: Equatable {
        case volumeModuleOff          // FSKit module switched off in System Settings
        case mounting
        case mounted(URL)
        case ejected
        case notMounted
    }
    private var refreshTimer: Timer?
    private var started = false

    var onlineDevices: [ADBDevice] { devices.filter(\.isOnline) }

    func start() {
        guard !started else { return }
        started = true

        let thread = Thread { [weak self, client] in
            while true {
                do {
                    try ADBTool.ensureServer(client: client)
                    Task { @MainActor in self?.adbStatus = .ready }
                    try client.trackDevices { devices in
                        Task { @MainActor in self?.update(devices) }
                    }
                } catch {
                    let message = error.localizedDescription
                    Task { @MainActor in
                        self?.adbStatus = .failed(message)
                        self?.update([])
                    }
                }
                Thread.sleep(forTimeInterval: 3)
            }
        }
        thread.name = "adb-track-devices"
        thread.start()

        // Pick up changes made on the phone itself and refresh battery / storage.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func update(_ newDevices: [ADBDevice]) {
        devices = newDevices
        let online = Set(newDevices.filter(\.isOnline).map(\.serial))
        for serial in online.subtracting(knownOnline) {
            Task { await deviceConnected(serial) }
        }
        knownOnline = online
        infos = infos.filter { key, _ in newDevices.contains { $0.serial == key && $0.isOnline } }
        Task { await syncFinder() }
        for device in onlineDevices where infos[device.serial] == nil {
            loadInfo(device.serial)
        }
    }

    func refresh() {
        Task { await syncFinder() }
        for device in onlineDevices {
            loadInfo(device.serial)
        }
    }

    private func loadInfo(_ serial: String) {
        Task.detached { [client] in
            guard let info = try? DeviceInfo.load(serial: serial, client: client) else { return }
            await MainActor.run { self.infos[serial] = info }
        }
    }

    // MARK: Device window

    func loadDetails(_ serial: String) async {
        let client = client
        let loaded = await Task.detached { try? DeviceDetails.load(serial: serial, client: client) }.value
        guard let loaded else { return }
        details[serial] = loaded
        syncControllers[serial]?.adopt(deviceKey: loaded.serialNumber)
    }

    /// Like plugging in an iPhone: show the device page and sync if the user asked for that.
    private func deviceConnected(_ serial: String) async {
        await loadDetails(serial)
        let controller = syncController(for: serial)
        if controller.settings.openWindowOnConnect {
            openDeviceWindow(serial)
        }
        if controller.settings.syncAutomatically, controller.settings.isAnythingEnabled {
            runSync(serial)
        }
    }

    func openDeviceWindow(_ serial: String) {
        deviceWindows.show(serial: serial, model: self)
    }

    func openBackupsWindow() {
        deviceWindows.showBackups(model: self)
    }

    /// Sync button / automatic sync: optionally back up first, then sync media.
    func runSync(_ serial: String) {
        let controller = syncController(for: serial)
        let syncNow = { [weak self] in
            controller.sync { Task { await self?.loadDetails(serial) } }
        }
        if controller.settings.backUpBeforeSync {
            backups.backup(serial: serial) { syncNow() }
        } else {
            syncNow()
        }
    }

    func syncController(for serial: String) -> SyncController {
        if let existing = syncControllers[serial] { return existing }
        let key = details[serial]?.serialNumber ?? ""
        let controller = SyncController(serial: serial, deviceKey: key.isEmpty ? serial : key)
        syncControllers[serial] = controller
        return controller
    }

    // MARK: Finder

    private func syncFinder() async {
        await mounter.sync(with: onlineDevices)
    }

    func finderState(for serial: String) -> FinderState {
        if !mounter.moduleEnabled { return .volumeModuleOff }
        if let url = mounter.mounts[serial] { return .mounted(url) }
        if mounter.mounting.contains(serial) { return .mounting }
        if mounter.isEjected(serial) { return .ejected }
        return .notMounted
    }

    var finderError: String? { mounter.lastError }

    func eject(_ serial: String) {
        Task { await mounter.eject(serial) }
    }

    func mountAgain(_ serial: String) {
        guard let device = devices.first(where: { $0.serial == serial }) else { return }
        Task { await mounter.remount(device) }
    }

    func openFinderExtensionSettings() {
        mounter.openSettings()
    }

    func revealInFinder(_ serial: String) {
        if case .mounted(let url) = finderState(for: serial) {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Device actions

    func takeScreenshot(_ serial: String) {
        let name = devices.first { $0.serial == serial }?.displayName ?? "Android"
        Task.detached { [client] in
            do {
                let png = try client.execData(serial, "screencap -p")
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
                let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
                let url = desktop.appendingPathComponent("Screenshot \(name) \(formatter.string(from: Date())).png")
                try png.write(to: url)
                await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            } catch {
                await MainActor.run { self.lastError = error.localizedDescription }
            }
        }
    }

    func installAPK(_ serial: String) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: "apk")!]
        panel.allowsMultipleSelection = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task.detached {
            for url in urls {
                do {
                    try ADBTool.run(["-s", serial, "install", "-r", url.path])
                } catch {
                    await MainActor.run { self.lastError = "\(url.lastPathComponent): \(error.localizedDescription)" }
                }
            }
        }
    }
}
