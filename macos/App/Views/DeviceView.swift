import SwiftUI

/// The device page: summary, software and hardware details, media sync and a storage bar with a Sync button.
struct DeviceView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case general = "General"
        case music = "Music"
        case movies = "Movies"
        case photos = "Photos"
        case files = "Files"
        case info = "Info"
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var model
    let serial: String
    @State private var tab: Tab = .general

    var body: some View {
        let device = model.devices.first { $0.serial == serial && $0.isOnline }
        Group {
            if device != nil {
                let sync = model.syncController(for: serial)
                VStack(spacing: 0) {
                    header
                    Picker("", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .padding(.horizontal, 24)
                    .padding(.bottom, 12)
                    Divider()
                    ScrollView {
                        content(sync: sync)
                            .padding(24)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                    bottomBar(sync: sync)
                }
            } else {
                ContentUnavailableView("Phone not connected", systemImage: "smartphone",
                                       description: Text("Connect it with a USB cable and allow USB debugging."))
            }
        }
        .frame(minWidth: 720, minHeight: 560)
        .task(id: serial) { await model.loadDetails(serial) }
        .navigationTitle(model.details[serial]?.title ?? "Android")
    }

    // MARK: Header

    private var header: some View {
        let details = model.details[serial]
        return HStack(alignment: .center, spacing: 20) {
            Image("PhoneImage")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 84, height: 120)
            VStack(alignment: .leading, spacing: 4) {
                Text(details?.title ?? "Loading…")
                    .font(.system(size: 26, weight: .bold))
                Text(details?.subtitle ?? " ")
                    .foregroundStyle(.secondary)
                if let details, !details.androidVersion.isEmpty {
                    Text("Android \(details.androidVersion) · \(details.buildNumber)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                Button("Open in Finder") { model.revealInFinder(serial) }
                Button("Back Up Now") { model.backups.backup(serial: serial) }
                    .disabled(model.backups.job != nil)
            }
        }
        .padding(24)
    }

    // MARK: Tabs

    @ViewBuilder
    private func content(sync: SyncController) -> some View {
        switch tab {
        case .general: generalTab(sync: sync)
        case .info: infoTab
        case .music:
            syncPane(sync: sync, keyPath: \.music, title: "Sync music onto your phone",
                     macLabel: "Music folder on this Mac",
                     note: "Copies new and changed songs (MP3, AAC, FLAC, WAV, OGG…) from the Mac folder to the phone. Nothing is deleted on either side.")
        case .movies:
            syncPane(sync: sync, keyPath: \.movies, title: "Sync movies onto your phone",
                     macLabel: "Movies folder on this Mac",
                     note: "Copies new and changed videos (MP4, MOV, MKV…) from the Mac folder to the phone. Nothing is deleted on either side.")
        case .photos:
            VStack(alignment: .leading, spacing: 24) {
                syncPane(sync: sync, keyPath: \.photosToMac, title: "Import photos and videos from your phone",
                         macLabel: "Save to this folder on the Mac",
                         note: "Copies new photos and videos from the phone folder (camera photos are in DCIM) to the Mac.")
                syncPane(sync: sync, keyPath: \.photosToPhone, title: "Copy photos from this Mac to your phone",
                         macLabel: "Photos folder on this Mac",
                         note: "Copies new pictures and videos from the Mac folder to the phone. They appear in the phone's gallery.")
            }
        case .files:
            VStack(alignment: .leading, spacing: 12) {
                Text("Files on your phone").font(.title3.weight(.semibold))
                Text("Browse, copy, rename and delete files on the phone right in Finder. Drag files onto it to copy them over.")
                    .foregroundStyle(.secondary)
                Button("Open in Finder") { model.revealInFinder(serial) }
            }
        }
    }

    /// Labels on the left, content on the right — like a phone's summary page.
    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(label + ":")
                .font(.body.weight(.semibold))
                .frame(width: 110, alignment: .trailing)
            VStack(alignment: .leading, spacing: 10) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func generalTab(sync: SyncController) -> some View {
        let details = model.details[serial]
        let key = details?.serialNumber ?? ""
        let latest = model.backups.snapshots.first { $0.manifest.deviceKey == key }
        return VStack(alignment: .leading, spacing: 22) {
            row("Software") {
                Text(details.map { "Android \($0.androidVersion)" } ?? "…")
                if let details {
                    Text("Security update \(details.securityPatch) · Build \(details.buildNumber)")
                        .foregroundStyle(.secondary)
                }
                Text("Updates for Android are installed on the phone: Settings → System → Software updates.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Divider()
            row("Backups") {
                Text("Back up the files in your phone's storage and its installed apps to this Mac.")
                HStack(alignment: .top) {
                    Text(latest.map { "Last backup to this Mac: \($0.manifest.createdAt.formatted(date: .numeric, time: .shortened))" }
                         ?? "This phone hasn't been backed up to this Mac yet.")
                    Spacer()
                    VStack(alignment: .trailing, spacing: 8) {
                        Button("Back Up Now") { model.backups.backup(serial: serial) }
                            .disabled(model.backups.job != nil)
                        Button("Restore Backup…") { openBackups() }
                            .disabled(latest == nil)
                    }
                }
                Button("Manage Backups…") { openBackups() }
                if let job = model.backups.job, job.serial == serial {
                    ProgressView(value: job.progress.fraction ?? 0) { Text(job.progress.phase).font(.caption) }
                }
            }
            Divider()
            row("Options") {
                Toggle("Open this window when the phone is connected", isOn: option(sync, \.openWindowOnConnect))
                Toggle("Automatically sync when this phone is connected", isOn: option(sync, \.syncAutomatically))
                Toggle("Back up before syncing", isOn: option(sync, \.backUpBeforeSync))
            }
        }
    }

    private var infoTab: some View {
        let details = model.details[serial]
        return VStack(alignment: .leading, spacing: 18) {
            infoSection("Hardware", rows: [
                ("Model", details.map { "\($0.manufacturer.capitalized) \($0.model)" }),
                ("Codename", details?.deviceCode),
                ("Chipset", details?.chipset),
                ("Memory", details?.memoryBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory) }),
                ("Display", details?.screen),
                ("Serial number", details?.serialNumber),
            ])
            infoSection("Software", rows: [
                ("Android", details.map { "\($0.androidVersion) (API \($0.sdk))" }),
                ("Security update", details?.securityPatch),
                ("Build", details?.buildNumber),
            ])
            infoSection("Battery", rows: [
                ("Charge", details?.batteryLevel.map { "\($0)%" + ((details?.isCharging ?? false) ? ", charging" : "") }),
                ("Health", details?.batteryHealth),
                ("Temperature", details?.batteryTemperature.map { String(format: "%.1f °C", $0) }),
            ])
        }
    }

    private func option(_ sync: SyncController, _ keyPath: WritableKeyPath<SyncSettings, Bool>) -> Binding<Bool> {
        Binding(get: { sync.settings[keyPath: keyPath] }, set: { sync.settings[keyPath: keyPath] = $0 })
    }

    private func openBackups() {
        model.openBackupsWindow()
    }

    private func infoSection(_ title: String, rows: [(String, String?)]) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline).padding(.bottom, 2)
                ForEach(rows.filter { !($0.1 ?? "").isEmpty }, id: \.0) { label, value in
                    HStack(alignment: .firstTextBaseline) {
                        Text(label).foregroundStyle(.secondary).frame(width: 140, alignment: .leading)
                        Text(value ?? "").textSelection(.enabled)
                        Spacer()
                    }
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func syncPane(sync: SyncController, keyPath: WritableKeyPath<SyncSettings, SyncSettings.Pair>,
                          title: String, macLabel: String, note: String) -> some View {
        let pair = sync.settings[keyPath: keyPath]
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: Binding(
                    get: { pair.enabled && pair.macFolder != nil },
                    set: { enabled in
                        if enabled && pair.macFolder == nil {
                            sync.chooseFolder(for: keyPath, prompt: macLabel)
                        } else {
                            sync.settings[keyPath: keyPath].enabled = enabled
                        }
                    }
                )) {
                    Text(title).font(.headline)
                }
                HStack {
                    Text(macLabel).foregroundStyle(.secondary).frame(width: 200, alignment: .leading)
                    Text(pair.macFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Not chosen")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Choose…") { sync.chooseFolder(for: keyPath, prompt: macLabel) }
                }
                HStack {
                    Text("Folder on the phone").foregroundStyle(.secondary).frame(width: 200, alignment: .leading)
                    TextField("Folder", text: Binding(
                        get: { sync.settings[keyPath: keyPath].phoneFolder },
                        set: { sync.settings[keyPath: keyPath].phoneFolder = $0 }
                    ))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                    Spacer()
                }
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Bottom bar

    private func bottomBar(sync: SyncController) -> some View {
        HStack(alignment: .center, spacing: 16) {
            if let progress = sync.progress {
                VStack(alignment: .leading, spacing: 4) {
                    Text(progress.phase).font(.callout.weight(.medium))
                    if let fraction = progress.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView().progressViewStyle(.linear)
                    }
                    Text(progress.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Button("Stop") { sync.cancel() }
            } else {
                StorageBar(details: model.details[serial])
                VStack(alignment: .trailing, spacing: 4) {
                    Button("Sync") { model.runSync(serial) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!sync.settings.isAnythingEnabled)
                    if let message = sync.lastMessage {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    } else if let last = sync.lastSync {
                        Text("Last synced \(last.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.bar)
    }
}

/// Coloured storage usage bar with a legend, like a phone's storage summary.
struct StorageBar: View {
    let details: DeviceDetails?

    static func color(_ kind: DeviceDetails.StorageCategory.Kind) -> Color {
        switch kind {
        case .photos: return .orange
        case .videos: return .pink
        case .music: return .purple
        case .documents: return .blue
        case .system: return .gray
        }
    }

    var body: some View {
        let total = max(Double(details?.storageTotal ?? 0), 1)
        let categories = (details?.categories ?? []).filter { $0.bytes > 0 }
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                HStack(spacing: 1) {
                    ForEach(categories) { category in
                        Rectangle()
                            .fill(Self.color(category.kind))
                            .frame(width: max(2, geometry.size.width * Double(category.bytes) / total))
                            .help("\(category.kind.rawValue): \(ByteCountFormatter.string(fromByteCount: category.bytes, countStyle: .file))")
                    }
                    Rectangle().fill(.quaternary)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .frame(height: 14)
            HStack(spacing: 12) {
                ForEach(categories) { category in
                    HStack(spacing: 4) {
                        Circle().fill(Self.color(category.kind)).frame(width: 8, height: 8)
                        Text(category.kind.rawValue)
                    }
                }
                Spacer()
                if let details, details.storageTotal > 0 {
                    Text("\(ByteCountFormatter.string(fromByteCount: details.storageFree, countStyle: .file)) free")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
