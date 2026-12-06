import SwiftUI

struct MenuContent: View {
    @Environment(AppModel.self) private var model
    let updater: Updater
    let launchAtLogin: LaunchAtLogin

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch model.adbStatus {
            case .starting:
                Label("Starting adb…", systemImage: "hourglass")
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            case .ready:
                if model.devices.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No devices connected").font(.headline)
                        Text("Connect your phone via USB and turn on USB debugging in Developer options.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(model.devices) { device in
                    DeviceCard(device: device)
                }
            }

            if let error = launchAtLogin.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if let error = model.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .onTapGesture { model.lastError = nil }
            }

            Divider()

            HStack {
                Button("Backups…") { model.openBackupsWindow() }
                Spacer()
                Menu {
                    Button("About FinderDroid") {
                        NSApp.activate(ignoringOtherApps: true)
                        NSApp.orderFrontStandardAboutPanel(options: [
                            .credits: NSAttributedString(
                                string: "Your Android phone in Finder.\n\(AppLinks.repository.absoluteString)",
                                attributes: [.link: AppLinks.repository, .font: NSFont.systemFont(ofSize: 11)]),
                        ])
                    }
                    Divider()
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheckForUpdates)
                    Toggle("Automatically Check for Updates", isOn: Binding(
                        get: { updater.automaticallyChecks },
                        set: { updater.automaticallyChecks = $0 }
                    ))
                    Toggle("Open at Login", isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { launchAtLogin.set($0) }
                    ))
                    Divider()
                    Button("Refresh Devices") { model.refresh() }
                    Divider()
                    Button("GitHub Page") { NSWorkspace.shared.open(AppLinks.repository) }
                    Button("All Releases") { NSWorkspace.shared.open(AppLinks.releases) }
                    Button("Report an Issue…") { NSWorkspace.shared.open(AppLinks.issues) }
                    Divider()
                    Button("Quit FinderDroid") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            HStack(spacing: 4) {
                Text("FinderDroid \(AppLinks.version)")
                Text("·")
                Link("GitHub", destination: AppLinks.repository)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 340)
    }
}

private struct DeviceCard: View {
    @Environment(AppModel.self) private var model
    let device: ADBDevice

    var body: some View {
        let info = model.infos[device.serial]
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Image(systemName: "smartphone")
                    .font(.system(size: 28))
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info?.title ?? device.displayName).font(.headline)
                    if let info, !info.androidVersion.isEmpty {
                        Text("Android \(info.androidVersion) · \(device.isWireless ? "Wi-Fi" : "USB")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if device.isUnauthorized {
                        Text("Allow USB debugging on the phone's screen")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if !device.isOnline {
                        Text("State: \(device.state)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let level = info?.batteryLevel {
                    Label("\(level)%", systemImage: batterySymbol(level, charging: info?.isCharging ?? false))
                        .font(.caption)
                        .labelStyle(.titleAndIcon)
                }
            }

            if let total = info?.storageTotal, let free = info?.storageFree, total > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    ProgressView(value: Double(total - free), total: Double(total))
                    Text("\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free of \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if device.isOnline {
                finderStatus
                HStack {
                    Button("Device & Sync…") { model.openDeviceWindow(device.serial) }
                    Button("Screenshot") { model.takeScreenshot(device.serial) }
                    Button("APK…") { model.installAPK(device.serial) }
                }
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private var finderStatus: some View {
        switch model.finderState(for: device.serial) {
        case .volumeModuleOff:
            settingsHint("Turn on FinderDroid under File System Extensions to see the phone in Finder",
                         path: "General → Login Items & Extensions → File System Extensions")
        case .mounting:
            Label("Mounting in Finder…", systemImage: "hourglass")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .mounted:
            HStack {
                Button("Open in Finder") { model.revealInFinder(device.serial) }
                Button {
                    model.eject(device.serial)
                } label: {
                    Label("Eject", systemImage: "eject.fill")
                }
            }
            .controlSize(.small)
        case .ejected, .notMounted:
            HStack {
                Text(model.finderState(for: device.serial) == .ejected ? "Ejected" : "Not mounted")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Mount") { model.mountAgain(device.serial) }
                    .controlSize(.small)
            }
        }
        if let error = model.finderError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private func settingsHint(_ message: String, path: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
            Button("Open System Settings") { model.openFinderExtensionSettings() }
                .controlSize(.small)
            Text(path)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func batterySymbol(_ level: Int, charging: Bool) -> String {
        if charging { return "battery.100.bolt" }
        switch level {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }
}
