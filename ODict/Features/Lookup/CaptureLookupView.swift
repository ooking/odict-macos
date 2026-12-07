import SwiftUI
import AppKit

/// Capture results have their own layout, without the manual lookup composer.
struct CaptureLookupView: View {
    @ObservedObject var model: LookupModel
    let openSettings: () -> Void
    let close: () -> Void
    let captureSelection: () -> Void
    let captureScreenshot: () -> Void
    let openAISettings: () -> Void
    let dragWindow: (NSEvent) -> Void
    @ObservedObject var presentation: LookupPresentation
    let togglePin: () -> Void
    var toggleExpand: () -> Void = {}

    private var trimmedQuery: String {
        model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isRefreshing: Bool {
        model.captureIsBusy || model.isLoading || model.isSuggesting
            || ((model.mode == .ai || model.isUsingAIForCurrentQuery) && model.ai.isLoading)
    }

    var body: some View {
        VStack(spacing: 0) {
            if presentation.placesBarAtBottom {
                resultContent
                Divider()
                captureToolbar
            } else {
                captureToolbar
                Divider()
                resultContent
            }
        }
        .background(Color.white)
        .overlay(alignment: .top) {
            // 工具栏位于底部且未固定图钉时，在窗口上沿保留轻量拖动指示条
            if presentation.placesBarAtBottom && !presentation.isPinned {
                LookupDragArea(drag: dragWindow)
                    .frame(height: 10)
                    .overlay {
                        Capsule().fill(Color.secondary.opacity(0.22))
                            .frame(width: 26, height: 3)
                            .allowsHitTesting(false)
                    }
                    .help("拖动以移动窗口")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !presentation.isPinned {
                LookupResizeGrip().frame(width: 14, height: 14).padding(2)
            }
        }
        .environment(\.colorScheme, .light)
    }

    private var resultContent: some View {
        LookupResultView(model: model, openSettings: openSettings,
            openAISettings: openAISettings, isCapture: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 紧凑操作栏：自动吸附在贴近鼠标的一侧，即时展示当前取词并提供发音、来源切换、展开、固定与关闭操作
    private var captureToolbar: some View {
        HStack(spacing: 6) {
            if trimmedQuery.isEmpty {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.accentColor)
                    .allowsHitTesting(false)
                Text("ODict")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.primary)
                    .allowsHitTesting(false)
            } else {
                Text(trimmedQuery)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .allowsHitTesting(false)
                PronunciationButton(text: model.query, owner: model.pronunciationOwner)
            }
            ZStack {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.68)
                }
            }
            .frame(width: 14, height: 14)
            .allowsHitTesting(false)
            Spacer(minLength: 4)
                .allowsHitTesting(false)
            TranslationMethodPicker(model: model, compact: true)
            Button(action: toggleExpand) {
                Image(systemName: presentation.isExpanded
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(presentation.isExpanded ? Color.accentColor : lookupSecondaryInk)
            .help(presentation.isExpanded ? "收起为默认高度" : "展开阅读高度")
            .accessibilityLabel(presentation.isExpanded ? "收起为默认高度" : "展开阅读高度")
            Button(action: togglePin) {
                Image(systemName: presentation.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 13))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundColor(presentation.isPinned ? Color.accentColor : lookupSecondaryInk)
            .help(presentation.isPinned ? "取消固定位置" : "固定窗口位置（禁止移动与自动收起）")
            .accessibilityLabel(presentation.isPinned ? "取消固定位置" : "固定窗口位置")
            .accessibilityValue(presentation.isPinned ? "已固定" : "未固定")
            LookupIconButton("关闭", icon: "xmark", action: close)
        }
        .padding(.leading, 14)
        .padding(.trailing, presentation.placesBarAtBottom && !presentation.isPinned ? 18 : 10)
        .padding(.vertical, 4)
        .background {
            if !presentation.isPinned {
                LookupDragArea(drag: dragWindow)
            }
        }
    }
}
