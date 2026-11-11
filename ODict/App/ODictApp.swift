import SwiftUI
import AppKit
import KeyboardShortcuts
import HoverLookupKit

extension KeyboardShortcuts.Name {
    static let toggleDictionary = Self("toggleDictionary")
    static let selectedTextLookup = Self("selectedTextLookup")
    static let screenshotLookup = Self("screenshotLookup")
}

@main
enum ODictEntry {
    @MainActor static func main() async {
        if HoverLookupKit.ScreenTextService.isRecoveryWorker {
            let success = await HoverLookupKit.ScreenTextService.runRecoveryWorker()
            exit(success ? 0 : 1)
        }
        #if DEBUG
        do {
            try await DebugConfigurationReset.completeIfRequested()
        } catch {
            NSApplication.shared.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "无法完成配置重置"
            alert.informativeText = "\(error.localizedDescription)\n部分数据可能已清除。应用将退出，下次启动会重试重置。"
            alert.addButton(withTitle: "退出")
            alert.runModal()
            exit(1)
        }
        #endif
        HoverLookupKit.ScreenTextService.enableAutomaticRecovery()
        ODictApp.main()
    }
}

struct ODictApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene { Settings { EmptyView() } }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: ApplicationCoordinator?
    private var awaitingHistorySave = false
    #if DEBUG
    private(set) static weak var current: AppDelegate?
    private var debugResetRequested = false

    func requestDebugConfigurationReset() {
        guard !awaitingHistorySave else { return }
        debugResetRequested = true
        NSApp.terminate(nil)
    }
    #endif
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        Self.current = self
        #endif
        LifecycleDiagnostics.record("launch.begin")
        let coordinator = ApplicationCoordinator()
        self.coordinator = coordinator
        coordinator.start()
    }
    func applicationDidBecomeActive(_ notification: Notification) { coordinator?.becameActive() }
    func applicationDidResignActive(_ notification: Notification) { coordinator?.resignedActive() }
    func applicationDidChangeScreenParameters(_ notification: Notification) { coordinator?.screenChanged() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let coordinator else { return .terminateNow }
        guard !awaitingHistorySave else { return .terminateLater }
        awaitingHistorySave = true
        Task { @MainActor in
            let saved = await coordinator.prepareForTermination()
            #if DEBUG
            // The reset confirmation already authorizes discarding drafts/history.
            if self.debugResetRequested {
                self.awaitingHistorySave = false
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            #endif
            var shouldQuit = saved
            if !saved {
                let alert = NSAlert()
                alert.messageText = "部分查询历史尚未保存"
                alert.informativeText = "退出后，尚未写入磁盘的结果可能丢失。可以返回应用，检查磁盘空间或文件权限后重试。"
                alert.addButton(withTitle: "返回应用")
                alert.addButton(withTitle: "仍然退出")
                shouldQuit = alert.runModal() == .alertSecondButtonReturn
            }
            if shouldQuit {
                shouldQuit = await coordinator.prepareSettingsForTermination()
            }
            if !shouldQuit { coordinator.cancelTerminationPreparation() }
            self.awaitingHistorySave = false
            sender.reply(toApplicationShouldTerminate: shouldQuit)
        }
        return .terminateLater
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator?.reopen()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        HoverLookupKit.ScreenTextService.stopAutomaticRecovery()
        coordinator?.stop()
        coordinator = nil
        #if DEBUG
        if debugResetRequested { DebugConfigurationReset.schedule() }
        #endif
    }
}

#if DEBUG
/// Reset on the next cold launch, before any actors, windows or requests can
/// load old state. The marker survives failures so partial resets can be retried.
@MainActor
private enum DebugConfigurationReset {
    private static let pendingKey = "debug.resetAllConfigurationPending.v1"

    static func schedule() {
        UserDefaults.standard.set(true, forKey: pendingKey)
        UserDefaults.standard.synchronize()
    }

    static func completeIfRequested() async throws {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: pendingKey) else { return }
        guard let bundleID = Bundle.main.bundleIdentifier else {
            throw CocoaError(.fileReadUnknown)
        }
        try await KeychainStore.resetAllForDebug()
        // Delete only app-owned history; imported MDX/MDD and override files
        // remain in their original locations.
        let worker = BlockingWorkQueue(label: "com.touchany.odict.debug-reset")
        try await worker.perform {
            let manager = FileManager.default
            let history = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("com.touchany.odict.mac/TranslationHistory", isDirectory: true)
            if manager.fileExists(atPath: history.path) { try manager.removeItem(at: history) }
        }
        URLCache.shared.removeAllCachedResponses()
        defaults.removePersistentDomain(forName: bundleID)
        // Do not resurrect old welcome/history/shortcut values from a legacy container.
        defaults.set(true, forKey: "didMigrateUnsandboxedPreferencesV1")
        defaults.synchronize()
    }
}
#endif

// Shared native typography; system fallback preserves Chinese and IPA glyphs.
enum AppTypography {
    static let pageTitle = Font.system(size: 24, weight: .semibold)
    static let section = Font.system(size: 15, weight: .semibold)
    static let navigation = Font.system(size: 14, weight: .medium)
    static let body = Font.system(size: 14)
    static let secondary = Font.system(size: 13)
    static let caption = Font.system(size: 12)
    static let word = Font.system(size: 30, weight: .semibold)
    static let candidate = Font.system(size: 16, weight: .medium)
    static let search = NSFont.systemFont(ofSize: 16)
}
