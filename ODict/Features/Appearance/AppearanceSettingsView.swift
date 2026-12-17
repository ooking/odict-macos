import AppKit
import SwiftUI

struct AppearanceSettingsView: View {
    @ObservedObject private var store = ReadingAppearanceStore.shared
    @AppStorage(LookupWindowSettings.frostedGlassKey) private var frostedGlassEnabled = LookupWindowSettings.defaultFrostedGlass
    @AppStorage(LookupWindowSettings.backgroundColorHexKey) private var backgroundColorHex = LookupWindowSettings.defaultBackgroundColorHex
    @AppStorage(LookupWindowSettings.mainTransparencyKey) private var mainTransparency = LookupWindowSettings.defaultTransparency
    @AppStorage(CaptureWindowSettings.transparencyKey) private var captureTransparency = CaptureWindowSettings.defaultTransparency
    @State private var editing: FontLanguage?

    private enum FontLanguage: String, Identifiable {
        case english = "英文字体", chinese = "中文字体"
        var id: Self { self }
    }

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 18) {
                group("自定义字体") {
                    fontRow(.english, name: store.value.english)
                    Divider()
                    fontRow(.chinese, name: store.value.chinese)
                }
                group("翻译结果排版") {
                    HStack(spacing: 14) {
                        Text("字号").frame(width: 40, alignment: .leading)
                        Slider(value: binding(\.size), in: ReadingAppearance.sizeRange, step: 1)
                            .accessibilityLabel("阅读字号")
                        Text("\(Int(store.value.size)) pt").monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                    HStack(spacing: 14) {
                        Text("行高").frame(width: 40, alignment: .leading)
                        Slider(value: binding(\.lineHeight), in: ReadingAppearance.lineHeightRange, step: 0.1)
                            .accessibilityLabel("阅读行高倍数")
                        Text("\(store.value.lineHeight, specifier: "%.1f") 倍").monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                    note("字号和行高用于在线释义及 AI 翻译结果，输入框、历史记录保持固定大小。本地词典的字体和字号由下方开关控制。")
                }
                group("窗口效果") {
                    Toggle("毛玻璃效果", isOn: $frostedGlassEnabled)
                        .toggleStyle(.switch)
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("背景颜色")
                            Spacer()
                            Text(LookupWindowSettings.colorDescription(for: backgroundColorHex))
                                .font(AppTypography.secondary)
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                        HStack(spacing: 10) {
                            ForEach(LookupWindowSettings.colorPresets) { preset in
                                colorSwatch(preset)
                            }
                            Divider().frame(height: 18)
                            ColorPicker("自定义背景颜色", selection: customColorBinding, supportsOpacity: false)
                                .labelsHidden()
                                .help("通过系统色盘自定义背景颜色")
                                .accessibilityLabel("自定义背景颜色")
                        }
                    }
                    note("开启毛玻璃时背景色会以半透明玻璃质感叠加，关闭后显示为不透明纯色背景。同时作用于主查词窗口与取词窗口，文字颜色会随背景明暗自动适配。")
                }
                group("窗口透明度") {
                    HStack(spacing: 14) {
                        Text("主窗口").frame(width: 56, alignment: .leading)
                        Slider(value: Binding(
                            get: { LookupWindowSettings.boundedTransparency(mainTransparency) },
                            set: { mainTransparency = LookupWindowSettings.boundedTransparency($0.rounded()) }),
                            in: LookupWindowSettings.transparencyRange)
                            .accessibilityLabel("主窗口透明度")
                        Text("\(Int(LookupWindowSettings.boundedTransparency(mainTransparency)))%")
                            .monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                    HStack(spacing: 14) {
                        Text("取词窗口").frame(width: 56, alignment: .leading)
                        Slider(value: Binding(
                            get: { CaptureWindowSettings.boundedTransparency(captureTransparency) },
                            set: { captureTransparency = CaptureWindowSettings.boundedTransparency($0.rounded()) }),
                            in: CaptureWindowSettings.transparencyRange)
                            .accessibilityLabel("取词窗口透明度")
                        Text("\(Int(CaptureWindowSettings.boundedTransparency(captureTransparency)))%")
                            .monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                    note("0% 为不透明，数值越大越透明，最高 50%。文字和窗口背景会一起变透明。")
                }
                group("本地词典") {
                    Toggle("使用外观中的字体和字号", isOn: Binding(
                        get: { store.value.useForLocalDictionaries },
                        set: { enabled in store.update { $0.useForLocalDictionaries = enabled } }
                    )).toggleStyle(.switch)
                    note("对所有本地词典生效，仅替换全局字体和字号，保留词典为特定内容单独设置的字体、字号。与各词典的「覆盖样式」开关相互独立。")
                }
            }
        } actions: {
            HStack {
                note(SettingsSaveHint.automatic)
                Spacer()
                Button("恢复默认") {
                    store.update { $0 = .defaults }
                    frostedGlassEnabled = LookupWindowSettings.defaultFrostedGlass
                    backgroundColorHex = LookupWindowSettings.defaultBackgroundColorHex
                    mainTransparency = LookupWindowSettings.defaultTransparency
                    captureTransparency = CaptureWindowSettings.defaultTransparency
                }
                    .disabled(store.value == .defaults
                              && frostedGlassEnabled == LookupWindowSettings.defaultFrostedGlass
                              && normalizedCurrentHex == LookupWindowSettings.defaultBackgroundColorHex
                              && mainTransparency == LookupWindowSettings.defaultTransparency
                              && captureTransparency == CaptureWindowSettings.defaultTransparency)
            }
        }
        .onChange(of: frostedGlassEnabled) { _ in
            NotificationCenter.default.post(name: LookupWindowSettings.backdropChanged, object: nil)
        }
        .onChange(of: backgroundColorHex) { _ in
            NotificationCenter.default.post(name: LookupWindowSettings.backdropChanged, object: nil)
        }
        .onChange(of: mainTransparency) { _ in
            NotificationCenter.default.post(name: CaptureWindowSettings.appearanceChanged, object: nil)
        }
        .onChange(of: captureTransparency) { _ in
            NotificationCenter.default.post(name: CaptureWindowSettings.appearanceChanged, object: nil)
        }
        .sheet(item: $editing) { language in
            InstalledFontPicker(title: language.rawValue,
                                selection: language == .english ? store.value.english : store.value.chinese,
                                chinese: language == .chinese) { name in
                store.update {
                    if language == .english { $0.english = name } else { $0.chinese = name }
                }
            }
        }
    }

    private func binding(_ keyPath: WritableKeyPath<ReadingAppearance, Double>) -> Binding<Double> {
        Binding(get: { store.value[keyPath: keyPath] }, set: { value in store.update { $0[keyPath: keyPath] = value } })
    }

    private var normalizedCurrentHex: String {
        if backgroundColorHex.isEmpty { return "" }
        return LookupWindowSettings.normalizedHex(backgroundColorHex) ?? LookupWindowSettings.defaultBackgroundColorHex
    }

    private var customColorBinding: Binding<Color> {
        Binding(
            get: {
                if let color = LookupWindowSettings.nsColor(fromHex: normalizedCurrentHex) {
                    return Color(nsColor: color)
                }
                return Color(nsColor: .windowBackgroundColor)
            },
            set: { newColor in
                guard let hex = LookupWindowSettings.hexString(from: NSColor(newColor)),
                      hex != normalizedCurrentHex else { return }
                backgroundColorHex = hex
            }
        )
    }

    private func colorSwatch(_ preset: LookupWindowColorPreset) -> some View {
        let selected = normalizedCurrentHex == preset.hex
        let label = preset.hex.isEmpty ? preset.name : "\(preset.name) \(preset.hex)"
        return Button {
            backgroundColorHex = preset.hex
        } label: {
            ZStack {
                if preset.hex.isEmpty {
                    Circle()
                        .fill(LinearGradient(
                            stops: [
                                .init(color: Color.white, location: 0),
                                .init(color: Color.white, location: 0.5),
                                .init(color: Color(white: 0.16), location: 0.5),
                                .init(color: Color(white: 0.16), location: 1),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing))
                } else if let nsColor = LookupWindowSettings.nsColor(fromHex: preset.hex) {
                    Circle().fill(Color(nsColor: nsColor))
                }
            }
            .frame(width: 22, height: 22)
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
            .padding(2)
            .overlay(Circle().strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel("背景颜色：\(label)")
        .accessibilityValue(selected ? "已选中" : "")
    }

    private func fontRow(_ language: FontLanguage, name: String) -> some View {
        HStack {
            Text(language.rawValue)
            Spacer()
            Button { editing = language } label: {
                HStack(spacing: 8) {
                    Text(ReadingAppearance.title(for: name, chinese: language == .chinese)).lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10))
                }.frame(maxWidth: 290, alignment: .trailing)
            }
            .accessibilityLabel("选择\(language.rawValue)")
            .accessibilityValue(ReadingAppearance.title(for: name, chinese: language == .chinese))
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(AppTypography.section)
            content()
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor)).cornerRadius(12)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(AppTypography.secondary).foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Font metadata lives only for the lifetime of this sheet. No font panel
/// delegates, global event listeners, or retained font catalog are required.
private struct InstalledFontPicker: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let selection: String
    let chinese: Bool
    let choose: (String) -> Void
    @State private var search = ""
    @State private var families: [String] = []

    private var matching: [String] {
        search.isEmpty ? families : families.filter { $0.localizedStandardContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(AppTypography.section)
            TextField("搜索已安装的字体", text: $search).textFieldStyle(.roundedBorder)
            List {
                row("", title: chinese ? "系统中文字体" : "系统字体（SF Pro）")
                if !chinese { row("system-serif", title: "系统衬线字体（New York）") }
                ForEach(matching, id: \.self) { row($0, title: $0) }
                if matching.isEmpty { Text("没有匹配的已安装字体").foregroundColor(.secondary) }
            }
            Text("缺失的字符会自动使用系统字体。字体列表仅包含本机已安装的字体。")
                .font(AppTypography.caption).foregroundColor(.secondary)
            HStack { Spacer(); Button("取消") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width: 440, height: 460)
            .onAppear {
                families = NSFontManager.shared.availableFontFamilies.filter {
                    !$0.hasPrefix(".") && (!chinese || ReadingAppearance.supportsChinese($0))
                }
                    .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            }
    }

    private func row(_ name: String, title: String) -> some View {
        Button { choose(name); dismiss() } label: {
            HStack {
                Text(title)
                Spacer()
                if selection == name || (!selection.isEmpty && name != "" && ReadingAppearance.installedFont(selection, size: 14)?.familyName == name) {
                    Image(systemName: "checkmark").foregroundColor(.accentColor)
                }
            }.contentShape(Rectangle()).padding(.vertical, 4)
        }.buttonStyle(.plain).accessibilityLabel(title)
    }
}
