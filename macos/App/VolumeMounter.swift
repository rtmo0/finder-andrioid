import AppKit
import FSKit
import Observation

/// Mounts each connected phone as an FSKit volume ("Pixel 6a" in Finder's sidebar, with an eject button).
@MainActor
@Observable
final class VolumeMounter {
    static let moduleBundleID = "dev.rtmo0.FinderDroid.FS"

    private(set) var mounts: [String: URL] = [:]
    private(set) var moduleInstalled = true
    private(set) var moduleEnabled = true
    private(set) var mounting: Set<String> = []
    var lastError: String?

    /// Phones the user ejected; they stay unmounted until they are unplugged and plugged back in.
    private var ejected: Set<String> = []
    /// Mount points we are unmounting ourselves (so the unmount notification isn't taken as an eject).
    private var expectedUnmounts: Set<String> = []
    private var observer: NSObjectProtocol?

    init() {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main
        ) { [weak self] note in
            let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            MainActor.assumeIsolated { self?.volumeDidUnmount(url) }
        }
        unmountStaleVolumes()
    }

    func isEjected(_ serial: String) -> Bool { ejected.contains(serial) }

    /// Brings mounts in line with the connected devices.
    func sync(with devices: [ADBDevice]) async {
        await refreshModuleState()
        let online = Set(devices.map(\.serial))
        ejected.formIntersection(online)
        for serial in mounts.keys where !online.contains(serial) {
            await unmount(serial)
        }
        guard moduleEnabled else { return }
        for device in devices where mounts[device.serial] == nil
            && !mounting.contains(device.serial) && !ejected.contains(device.serial) {
            await mount(device)
        }
    }

    func mount(_ device: ADBDevice) async {
        mounting.insert(device.serial)
        defer { mounting.remove(device.serial) }
        do {
            #if compiler(>=6.4) // Xcode 27 / macOS 27 SDK
            let resource = FSGenericURLResource(url: DroidResourceURL.make(serial: device.serial, name: device.displayName))
            let url = try await FSClient.shared.mountSingleVolume(resource: resource, bundleID: Self.moduleBundleID, options: [])
            mounts[device.serial] = url
            lastError = nil
            #else
            // Built with an older SDK (CI compile check): mounting isn't available.
            throw CocoaError(.featureUnsupported)
            #endif
        } catch {
            lastError = "Couldn't mount \(device.displayName): \(error.localizedDescription)"
        }
    }

    /// Eject from the app: unmount and don't remount until the phone is reconnected.
    func eject(_ serial: String) async {
        ejected.insert(serial)
        await unmount(serial)
    }

    /// Mount it again after an eject.
    func remount(_ device: ADBDevice) async {
        ejected.remove(device.serial)
        await mount(device)
    }

    private func unmount(_ serial: String) async {
        guard let url = mounts[serial] else { return }
        expectedUnmounts.insert(url.standardizedFileURL.path)
        do {
            try await FileManager.default.unmountVolume(at: url, options: [.withoutUI])
        } catch {
            // Already gone (e.g. the phone was unplugged first) — fine.
        }
        mounts[serial] = nil
    }

    private func volumeDidUnmount(_ url: URL?) {
        guard let path = url?.standardizedFileURL.path,
              let serial = mounts.first(where: { $0.value.standardizedFileURL.path == path })?.key else { return }
        mounts[serial] = nil
        if expectedUnmounts.remove(path) == nil {
            ejected.insert(serial) // ejected in Finder
        }
    }

    func refreshModuleState() async {
        do {
            let modules = try await FSClient.shared.installedExtensions
            let module = modules.first { $0.bundleIdentifier == Self.moduleBundleID }
            moduleInstalled = module != nil
            moduleEnabled = module?.isEnabled ?? false
        } catch {
            lastError = "FSKit: \(error.localizedDescription)"
        }
    }

    func openSettings() {
        #if compiler(>=6.4)
        _ = FSClient.shared.openFileSystemExtensionsSettings()
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    /// Volumes left over from a previous run (the app quit or crashed) are unmounted and mounted fresh.
    private func unmountStaleVolumes() {
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        for url in volumes {
            var info = statfs()
            guard statfs(url.path, &info) == 0 else { continue }
            let type = withUnsafeBytes(of: info.f_fstypename) { raw in
                String(cString: raw.bindMemory(to: CChar.self).baseAddress!)
            }
            if type.contains("droidfs") {
                expectedUnmounts.insert(url.standardizedFileURL.path)
                FileManager.default.unmountVolume(at: url, options: [.withoutUI]) { _ in }
            }
        }
    }
}
