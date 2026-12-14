import SwiftUI

struct TranslationHistoryView: View {
    @ObservedObject var history: TranslationHistoryModel
    let select: (TranslationHistoryGroup) -> Void
    let openSettings: () -> Void
    @State private var confirmClear = false
    var clear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            RecentLookupHeader(isSaving: history.isSaving, clearDisabled: history.groups.isEmpty && history.message == nil && !history.isSaving) {
                confirmClear = true
            }
            TranslationHistoryStatus(history: history)
            if history.isLoading { ProgressView().controlSize(.small) }
            if history.groups.isEmpty && !history.isLoading {
                emptyHistory
            }
            LazyVStack(spacing: 4) {
                ForEach(history.groups) { group in
                    TranslationHistoryRow(group: group, action: { select(group) }, delete: { history.delete(group) })
                }
            }
            .padding(.horizontal, -8)
        }
        .onAppear { history.load() }
        .confirmationDialog("清除所有查询历史？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清除历史记录", role: .destructive, action: clear)
            Button("取消", role: .cancel) { }
        } message: {
            Text("将删除所有原文及各翻译方式保存的结果，清除后无法恢复。")
        }
    }

    private var emptyHistory: some View {
        VStack(spacing: 8) {
            Image(systemName: "book.closed")
                .font(.system(size: 24, weight: .medium))
                .foregroundColor(.accentColor)
                .frame(width: 48, height: 48)
                .background(MainLookupStyle.shape.fill(Color.accentColor.opacity(0.08)))
                .accessibilityHidden(true)
                .padding(.bottom, 4)
            Text("随手一查，继续阅读")
                .font(.system(size: 18, weight: .semibold))
            Text("输入单词查释义，输入句子看翻译")
                .font(.system(size: 13)).foregroundColor(lookupSecondaryInk)
            Button("快捷键与设置", action: openSettings)
                .buttonStyle(.bordered)
                .padding(.top, 8)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}

struct TranslationHistoryStatus: View {
    @ObservedObject var history: TranslationHistoryModel
    var body: some View {
        if let message = history.message {
            LookupNotice(title: "查询历史尚未完成保存", message: message, icon: "exclamationmark.circle") {
                Button("重试") { history.retry(); history.load() }.buttonStyle(LookupActionStyle())
            }
        }
    }
}

private struct TranslationHistoryRow: View {
    let group: TranslationHistoryGroup
    let action: () -> Void
    let delete: () -> Void
    @State private var hovered = false
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 4) {
                    ReadingText(String(group.source.prefix(160)), bold: true, fixedSize: 15)
                        .foregroundColor(.primary).lineLimit(2)
                        .padding(.trailing, 28)
                    ReadingText(group.selected?.preview ?? "该方式尚无已保存结果", fixedSize: 13)
                        .foregroundColor(lookupSecondaryInk).lineLimit(2)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(group.selectedMethod == .automatic ? "自动选择 · " + (group.selected?.title ?? "尚无结果") : group.selected?.title ?? group.selectedMethod.title(in: []))
                        Spacer(minLength: 0)
                        Text(group.date.formatted(date: .abbreviated, time: .shortened))
                            .monospacedDigit()
                            .layoutPriority(1)
                    }.font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(LookupRowStyle(hovered: hovered))
            Button(action: delete) {
                Image(systemName: "trash")
                    .font(.system(size: 12))
                    .foregroundColor(lookupSecondaryInk)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("删除这条历史记录")
            .accessibilityLabel("删除历史记录：\(String(group.source.prefix(160)))")
            .padding(4)
            .opacity(hovered ? 1 : 0)
            .allowsHitTesting(hovered)
            .accessibilityHidden(!hovered)
        }
        .onHover { hovered = $0 }
    }
}
