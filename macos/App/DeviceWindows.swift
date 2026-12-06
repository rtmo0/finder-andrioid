import AppKit
import SwiftUI

/// Opens one device window per phone (AppKit-managed, so it can be opened from anywhere, e.g. on connect).
@MainActor
final class DeviceWindows: NSObject, NSWindowDelegate {
    private var windows: [String: NSWindow] = [:]
    private var backupsWindow: NSWindow?

    func showBackups(model: AppModel) {
        if backupsWindow == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: BackupsView().environment(model)))
            window.title = "Backups"
            window.setContentSize(NSSize(width: 640, height: 560))
            window.styleMask.insert(.resizable)
            window.isReleasedWhenClosed = false
            window.center()
            backupsWindow = window
        }
        backupsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func show(serial: String, model: AppModel) {
        if let window = windows[serial] {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let root = DeviceView(serial: serial).environment(model)
        let window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.title = model.details[serial]?.title ?? "Android"
        window.setContentSize(NSSize(width: 820, height: 660))
        window.styleMask.insert([.resizable, .fullSizeContentView])
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("DeviceWindow")
        window.center()
        windows[serial] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows = windows.filter { $0.value !== window }
    }
}
