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
    var contentHeightChanged: (CGFloat) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 0) {
            LookupResultView(model: model, openSettings: openSettings,
                openAISettings: openAISettings, isCapture: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            LookupFooter(model: model, openSettings: openSettings, openAISettings: openAISettings,
                captureSelection: captureSelection, captureScreenshot: captureScreenshot, dragWindow: dragWindow,
                showsCaptureTools: false) {
                Button(action: togglePin) {
                    Image(systemName: presentation.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 14))
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(presentation.isPinned ? Color.accentColor : lookupSecondaryInk)
                .help(presentation.isPinned ? "取消固定位置" : "固定窗口位置")
                .accessibilityLabel(presentation.isPinned ? "取消固定位置" : "固定窗口位置")
                .accessibilityValue(presentation.isPinned ? "已固定" : "未固定")
                LookupIconButton("关闭", icon: "xmark", action: close)
            }
            .reportCaptureHeight(presentation.fitsContentHeight, part: .footer)
        }
        .environment(\.measuresLookupContent, presentation.fitsContentHeight)
        .onPreferenceChange(CaptureContentHeights.self) { heights in
            guard presentation.fitsContentHeight, let result = heights[.result], result > 0,
                  let footer = heights[.footer] else { return }
            contentHeightChanged(result + footer + (heights[.notice] ?? 0) + 1)
        }
        .background(Color.white)
        // Reuse the result's top inset rather than adding a title bar or height.
        .overlay(alignment: .top) {
            LookupDragArea(drag: dragWindow)
                .frame(height: 12)
                .overlay {
                    Capsule().fill(Color.secondary.opacity(0.25))
                        .frame(width: 28, height: 3)
                        .allowsHitTesting(false)
                }
                .help("拖动以移动窗口")
        }
        .overlay(alignment: .bottomTrailing) {
            LookupResizeGrip().frame(width: 16, height: 16).padding(2)
        }
        .environment(\.colorScheme, .light)
    }
}
