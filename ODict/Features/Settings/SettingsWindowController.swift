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
    private var savingBeforeClose = false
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

    /// Only the AI prompts are not saved automatically. Ask before closing
    /// instead of dropping a pending prompt edit.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let model, model.ai.hasChanges else { return true }
        guard !savingBeforeClose else { return false }
        if model.ai.isSaving {
            // A write is already in flight: wait for it and close on its result
            // instead of re-persisting or canceling a keychain write halfway.
            savingBeforeClose = true
            model.ai.waitForSave { [weak self] success in self?.finishPendingClose(success) }
            return false
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "有未保存的 AI 设置"
        alert.informativeText = "部分更改尚未保存。关闭窗口会丢弃这些更改。"
        alert.addButton(withTitle: "保存并关闭")
        alert.addButton(withTitle: "放弃更改")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            savingBeforeClose = true
            model.ai.save { [weak self] success in self?.finishPendingClose(success) }
            return false
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    /// App termination closes windows without consulting `windowShouldClose`, so
    /// the same save/discard/cancel decision is offered explicitly instead of
    /// silently dropping unsaved changes.
    func confirmUnsavedAIChangesForTermination() async -> Bool {
        guard let model, model.ai.hasChanges else { return true }
        if model.ai.isSaving {
            let success = await waitForTerminationSave(model)
            if !success { presentSaveFailure() }
            return success
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "有未保存的 AI 设置"
        alert.informativeText = "部分更改尚未保存。退出应用会丢弃这些更改。"
        alert.addButton(withTitle: "保存并退出")
        alert.addButton(withTitle: "放弃更改")
        alert.addButton(withTitle: "取消")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let success = await saveForTermination(model)
            if !success { presentSaveFailure() }
            return success
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    private func saveForTermination(_ model: SettingsModel) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            model.ai.save { continuation.resume(returning: $0) }
        }
    }

    private func waitForTerminationSave(_ model: SettingsModel) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            model.ai.waitForSave { continuation.resume(returning: $0) }
        }
    }

    private func finishPendingClose(_ success: Bool) {
        guard savingBeforeClose else { return }
        savingBeforeClose = false
        // Defer one main-actor hop: a synchronous validation failure must not
        // present a modal alert from inside windowShouldClose.
        Task { @MainActor [weak self] in
            guard let self else { return }
            if success { self.window?.close() } else { self.presentSaveFailure() }
        }
    }

    private func presentSaveFailure() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "无法保存 AI 设置"
        alert.informativeText = model?.ai.message ?? "请检查配置与钥匙串后重试。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func releaseWindow() {
        guard window != nil else { return }
        savingBeforeClose = false
        // Flush page drafts while the hosting view still exists.
        NotificationCenter.default.post(name: .settingsWindowWillRelease, object: nil)
        model?.close()
        window?.delegate = nil
        window = nil
        model = nil
        visibilityChanged?(false)
    }
}
