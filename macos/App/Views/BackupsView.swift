import SwiftUI

struct BackupsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var backups = model.backups

        VStack(alignment: .leading, spacing: 16) {
            GroupBox("New Backup") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Files in phone storage (photos, videos, documents, downloads…)", isOn: $backups.options.includeFiles)
                    Toggle("Installed apps (APK files, without app data)", isOn: $backups.options.includeApps)
                    Text("Backups are incremental: unchanged files are not copied again. Android/data and Android/obb are not accessible without root and are skipped.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if model.onlineDevices.isEmpty {
                        Text("Connect your phone via USB and allow USB debugging.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(model.onlineDevices) { device in
                        HStack {
                            Image(systemName: "smartphone")
                            Text(model.infos[device.serial]?.title ?? device.displayName)
                            Spacer()
                            Button("Back Up Now") { backups.backup(serial: device.serial) }
                                .disabled(backups.job != nil
                                          || (!backups.options.includeFiles && !backups.options.includeApps))
                        }
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let job = backups.job {
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(job.progress.phase).font(.headline)
                            Spacer()
                            Button("Cancel") { backups.cancel() }
                        }
                        if let fraction = job.progress.fraction {
                            ProgressView(value: fraction)
                        } else {
                            ProgressView().progressViewStyle(.linear)
                        }
                        Text(job.progress.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(6)
                }
            }

            if let message = backups.lastMessage {
                Text(message).font(.callout)
            }

            Text("Backups").font(.headline)
            if backups.snapshots.isEmpty {
                Text("No backups yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(backups.snapshots) { snapshot in
                    SnapshotRow(snapshot: snapshot)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 560, minHeight: 480)
        .onAppear { backups.reload() }
    }
}

private struct SnapshotRow: View {
    @Environment(AppModel.self) private var model
    let snapshot: BackupSnapshot

    var body: some View {
        let manifest = snapshot.manifest
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(manifest.deviceName).font(.body.weight(.medium))
                Text("\(manifest.createdAt.formatted(date: .long, time: .shortened)) · Android \(manifest.androidVersion)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(manifest.fileCount) files · \(manifest.apps.count) apps · \(ByteCountFormatter.string(fromByteCount: manifest.totalBytes, countStyle: .file))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Menu("Restore") {
                if model.onlineDevices.isEmpty {
                    Text("No devices connected")
                }
                ForEach(model.onlineDevices) { device in
                    Button("To \(model.infos[device.serial]?.title ?? device.displayName)") {
                        model.backups.restore(snapshot, to: device.serial)
                    }
                }
            }
            .fixedSize()
            .disabled(model.backups.job != nil)
            Button {
                model.backups.reveal(snapshot)
            } label: {
                Image(systemName: "folder")
            }
            .help("Show in Finder")
            Button(role: .destructive) {
                model.backups.delete(snapshot)
            } label: {
                Image(systemName: "trash")
            }
            .help("Delete Backup")
            .disabled(model.backups.job != nil)
        }
        .padding(.vertical, 4)
    }
}
