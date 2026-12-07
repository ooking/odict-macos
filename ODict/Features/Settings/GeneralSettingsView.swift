import SwiftUI

struct GeneralSettingsView: View {
    @AppStorage(CaptureWindowSettings.closesOnOutsideClickKey) private var closesOnOutsideClick = false
    @AppStorage(CaptureWindowSettings.hoverAutoDismissKey) private var hoverAutoDismiss = true
    @AppStorage(CaptureWindowSettings.maximumHeightKey) private var maximumHeight = CaptureWindowSettings.defaultMaximumHeight
    @AppStorage(CaptureWindowSettings.defaultWidthKey) private var defaultWidth = CaptureWindowSettings.defaultWidth
    @AppStorage(CaptureWindowSettings.defaultHeightKey) private var defaultHeight = CaptureWindowSettings.defaultHeight
    @AppStorage(LookupCacheSettings.capacityKey) private var cacheCapacity = LookupCacheSettings.defaultCapacity
    @State private var options = LookupSourceSettings().load()
    @State private var available: Set<LookupSource> = [.system]
    @State private var refreshID = UUID()
    @State private var autoTranslateSentences = AISettingsStore.autoTranslateSentences
    @State private var cacheCapacityDraft = String(LookupCacheSettings.capacity(in: .standard))
    @State private var historyCapacityDraft = String(TranslationHistorySettings.capacity())
    @State private var historyCapacityMessage: String?
    @State private var cacheCapacityMessage: String?
    var body: some View {
        SettingsPage {
            orderSettings
            fallbackSettings
            historySettings
            captureWindowSettings
        }
        .task(id: refreshID) { await refreshAvailability() }
        .onReceive(NotificationCenter.default.publisher(for: LocalDictionaryStore.changed)) { _ in
            options = LookupSourceSettings().load()
        }
        .onReceive(NotificationCenter.default.publisher(for: AISettingsStore.changed)) { _ in
            autoTranslateSentences = AISettingsStore.autoTranslateSentences
            refreshID = UUID()
        }
        .onChange(of: cacheCapacity) { _ in
            NotificationCenter.default.post(name: LookupCacheSettings.changed, object: nil)
        }
        // Drafts persist on Return, on Stepper changes, and when the page goes
        // away, so the page needs no save button. They are deliberately not
        // committed on every keystroke or focus change: the value is written
        // once at the end of editing instead of once per character.
        .onDisappear { commitCapacityFields() }
        .onReceive(NotificationCenter.default.publisher(for: .settingsWindowWillRelease)) { _ in
            commitCapacityFields()
        }
    }

    private var orderSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("查询顺序").font(AppTypography.section)
            Text("自动选择时按从上到下的顺序查询已启用来源，命中即停止；也可直接指定翻译方式。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                HStack {
                    Toggle(option.source.title, isOn: Binding(get: { option.enabled && available.contains(option.source) }, set: { enabled in
                        options[index].enabled = enabled
                        LookupSourceSettings().save(options)
                    }))
                    Spacer()
                    Button { move(index, by: -1) } label: { Image(systemName: "arrow.up") }
                        .disabled(index == 0).help("提高优先级").accessibilityLabel("提高优先级")
                    Button { move(index, by: 1) } label: { Image(systemName: "arrow.down") }
                        .disabled(index == options.count - 1).help("降低优先级").accessibilityLabel("降低优先级")
                }
                .disabled(!available.contains(option.source))
                .opacity(available.contains(option.source) ? 1 : 0.45)
                .help(availabilityHint(option.source))
                .padding(10).background(Color.primary.opacity(0.035)).cornerRadius(8)
            }
            Text(SettingsSaveHint.automatic + "下次查询生效。系统词典开关与「本地词典」页同步，MDX 顺序在「本地词典」调整；未配置的来源不可启用。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).background(Color(nsColor: .controlBackgroundColor)).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }

    private var fallbackSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("词典查询回退").font(AppTypography.section)
            Toggle("识别到句子时自动用 AI翻译", isOn: $autoTranslateSentences)
                .disabled(!available.contains(.ai) || !LookupSourceSettings().isEnabled(.ai))
                .onChange(of: autoTranslateSentences) { AISettingsStore.autoTranslateSentences = $0 }
            Text("使用「自动选择翻译方式」时，句子会直接交给 AI 翻译；关闭则先显示原文，由你确认。单词和短语仍按上方顺序查询，手动选择词典时不回退。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor)).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }

    private var historySettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("查询历史与缓存").font(AppTypography.section)
            HStack {
                Text("历史保留数量")
                Spacer()
                TextField("历史保留数量", text: Binding(get: { historyCapacityDraft }, set: {
                    historyCapacityDraft = $0; historyCapacityMessage = nil
                }))
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 64)
                    .onSubmit { commitCapacityFields() }
                Text("条原文").foregroundColor(.secondary)
                Stepper("历史保留数量", value: Binding(get: {
                    Int(historyCapacityDraft) ?? TranslationHistorySettings.capacity()
                }, set: { historyCapacityDraft = String($0); historyCapacityMessage = nil; commitHistoryCapacity() }),
                    in: TranslationHistorySettings.capacityRange).labelsHidden().fixedSize()
            }
            if let message = historyCapacityMessage { capacityMessage(message) }
            Text(SettingsSaveHint.automatic + "默认 20 条，范围 0–100，0 表示不保留；同一原文的多种方式合为一条。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("在线、系统与 AI 保存完整结果，MDX 只保存引用。总内容上限 128 MB，超出后移除较早原文及其结果；同一原文最多 36 种方式、32 MB。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text("会话词典缓存")
                Spacer()
                TextField("缓存数量", text: Binding(get: { cacheCapacityDraft }, set: {
                    cacheCapacityDraft = $0; cacheCapacityMessage = nil
                }))
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 64)
                    .onSubmit { commitCapacityFields() }
                Stepper("缓存数量", value: Binding(get: {
                    Int(cacheCapacityDraft) ?? LookupCacheSettings.capacity(in: .standard)
                }, set: { cacheCapacityDraft = String($0); cacheCapacityMessage = nil; commitCacheCapacity() }),
                    in: LookupCacheSettings.capacityRange)
                    .labelsHidden().fixedSize()
            }
            if let message = cacheCapacityMessage { capacityMessage(message) }
            Text("用于加速本次会话的重复查询，范围 0–100 条，上限 8 MB，不影响历史保留数量。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor)).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
    }

    private func capacityMessage(_ message: String) -> some View {
        Text(message).font(AppTypography.caption).foregroundColor(.red)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Numeric fields are committed with a valid value at the end of editing
    /// (Return, Stepper, leaving the page, or releasing the settings window).
    /// Invalid text is reverted with an inline message. A smaller history
    /// capacity hides older records immediately but only prunes their files on
    /// the next history write or launch, leaving room to correct an interrupted
    /// edit before anything is deleted.
    private func commitCapacityFields() {
        commitHistoryCapacity()
        commitCacheCapacity()
    }

    private func commitHistoryCapacity() {
        guard let count = Int(historyCapacityDraft.trimmingCharacters(in: .whitespacesAndNewlines)),
              TranslationHistorySettings.capacityRange.contains(count) else {
            historyCapacityMessage = "请输入 0–100 的整数。"
            historyCapacityDraft = String(TranslationHistorySettings.capacity())
            return
        }
        historyCapacityMessage = nil
        historyCapacityDraft = String(count)
        guard count != TranslationHistorySettings.capacity() else { return }
        UserDefaults.standard.set(count, forKey: TranslationHistorySettings.capacityKey)
        NotificationCenter.default.post(name: TranslationHistorySettings.changed, object: nil)
    }

    private func commitCacheCapacity() {
        guard let count = Int(cacheCapacityDraft.trimmingCharacters(in: .whitespacesAndNewlines)),
              LookupCacheSettings.capacityRange.contains(count) else {
            cacheCapacityMessage = "请输入 0–100 的整数。"
            cacheCapacityDraft = String(LookupCacheSettings.capacity(in: .standard))
            return
        }
        cacheCapacityMessage = nil
        cacheCapacityDraft = String(count)
        guard count != LookupCacheSettings.capacity(in: .standard) else { return }
        cacheCapacity = count
    }

    private var captureWindowSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("取词窗口").font(AppTypography.section)
            windowDimensionSlider("默认宽度", value: $defaultWidth, range: CaptureWindowSettings.widthRange)
            windowDimensionSlider("默认高度", value: $defaultHeight, range: CaptureWindowSettings.heightRange)
            windowDimensionSlider("展开高度", value: $maximumHeight, range: CaptureWindowSettings.maximumHeightRange)
            Text("默认 440 × 320 点，展开高度默认 680 点（不超过屏幕可用高度）。拖动弹窗边缘调整大小会自动保存为新的默认宽高，临时放大可使用弹窗「展开」按钮。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("悬停取词在鼠标移开后自动收起", isOn: $hoverAutoDismiss)
                .onChange(of: hoverAutoDismiss) { _ in
                    NotificationCenter.default.post(name: CaptureWindowSettings.changed, object: nil)
                }
            Text("开启后鼠标移开原单词及取词窗口自动收起；滑入窗口内部阅读时保持显示，点击图钉固定后常驻。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("点击窗口外部时关闭", isOn: $closesOnOutsideClick)
                .onChange(of: closesOnOutsideClick) { _ in
                    NotificationCenter.default.post(name: CaptureWindowSettings.changed, object: nil)
                }
            Text("开启后点击窗口外即关闭；点击图钉固定窗口后不生效。关闭选项时窗口停留，需手动关闭。")
                .font(AppTypography.secondary).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor)).cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.08)))
        .onChange(of: defaultWidth) { _ in
            NotificationCenter.default.post(name: CaptureWindowSettings.widthChanged, object: nil)
        }
        .onChange(of: defaultHeight) { _ in
            NotificationCenter.default.post(name: CaptureWindowSettings.heightChanged, object: nil)
        }
        .onChange(of: maximumHeight) { _ in
            NotificationCenter.default.post(name: CaptureWindowSettings.changed, object: nil)
        }
    }

    private func windowDimensionSlider(_ title: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        let current = min(max(value.wrappedValue, range.lowerBound), range.upperBound)
        return HStack(spacing: 14) {
            Text(title)
            Slider(value: Binding(
                get: { Double(min(max(value.wrappedValue, range.lowerBound), range.upperBound)) },
                set: { value.wrappedValue = min(max(Int($0.rounded()), range.lowerBound), range.upperBound) }),
                in: Double(range.lowerBound)...Double(range.upperBound))
                .accessibilityLabel("取词窗口\(title)")
            Text("\(current) 点")
                .monospacedDigit().frame(width: 76, alignment: .trailing)
        }
    }

    @MainActor private func refreshAvailability() async {
        var ready: Set<LookupSource> = [.system]
        if LocalDictionaryStore().load().contains(where: \.enabled) { ready.insert(.local) }
        if (try? AISettingsStore.validate(AISettingsStore.configuration, key: "")) != nil { ready.insert(.ai) }
        let user = try? await AccountStore.shared.user(endpoint: ODictService.apiAddress)
        guard !Task.isCancelled else { return }
        if user != nil { ready.insert(.online) }
        available = ready
        LookupSourceSettings().reconcile(available: ready)
        options = LookupSourceSettings().load()
    }

    private func availabilityHint(_ source: LookupSource) -> String {
        guard !available.contains(source) else { return "调整查询顺序和启用状态" }
        switch source {
        case .system: return "使用 macOS 已启用的系统词典"
        case .local: return "请先启用一本 MDX 词典"
        case .online: return "请先登录 ODict 账号"
        case .ai: return "请先保存有效的 AI 配置"
        }
    }

    private func move(_ index: Int, by delta: Int) {
        guard options.indices.contains(index + delta) else { return }
        options.swapAt(index, index + delta)
        LookupSourceSettings().save(options)
    }
}
