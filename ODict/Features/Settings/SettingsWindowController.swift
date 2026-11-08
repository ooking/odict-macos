import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private enum Layout {
        // Wide enough for dense pages such as the AI service list and dictionary
        // rows, while still fitting common small displays after clamping below.
        static let defaultWidth: CGFloat = 1040
        static let defaultHeight: CGFloat = 780
        static let minimumWidth: CGFloat = 760
        static let minimumHeight: CGFloat = 520
        static let screenMargin: CGFloat = 40
    }

    private var window: NSWindow?
    private var model: SettingsModel?
    var didSave: (() -> Void)?
    var visibilityChanged: ((Bool) -> Void)?

    func show(category: SettingsCategory? = nil) {
        if window == nil {
            let model = SettingsModel()
            model.category = category ?? .general
            model.didSave = { [weak self] in self?.didSave?() }
            // Leave room for every sidebar row, while fitting smaller displays.
            let visibleFrame = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800)
            let width = max(Layout.minimumWidth, min(Layout.defaultWidth, visibleFrame.width - Layout.screenMargin))
            let height = max(Layout.minimumHeight, min(Layout.defaultHeight, visibleFrame.height - Layout.screenMargin))
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "ODict 设置"
            window.minSize = NSSize(width: Layout.minimumWidth, height: Layout.minimumHeight)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentViewController = NSHostingController(rootView: SettingsView(model: model))
            window.center()
            self.model = model
            self.window = window
        }
        if let category { model?.category = category }
        visibilityChanged?(true)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    var isVisible: Bool { window?.isVisible ?? false }

    func close() {
        let closingWindow = window
        releaseWindow()
        closingWindow?.close()
    }

    func windowWillClose(_ notification: Notification) {
        releaseWindow()
    }

    private func releaseWindow() {
        guard window != nil else { return }
        model?.close()
        window?.delegate = nil
        window = nil
        model = nil
        visibilityChanged?(false)
    }
}
