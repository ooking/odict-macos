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

/// 查词窗口预设背景色项（hex 为空表示跟随系统外观）。
struct LookupWindowColorPreset: Identifiable, Equatable {
    let name: String
    let hex: String
    var id: String { hex }
}

/// 查词窗口外观偏好（与查询数据分离，不包含敏感信息）。
enum LookupWindowSettings {
    static let frostedGlassKey = "lookup.window.frostedGlass"
    static let defaultFrostedGlass = true
    static let backgroundColorHexKey = "lookup.window.backgroundColorHex"
    static let defaultBackgroundColorHex = "#F6F2EA"
    static let mainTransparencyKey = "lookup.main.transparency"
    static let defaultTransparency = 0.0
    static let transparencyRange = 0.0...50.0
    static let backdropChanged = Notification.Name("LookupWindowSettings.backdropChanged")

    static let colorPresets: [LookupWindowColorPreset] = [
        LookupWindowColorPreset(name: "跟随系统", hex: ""),
        LookupWindowColorPreset(name: "暖纸", hex: "#F6F2EA"),
        LookupWindowColorPreset(name: "纯白", hex: "#FFFFFF"),
        LookupWindowColorPreset(name: "雾灰", hex: "#F2F4F7"),
        LookupWindowColorPreset(name: "护眼绿", hex: "#EAF3EC"),
        LookupWindowColorPreset(name: "晴蓝", hex: "#EDF3FA"),
        LookupWindowColorPreset(name: "深炭", hex: "#1E1F22"),
        LookupWindowColorPreset(name: "夜蓝", hex: "#1B2230"),
    ]

    static func frostedGlassEnabled(in preferences: UserDefaults) -> Bool {
        preferences.object(forKey: frostedGlassKey) as? Bool ?? defaultFrostedGlass
    }

    static func backgroundColorHex(in preferences: UserDefaults) -> String {
        guard let saved = preferences.string(forKey: backgroundColorHexKey) else {
            return defaultBackgroundColorHex
        }
        if saved.isEmpty { return "" }
        return normalizedHex(saved) ?? defaultBackgroundColorHex
    }

    static func backgroundColor(in preferences: UserDefaults) -> NSColor? {
        let hex = backgroundColorHex(in: preferences)
        guard !hex.isEmpty else { return nil }
        return nsColor(fromHex: hex)
    }

    static func normalizedHex(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard digits.count == 6, UInt32(digits, radix: 16) != nil else { return nil }
        return "#" + digits.uppercased()
    }

    static func nsColor(fromHex hex: String) -> NSColor? {
        guard let normalized = normalizedHex(hex) else { return nil }
        let digits = String(normalized.dropFirst())
        guard let value = UInt32(digits, radix: 16) else { return nil }
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    static func hexString(from color: NSColor) -> String? {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        let r = Int((min(max(srgb.redComponent, 0), 1) * 255).rounded())
        let g = Int((min(max(srgb.greenComponent, 0), 1) * 255).rounded())
        let b = Int((min(max(srgb.blueComponent, 0), 1) * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    /// 根据自定义背景色感知亮度自动匹配浅色/深色外观；跟随系统时返回 nil。
    static func preferredAppearance(for color: NSColor?) -> NSAppearance? {
        guard let color, let srgb = color.usingColorSpace(.sRGB) else { return nil }
        let luminance = 0.299 * srgb.redComponent + 0.587 * srgb.greenComponent + 0.114 * srgb.blueComponent
        return NSAppearance(named: luminance >= 0.55 ? .aqua : .darkAqua)
    }

    static func colorDescription(for hex: String) -> String {
        if hex.isEmpty { return "跟随系统" }
        let normalized = normalizedHex(hex) ?? defaultBackgroundColorHex
        if let preset = colorPresets.first(where: { $0.hex == normalized }) {
            return "\(preset.name) \(normalized)"
        }
        return "自定义 \(normalized)"
    }

    static func boundedTransparency(_ transparency: Double) -> Double {
        guard transparency.isFinite else { return defaultTransparency }
        return min(max(transparency, transparencyRange.lowerBound), transparencyRange.upperBound)
    }

    static func mainAlpha(in preferences: UserDefaults) -> CGFloat {
        let saved = preferences.object(forKey: mainTransparencyKey) as? Double ?? defaultTransparency
        return CGFloat(1 - boundedTransparency(saved) / 100)
    }
}
