import AppKit
import Observation

@MainActor
@Observable
final class BackupManager {
    struct Job: Identifiable {
        enum Kind { case backup, restore }
        let id = UUID()
        let kind: Kind
        let serial: String
        var progress = BackupProgress(phase: "Preparing…", fraction: nil)
    }

    private(set) var snapshots: [BackupSnapshot] = []
    private(set) var job: Job?
    var lastMessage: String?
    var options = BackupOptions()

    private let cancelFlag = CancelFlag()

    init() {
        reload()
    }

    func reload() {
        snapshots = BackupStore.snapshots()
    }

    func backup(serial: String, onFinished: (@MainActor () -> Void)? = nil) {
        start(.backup, serial: serial, onFinished: onFinished) { engine, options in
            let snapshot = try engine.backup(options: options)
            let saved = ByteCountFormatter.string(fromByteCount: snapshot.manifest.totalBytes - snapshot.manifest.transferredBytes,
                                                  countStyle: .file)
            return "Backup created: \(snapshot.manifest.fileCount) files, \(snapshot.manifest.apps.count) apps. "
                + "Reused from previous backup: \(saved)."
        }
    }

    func restore(_ snapshot: BackupSnapshot, to serial: String) {
        let alert = NSAlert()
        alert.messageText = "Restore backup from \(snapshot.manifest.createdAt.formatted())?"
        alert.informativeText = "Files with the same names on the phone will be overwritten. Apps missing on the phone will be installed."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        start(.restore, serial: serial) { engine, options in
            try engine.restore(snapshot, options: options)
            return "Backup restored."
        }
    }

    func cancel() {
        cancelFlag.set(true)
    }

    func reveal(_ snapshot: BackupSnapshot) {
        NSWorkspace.shared.activateFileViewerSelecting([snapshot.url])
    }

    func delete(_ snapshot: BackupSnapshot) {
        let alert = NSAlert()
        alert.messageText = "Delete this backup?"
        alert.informativeText = "\(snapshot.manifest.deviceName), \(snapshot.manifest.createdAt.formatted())"
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try BackupStore.delete(snapshot)
        } catch {
            lastMessage = error.localizedDescription
        }
        reload()
    }

    private func start(_ kind: Job.Kind, serial: String, onFinished: (@MainActor () -> Void)? = nil,
                       work: @escaping @Sendable (BackupEngine, BackupOptions) throws -> String) {
        guard job == nil else { onFinished?(); return }
        job = Job(kind: kind, serial: serial)
        lastMessage = nil
        cancelFlag.set(false)
        let options = options
        let flag = cancelFlag

        Task.detached {
            let engine = BackupEngine(serial: serial, isCancelled: { flag.get() }) { progress in
                Task { @MainActor in self.job?.progress = progress }
            }
            let message: String
            do {
                message = try work(engine, options)
            } catch {
                message = error.localizedDescription
            }
            await MainActor.run {
                self.job = nil
                self.lastMessage = message
                self.reload()
                onFinished?()
            }
        }
    }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set(_ newValue: Bool) { lock.withLock { value = newValue } }
    func get() -> Bool { lock.withLock { value } }
}
