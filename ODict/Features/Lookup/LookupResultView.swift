import SwiftUI
import AppKit

// Shared ink remains readable on glass and reduced-transparency surfaces.
let lookupSecondaryInk = Color(nsColor: .labelColor).opacity(0.72)

struct LookupResultView: View {
    @ObservedObject var model: LookupModel
    let openSettings: () -> Void
    let openAISettings: () -> Void
    var isCapture = false
    var scrollsAIContent = true
    @StateObject private var localRenderer = LocalArticleRenderer()

    /// 取词模式换词期间短暂复用上一词条渲染树，避免快速切换时闪现空白加载页
    private var activeResult: LookupResult? {
        model.result ?? (isCapture ? model.retainedCaptureResult : nil)
    }

    var body: some View {
        Group {
            if !model.contentVisible {
                EmptyView()
            } else if model.captureIsBusy {
                DictionaryLoadingView(status: model.captureStatus ?? "正在取词…", compact: isCapture)
            } else if model.query.isEmpty, model.captureStatus == nil, !isCapture {
                if scrollsAIContent { ScrollView { historyContent } }
                else { historyContent }
            } else if (model.mode == .ai || model.isUsingAIForCurrentQuery) && model.captureStatus == nil {
                VStack(spacing: 0) {
                    if model.isLoading {
                        DictionaryLoadingView(status: "正在读取历史结果…", compact: isCapture)
                    } else {
                        if let message = model.message {
                            Text(message).font(AppTypography.secondary).foregroundColor(.secondary).padding(isCapture ? 14 : 16)
                        }
                        AIResultView(model: model.ai, query: model.query, openSettings: openAISettings,
                            isPresentation: isCapture,
                            restoredInput: model.restoreAIInput, showsSourceBeforeAnswer: model.isUsingAIForCurrentQuery,
                            showsSource: isCapture || model.mode != .ai, scrollsContent: scrollsAIContent)
                    }
                }
            } else if activeResult == nil && (model.isLoading || model.isSuggesting) {
                DictionaryLoadingView(query: model.query, compact: isCapture)
            } else if let article = activeResult?.local, model.contentVisible {
                VStack(alignment: .leading, spacing: 0) {
                    LocalArticleView(article: article, renderer: localRenderer, isCapture: isCapture, lookup: { model.lookup($0) })
                    if let notice = model.message ?? activeResult?.notice {
                        Text(notice).font(AppTypography.secondary).foregroundColor(.secondary).padding(12)
                    }
                }
            } else {
                detailPane
            }
        }
        .overlay(alignment: .bottom) {
            if !model.query.isEmpty { TranslationHistoryStatus(history: model.translationHistory).padding(12) }
        }
        .onChange(of: model.contentVisible) { visible in
            if !visible { localRenderer.park() }
        }
        .onChange(of: model.mode) { mode in
            if mode == .ai { localRenderer.release() }
        }
        .onChange(of: model.isUsingAIForCurrentQuery) { active in
            if active { localRenderer.park() }
        }
        .onChange(of: activeResult?.system != nil) { system in
            if system { localRenderer.park() }
        }
        .onChange(of: activeResult?.remote != nil) { online in
            if online { localRenderer.park() }
        }
        .onDisappear { localRenderer.release() }

    }

    private var historyContent: some View {
        TranslationHistoryView(history: model.translationHistory, select: model.openHistory,
            openSettings: openSettings, clear: model.clearHistory).padding(MainLookupStyle.inset)
    }

    private var detailPane: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: isCapture ? 12 : 20) {
                    if let status = model.captureStatus {
                        LookupNotice(title: "本次取词未完成",
                            message: status, icon: "text.viewfinder",
                            footnote: "关闭窗口后，可重新使用取词快捷键。") { EmptyView() }
                    } else if let article = activeResult?.system {
                        ReadingText(article.word, bold: true, fixedSize: isCapture ? 21 : 30).textSelection(.enabled)
                        ReadingText(article.readingText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Text("来源：macOS 系统词典").font(AppTypography.caption).foregroundColor(lookupSecondaryInk)
                    } else if let entry = activeResult?.remote {
                        entryContent(entry)
                        if let source = activeResult?.source {
                            Text("来源：" + source).font(AppTypography.caption).foregroundColor(lookupSecondaryInk)
                        }
                    } else if model.query.isEmpty {
                        emptyState
                    }
                    if model.offersAITranslation {
                        aiTranslationOffer
                    } else if let message = model.message {
                        if activeResult != nil {
                            Text(message).font(AppTypography.secondary).foregroundColor(lookupSecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            LookupNotice(title: "暂时无法完成查询", message: message,
                                source: model.query.isEmpty ? nil : model.query,
                                footnote: isCapture ? "关闭窗口后，可重新使用取词快捷键。" : "可以修改输入后再次查询。") {
                                Button("打开设置", action: openSettings).buttonStyle(LookupActionStyle())
                            }
                        }
                    }
                }
                .id("entry-top")
                .padding(isCapture ? 15 : MainLookupStyle.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // New entry starts at its heading instead of inheriting a long previous word's scroll position.
            .onChange(of: activeResult?.remote?.word) { _ in proxy.scrollTo("entry-top", anchor: .top) }
        }
    }

    private var aiTranslationOffer: some View {
        LookupNotice(title: model.sentenceDetected ? "用 AI 翻译这段内容？" : "词典暂未找到释义",
            message: model.query.count > AIConfiguration.maximumInput
                ? (model.message ?? "请缩短内容后再查询。")
                : model.sentenceDetected ? "这段内容可能是句子，词典更适合查询单词和短语。"
                : "词典中没有找到对应释义，可以尝试用 AI 翻译。",
            icon: "sparkles", source: model.query,
            footnote: model.query.count > AIConfiguration.maximumInput ? nil : model.ai.isConfigured
                ? "原文将发送至已配置的 AI 服务。"
                : "在「设置 → AI」配置服务后，再确认翻译。") {
            if model.query.trimmingCharacters(in: .whitespacesAndNewlines).count <= AIConfiguration.maximumInput {
                if model.ai.isConfigured {
                    Button(action: { model.selectMethod(.ai) }) {
                        Label("使用 AI 翻译", systemImage: "sparkles")
                    }.buttonStyle(LookupActionStyle(prominent: true))
                } else {
                    Button(action: openAISettings) {
                        Label("配置 AI 服务", systemImage: "slider.horizontal.3")
                    }.buttonStyle(LookupActionStyle(prominent: true))
                }
            }
        }
    }

    private var emptyState: some View {
        LookupEmptyState(subtitle: "输入英文查释义，输入中文找单词", openSettings: openSettings)
    }

    private func entryContent(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: isCapture ? 11 : 16) {
            VStack(alignment: .leading, spacing: isCapture ? 4 : 8) {
                ReadingText(entry.word, bold: true, fixedSize: isCapture ? 21 : 30).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let phonetic = entry.phonetic, !phonetic.isEmpty {
                    ReadingText(phonetic, fixedSize: isCapture ? 13 : 14).foregroundColor(lookupSecondaryInk).textSelection(.enabled)
                }
            }
            if let translation = entry.translation, !translation.isEmpty { definition("中文释义", translation) }
            if let text = entry.definition, !text.isEmpty {
                Divider()
                definition("英文释义", text)
            }
            if !entry.inflections.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: isCapture ? 9 : 8) {
                    ForEach(Array(entry.inflections.enumerated()), id: \.offset) { _, form in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(form.typeName).font(AppTypography.caption).foregroundColor(lookupSecondaryInk)
                            Button { model.lookup(form.form) } label: { ReadingText(form.form, fixedSize: 13) }.buttonStyle(.link)
                                .font(AppTypography.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if !entry.tags.isEmpty {
                Text(entry.tags.map { $0.name ?? $0.code }.joined(separator: " · "))
                    .font(AppTypography.caption).foregroundColor(lookupSecondaryInk)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 12, weight: .medium)).foregroundColor(lookupSecondaryInk)
    }

    private func definition(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: isCapture ? 9 : 8) {
            sectionTitle(title)
            ReadingText(text)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct RecentLookupHeader: View {
    var isSaving = false
    var clearDisabled = false
    let clear: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text("最近查过")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            if isSaving {
                ProgressView().controlSize(.small).help("正在保存历史记录")
            }
            Button(action: clear) {
                HistoryBroomIcon()
                    .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                    .frame(width: 18, height: 18)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(clearDisabled)
            .help("清除历史记录")
            .accessibilityLabel("清除历史记录")
        }
        .foregroundColor(lookupSecondaryInk)
    }
}

private struct HistoryBroomIcon: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let scale = min(rect.width, rect.height) / 18
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * scale, y: rect.minY + y * scale)
        }
        path.move(to: point(15, 2))
        path.addLine(to: point(9, 8))
        path.move(to: point(7, 7))
        path.addLine(to: point(11, 11))
        path.addLine(to: point(8, 16))
        path.addQuadCurve(to: point(2, 10), control: point(3, 16))
        path.closeSubpath()
        path.move(to: point(7, 10))
        path.addLine(to: point(4, 13))
        path.move(to: point(9, 12))
        path.addLine(to: point(6, 15))
        return path
    }
}

struct LookupEmptyState: View {
    let subtitle: String
    let openSettings: () -> Void

    var body: some View {
        LookupNotice(title: "随手一查，继续阅读", message: subtitle, icon: "book.closed") {
            Button("快捷键与设置", action: openSettings).buttonStyle(LookupActionStyle())
        }.padding(.vertical, 14)
    }
}
