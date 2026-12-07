import SwiftUI

/// 左键单击立即播放首位已启用发音来源（播放中再次点击停止），右键呼出原生菜单切换其他来源；
/// 固定 28×28 纯图标几何盒模型，消除气泡展开与不同控件基线切换造成的布局跳动。
struct PronunciationButton: View {
    let text: String
    let owner: UUID
    @ObservedObject private var settings = PronunciationSettingsStore.shared
    @ObservedObject private var playback = PronunciationService.shared

    private var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var state: PronunciationService.State {
        playback.owner == owner ? playback.state : .idle
    }

    private var isActive: Bool {
        state == .loading || state == .playing
    }

    private var primarySource: PronunciationSource? {
        settings.enabledSources.first
    }

    private var activeSource: PronunciationSource? {
        if playback.owner == owner, let id = playback.sourceID,
           let matched = settings.enabledSources.first(where: { $0.id == id }) {
            return matched
        }
        return primarySource
    }

    private var disabled: Bool {
        trimmedText.isEmpty || primarySource == nil
    }

    private var iconName: String {
        switch state {
        case .idle: return "speaker.wave.2"
        case .loading: return "speaker.wave.1"
        case .playing: return "speaker.wave.2.fill"
        case .error: return "speaker.slash"
        }
    }

    private var iconTint: Color {
        switch state {
        case .idle:
            return lookupSecondaryInk
        case .loading:
            return (activeSource?.iconColor ?? Color.accentColor).opacity(0.65)
        case .playing:
            return activeSource?.iconColor ?? Color.accentColor
        case .error:
            return Color.red.opacity(0.85)
        }
    }

    private var status: String {
        if trimmedText.isEmpty { return "输入文字后发音" }
        guard let primary = primarySource else { return "请在设置中添加并启用发音来源" }
        let switchHint = settings.enabledSources.count > 1 ? "（右键切换来源）" : ""
        switch state {
        case .idle:
            return "播放\(primary.name)\(switchHint)"
        case .loading:
            return "正在加载\(activeSource?.name ?? "发音")，点击停止\(switchHint)"
        case .playing:
            return "正在播放\(activeSource?.name ?? "发音")，点击停止\(switchHint)"
        case .error:
            return (playback.errorMessage ?? "发音失败，点击重试") + switchHint
        }
    }

    var body: some View {
        Button {
            if isActive {
                playback.stop(owner: owner)
            } else if let source = primarySource {
                playback.play(source: source, text: text, owner: owner)
            }
        } label: {
            Image(systemName: iconName)
                .font(.system(size: 14))
                .frame(width: 28, height: 28, alignment: .center)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(iconTint)
        .disabled(disabled)
        .help(status)
        .accessibilityLabel("发音")
        .accessibilityValue(status)
        .contextMenu {
            ForEach(settings.enabledSources) { source in
                Button {
                    playback.play(source: source, text: text, owner: owner)
                } label: {
                    Text(source.id == primarySource?.id ? "\(source.name)（默认）" : source.name)
                }
            }
            if isActive {
                Divider()
                Button("停止播放") {
                    playback.stop(owner: owner)
                }
            }
        }
        .onDisappear { playback.stop(owner: owner) }
    }
}
