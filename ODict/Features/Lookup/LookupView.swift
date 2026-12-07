import SwiftUI
import AppKit

enum LookupWindowLayout {
    static let defaultSize = NSSize(width: 480, height: 600)
    static let minimumCaptureSize = NSSize(width: 400, height: 220)
    static let minimumSize = NSSize(width: 440, height: 360)
}

enum LookupPresentationMode {
    case manual
    case capture
}

/// Shared presentation state; the window controller owns behavior and lifetime.
@MainActor
final class LookupPresentation: ObservableObject {
    @Published var mode: LookupPresentationMode = .manual
    @Published var isPinned = false
    /// 标记取词窗口当前是否已手动展开至大尺寸深读状态
    @Published var isExpanded = false
    /// 当屏幕下方空间不足、弹窗翻至鼠标上方时，将工具栏吸附于底部以缩短鼠标移动距离
    @Published var placesBarAtBottom = false
}

struct LookupView: View {
    @ObservedObject var model: LookupModel
    let openSettings: () -> Void
    let close: () -> Void
    let captureSelection: () -> Void
    let captureScreenshot: () -> Void
    let editQuery: () -> Void
    let openAISettings: () -> Void
    @ObservedObject var presentation: LookupPresentation
    let dragWindow: (NSEvent) -> Void
    var togglePin: () -> Void = {}
    var toggleExpand: () -> Void = {}
    var openSetup: (SettingsCategory) -> Void = { _ in }

    var body: some View {
        Group {
            switch presentation.mode {
            case .manual:
                MainLookupView(model: model, openSettings: openSettings, close: close,
                    captureSelection: captureSelection, captureScreenshot: captureScreenshot,
                    editQuery: editQuery, openAISettings: openAISettings, dragWindow: dragWindow, openSetup: openSetup)
            case .capture:
                CaptureLookupView(model: model, openSettings: openSettings, close: close,
                    captureSelection: captureSelection, captureScreenshot: captureScreenshot,
                    openAISettings: openAISettings, dragWindow: dragWindow,
                    presentation: presentation, togglePin: togglePin, toggleExpand: toggleExpand)
            }
        }
        .font(AppTypography.body)
        .frame(minWidth: presentation.mode == .capture
                    ? LookupWindowLayout.minimumCaptureSize.width : LookupWindowLayout.minimumSize.width,
               maxWidth: .infinity,
               minHeight: presentation.mode == .capture
                    ? LookupWindowLayout.minimumCaptureSize.height : LookupWindowLayout.minimumSize.height,
               maxHeight: .infinity)
        .onExitCommand { if presentation.mode == .manual { close() } }
    }
}

/// Window preferences are separate from query data and contain no sensitive values.
enum CaptureWindowSettings {
    static let closesOnOutsideClickKey = "lookup.capture.closesOnOutsideClick"
    static let hoverAutoDismissKey = "lookup.hover.autoDismiss"
    static let defaultWidthKey = "lookup.capture.defaultWidth"
    static let defaultWidth = 440
    static let widthRange = 400...1200
    static let defaultHeightKey = "lookup.capture.defaultHeight"
    static let defaultHeight = 320
    static let heightRange = 220...900
    static let transparencyKey = "lookup.capture.transparency"
    static let defaultTransparency = 0.0
    static let transparencyRange = 0.0...50.0
    static let widthChanged = Notification.Name("CaptureWindowSettings.widthChanged")
    static let heightChanged = Notification.Name("CaptureWindowSettings.heightChanged")
    static let appearanceChanged = Notification.Name("CaptureWindowSettings.appearanceChanged")
    static let maximumHeightKey = "lookup.capture.maximumHeight"
    static let defaultMaximumHeight = 680
    static let maximumHeightRange = 240...1200
    static let changed = Notification.Name("CaptureWindowSettings.changed")

    static func hoverAutoDismiss(in preferences: UserDefaults) -> Bool {
        preferences.object(forKey: hoverAutoDismissKey) as? Bool ?? true
    }

    static func boundedWidth(_ width: Int) -> Int {
        min(max(width, widthRange.lowerBound), widthRange.upperBound)
    }

    static func width(in preferences: UserDefaults) -> CGFloat {
        let saved = preferences.object(forKey: defaultWidthKey) as? Int ?? defaultWidth
        return CGFloat(boundedWidth(saved))
    }

    static func boundedHeight(_ height: Int) -> Int {
        min(max(height, heightRange.lowerBound), heightRange.upperBound)
    }

    static func height(in preferences: UserDefaults) -> CGFloat {
        let saved = preferences.object(forKey: defaultHeightKey) as? Int ?? defaultHeight
        return CGFloat(boundedHeight(saved))
    }

    static func boundedTransparency(_ transparency: Double) -> Double {
        guard transparency.isFinite else { return defaultTransparency }
        return min(max(transparency, transparencyRange.lowerBound), transparencyRange.upperBound)
    }

    static func alpha(in preferences: UserDefaults) -> CGFloat {
        let saved = preferences.object(forKey: transparencyKey) as? Double ?? defaultTransparency
        return CGFloat(1 - boundedTransparency(saved) / 100)
    }

    static func boundedMaximumHeight(_ height: Int) -> Int {
        min(max(height, maximumHeightRange.lowerBound), maximumHeightRange.upperBound)
    }

    static func maximumHeight(in preferences: UserDefaults) -> CGFloat {
        let saved = preferences.object(forKey: maximumHeightKey) as? Int ?? defaultMaximumHeight
        return CGFloat(boundedMaximumHeight(saved))
    }
}
