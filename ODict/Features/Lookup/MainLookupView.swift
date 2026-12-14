import SwiftUI
import AppKit

enum MainLookupStyle {
    static let inset: CGFloat = 16
    static let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
    static let border = Color.primary.opacity(0.09)
}

struct LookupRowStyle: ButtonStyle {
    let hovered: Bool
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        let intensity = configuration.isPressed ? 0.10 : (hovered ? 0.05 : 0)
        return configuration.label
            .background(MainLookupStyle.shape.fill(
                selected ? Color.accentColor.opacity(0.12 + intensity) : Color.primary.opacity(intensity)
            ))
    }
}

/// Manual lookup owns its composer, suggestions and history navigation.
struct MainLookupView: View {
    @ObservedObject var model: LookupModel
    let openSettings: () -> Void
    let close: () -> Void
    let captureSelection: () -> Void
    let captureScreenshot: () -> Void
    let editQuery: () -> Void
    let openAISettings: () -> Void
    let dragWindow: (NSEvent) -> Void
    var openSetup: (SettingsCategory) -> Void = { _ in }
    @State private var searchFocused = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.65)
            if model.mode == .ai {
                // One scroll surface keeps the full read-only source reachable without
                // allowing a long source to push the answer outside the window.
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            aiComposer.padding(.horizontal, MainLookupStyle.inset).padding(.vertical, 12)
                                .id("ai-composer")
                            Divider().opacity(0.65)
                            LookupResultView(model: model, openSettings: openSettings,
                                openAISettings: openAISettings, scrollsAIContent: false)
                        }
                    }
                    .onChange(of: model.focusRequest) { _ in
                        proxy.scrollTo("ai-composer", anchor: .top)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    HStack(alignment: .top, spacing: 0) {
                        if model.hasMultipleSuggestions {
                            candidateSidebar.frame(width: min(220, geometry.size.width * 0.36))
                            Divider().opacity(0.65)
                        }
                        LookupResultView(model: model, openSettings: openSettings,
                            openAISettings: openAISettings)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            Divider().opacity(0.65)
            LookupFooter(model: model, openSettings: openSettings, openAISettings: openAISettings,
                captureSelection: captureSelection, captureScreenshot: captureScreenshot, dragWindow: dragWindow) {
                Menu {
                    Button("退出 ODict") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
                } label: { Image(systemName: "ellipsis.circle").font(.system(size: 14)).frame(width: 28, height: 28) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .foregroundColor(lookupSecondaryInk).help("更多").accessibilityLabel("更多操作")
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                TranslationMethodPicker(model: model, beforeSelection: editQuery)
                Spacer().allowsHitTesting(false)
                LookupIconButton("关闭（Esc）", icon: "xmark", action: close)
            }
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
            .background { LookupDragArea(drag: dragWindow) }
            if model.mode != .ai { searchBar }
        }.padding(.horizontal, MainLookupStyle.inset).padding(.vertical, 12)
    }

    private var aiComposer: some View {
        AIComposerView(model: model.ai, text: model.query, focusRequest: model.focusRequest,
            allowsFocus: model.acceptsSearchFocus, changed: { text in
                editQuery(); model.editQuery(text, composing: false)
            }, clear: {
                model.ai.reset()
                editQuery(); model.editQuery("", composing: false); model.focusRequest = UUID()
            }, close: close, submit: { editQuery(); model.submit() })
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundColor(lookupSecondaryInk)
            CandidateSearchField(text: model.query, changed: { text, composing in
                editQuery()
                model.editQuery(text, composing: composing)
            }, focused: $searchFocused, focusRequest: model.focusRequest, allowsFocus: model.acceptsSearchFocus,
                move: { model.moveSuggestion(by: $0) }, submit: { editQuery(); model.submit() }, cancel: close)
                .frame(height: 24)
            if model.isLoading || model.isSuggesting {
                ProgressView().controlSize(.small)
                    .accessibilityLabel(model.isSuggesting ? "正在查找候选词" : "正在载入释义")
            }
            if !model.query.isEmpty {
                Button {
                    editQuery(); model.editQuery("", composing: false); model.focusRequest = UUID()
                } label: {
                    Image(systemName: "xmark.circle.fill").frame(width: 24, height: 24)
                }
                .buttonStyle(.plain).foregroundColor(lookupSecondaryInk)
                .help("清空").accessibilityLabel("清空输入")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(MainLookupStyle.shape.fill(Color(nsColor: .textBackgroundColor).opacity(0.72)))
        .overlay(MainLookupStyle.shape.strokeBorder(
            searchFocused ? Color.accentColor.opacity(0.65) : MainLookupStyle.border, lineWidth: 1
        ))
    }

    private var candidateSidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("候选词").font(.system(size: 13, weight: .semibold)).foregroundColor(lookupSecondaryInk)
                .padding(.horizontal, MainLookupStyle.inset).padding(.top, 16)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(model.suggestions) { item in
                            CandidateRow(item: item, selected: model.selectedSuggestion?.word == item.word) {
                                model.selectSuggestion(item.word)
                            }.id(item.word)
                        }
                    }.padding(.horizontal, 8).padding(.bottom, 12)
                }
                .onChange(of: model.selectedSuggestionIndex) { _ in
                    if let word = model.selectedSuggestion?.word { proxy.scrollTo(word) }
                }
            }
        }.background(Color.primary.opacity(0.025))
    }

}

private struct CandidateRow: View {
    let item: Suggestion
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                ReadingText(item.word, bold: true, fixedSize: 15).foregroundColor(.primary)
                    .lineLimit(2)
                if let text = item.translationPreview ?? item.translation {
                    ReadingText(text, fixedSize: 13).foregroundColor(lookupSecondaryInk).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
            .overlay(alignment: .leading) {
                if selected { Capsule().fill(Color.accentColor).frame(width: 2, height: 16) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LookupRowStyle(hovered: hovered, selected: selected))
        .onHover { hovered = $0 }
        .accessibilityValue(selected ? "已选中" : "")
    }
}

