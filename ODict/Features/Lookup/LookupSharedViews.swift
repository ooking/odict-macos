import SwiftUI
import AppKit

struct LookupFooter<Trailing: View>: View {
    @ObservedObject var model: LookupModel
    let openSettings: () -> Void
    let openAISettings: () -> Void
    let captureSelection: () -> Void
    let captureScreenshot: () -> Void
    let dragWindow: (NSEvent) -> Void
    @State private var activeGuide: CaptureMethod?
    var showsCaptureTools = true
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "book.closed.fill").font(.system(size: 14)).foregroundColor(.accentColor)
                .allowsHitTesting(false)
            if showsCaptureTools {
                Text("ODict").font(.system(size: 12, weight: .semibold)).allowsHitTesting(false)
            } else {
                TranslationMethodPicker(model: model, compact: true)
            }
            Spacer().allowsHitTesting(false)
            PronunciationButton(text: model.query, owner: model.pronunciationOwner)
            if showsCaptureTools {
                CaptureToolTipIcon(activeGuide: $activeGuide, method: .selection, icon: "text.cursor", openSettings: openSettings, action: captureSelection)
                CaptureToolTipIcon(activeGuide: $activeGuide, method: .screenshot, icon: "viewfinder", openSettings: openSettings, action: captureScreenshot)
                CaptureToolTipIcon(activeGuide: $activeGuide, method: .hover, icon: "cursorarrow.rays", openSettings: openSettings)
                Button(action: model.mode == .ai ? openAISettings : openSettings) {
                    Image(systemName: "gearshape").font(.system(size: 14))
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundColor(lookupSecondaryInk)
                .help("设置（⌘,）").accessibilityLabel("设置").keyboardShortcut(",", modifiers: .command)
            }
            trailing()
        }
        .padding(.horizontal, showsCaptureTools ? MainLookupStyle.inset : 18)
        .padding(.vertical, showsCaptureTools ? 8 : 5)
        .background { LookupDragArea(drag: dragWindow) }
    }

}

/// Each guide shares its opt-in with settings; only explicit capture tools receive actions.
private struct CaptureToolTipIcon: View {
    let method: CaptureMethod
    let icon: String
    let openSettings: () -> Void
    let action: (() -> Void)?
    @AppStorage private var enabled: Bool
    @Binding private var activeGuide: CaptureMethod?
    private var showsGuide: Bool { activeGuide == method }
    @State private var showsAuthorization = false

    init(activeGuide: Binding<CaptureMethod?>, method: CaptureMethod, icon: String, openSettings: @escaping () -> Void, action: (() -> Void)? = nil) {
        _activeGuide = activeGuide
        self.method = method
        self.icon = icon
        self.openSettings = openSettings
        self.action = action
        _enabled = AppStorage(wrappedValue: false, method.preferenceKey)
    }

    var body: some View {
        Button {
            enabledBinding.wrappedValue.toggle()
            activeGuide = method
        } label: {
            Image(systemName: icon).font(.system(size: 14))
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
            .buttonStyle(.plain)
            .foregroundColor(enabled ? Color.accentColor : Color.gray)
            .accessibilityLabel(method.title)
            .accessibilityValue(enabled ? "已开启" : "已关闭")
            .accessibilityHint("点击切换开关并查看取词示意")
            .onHover { inside in
                if inside { activeGuide = method }
            }
            .background {
                CaptureGuideAnchor(visible: showsGuide, dismiss: dismissGuide) { guide }
                    .allowsHitTesting(false)
            }
            .onChange(of: showsGuide) { visible in
                if !visible { showsAuthorization = false }
            }
            .onDisappear(perform: dismissGuide)
    }

    private var guide: some View {
        VStack(spacing: 12) {
            HStack {
                Text(method.title).font(AppTypography.section)
                Spacer()
                Text(enabled ? "已开启" : "已关闭")
                    .font(AppTypography.caption)
                    .foregroundColor(enabled ? Color.accentColor : Color.secondary)
                Toggle("启用\(method.title)", isOn: enabledBinding)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if showsAuthorization && !enabled {
                HStack {
                    Text("开启\(method.title)需要\(method.permissionTitle)权限。")
                        .font(AppTypography.caption)
                    Spacer()
                    Button("前往设置") {
                        dismissGuide()
                        openSettings()
                    }
                }
            }
            CaptureMethodGuide(method: method)
            if let action = action {
                Button(method == .selection ? "读取选中文字" : "立即截图") {
                    dismissGuide()
                    action()
                }
                .buttonStyle(.bordered)
                .disabled(!enabled)
            }
        }
        .padding(18).frame(width: 320)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(get: { enabled }, set: { newValue in
            guard !newValue || method.permissionAllowed else {
                showsAuthorization = true
                return
            }
            showsAuthorization = false
            enabled = newValue
            if method == .hover {
                NotificationCenter.default.post(name: HoverLookupController.preferenceChanged, object: nil)
            }
        })
    }

    private func dismissGuide() {
        if showsGuide { activeGuide = nil }
        showsAuthorization = false
    }
}

/// Keep the anchor clickable while the guide is open. A transient popover
/// would treat the button's mouse-down as an outside click.
private struct CaptureGuideAnchor<Content: View>: NSViewRepresentable {
    let visible: Bool
    let dismiss: () -> Void
    let content: () -> Content

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        guard visible else { view.reset(); return }
        view.present(content(), dismiss: dismiss)
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) {
        view.reset()
    }

    final class Anchor: NSView, NSPopoverDelegate {
        private var popover: NSPopover?
        private var monitor: Any?
        private var dismiss: (() -> Void)?

        func present(_ content: Content, dismiss: @escaping () -> Void) {
            guard let window = window else { return }
            self.dismiss = dismiss
            if let bubble = popover, let host = bubble.contentViewController as? NSHostingController<Content> {
                host.rootView = content
                host.view.layoutSubtreeIfNeeded()
                let size = host.view.fittingSize
                if bubble.contentSize != size { bubble.contentSize = size }
                return
            }
            let bubble = NSPopover()
            bubble.animates = false
            bubble.behavior = .applicationDefined
            bubble.delegate = self
            let host = NSHostingController(rootView: content)
            bubble.contentViewController = host
            bubble.contentSize = host.view.fittingSize
            popover = bubble
            bubble.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
            NotificationCenter.default.addObserver(self, selector: #selector(closeGuide),
                name: NSApplication.didResignActiveNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(closeGuide),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
                guard let self = self else { return event }
                if event.type == .keyDown {
                    guard event.keyCode == 53 else { return event }
                    self.popover?.close()
                    return nil
                }
                if event.window === self.window && self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    return event
                }
                if event.window !== self.popover?.contentViewController?.view.window {
                    self.popover?.close()
                }
                return event
            }
        }

        @objc private func closeGuide(_ notification: Notification) {
            if let window = notification.object as? NSWindow, window.occlusionState.contains(.visible) { return }
            popover?.close()
        }

        func popoverDidClose(_ notification: Notification) {
            let callback = dismiss
            reset()
            callback?()
        }

        func reset() {
            guard popover != nil else { return }
            if let monitor = monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            popover?.delegate = nil
            popover?.close()
            popover = nil
            dismiss = nil
        }
    }
}

struct LookupIconButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    init(_ title: String, icon: String, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14))
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundColor(lookupSecondaryInk)
        .help(title).accessibilityLabel(title)
    }
}

/// Drag only the header/footer background, preserving input controls and selectable results.
struct LookupDragArea: NSViewRepresentable {
    let drag: (NSEvent) -> Void
    func makeNSView(context: Context) -> DragView { DragView(drag: drag) }
    func updateNSView(_ view: DragView, context: Context) { view.drag = drag }

    final class DragView: NSView {
        var drag: (NSEvent) -> Void
        init(drag: @escaping (NSEvent) -> Void) {
            self.drag = drag
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { drag(event) }
    }
}

/// A small, directly draggable affordance for the borderless capture panel.
/// AppKit delivers drag/up events only for this gesture; no event monitor is retained.
struct LookupResizeGrip: NSViewRepresentable {
    func makeNSView(context: Context) -> GripView { GripView(frame: .zero) }
    func updateNSView(_ view: GripView, context: Context) {}

    final class GripView: NSView {
        private var initialFrame: NSRect?
        private var initialPointer = NSPoint.zero

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            toolTip = "拖动以调整窗口大小"
            setAccessibilityLabel("调整窗口大小")
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.secondaryLabelColor.withAlphaComponent(0.6).setStroke()
            let path = NSBezierPath()
            path.lineWidth = 1
            path.lineCapStyle = .round
            for offset in [CGFloat(0), 4, 8] {
                path.move(to: NSPoint(x: 3 + offset, y: 3))
                path.line(to: NSPoint(x: 13, y: 13 - offset))
            }
            path.stroke()
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            initialFrame = window.frame
            initialPointer = NSEvent.mouseLocation
            window.delegate?.windowWillStartLiveResize?(Notification(name: NSWindow.willStartLiveResizeNotification, object: window))
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let initialFrame else { return }
            let pointer = NSEvent.mouseLocation
            let visible = window.screen?.visibleFrame ?? initialFrame
            let maximumWidth = max(window.minSize.width, min(window.maxSize.width, visible.maxX - initialFrame.minX))
            let maximumHeight = max(window.minSize.height, min(window.maxSize.height, initialFrame.maxY - visible.minY))
            let width = min(max(initialFrame.width + pointer.x - initialPointer.x, window.minSize.width), maximumWidth)
            let height = min(max(initialFrame.height - pointer.y + initialPointer.y, window.minSize.height), maximumHeight)
            // Keep the top-left corner fixed, matching native bottom-right resizing.
            window.setFrame(NSRect(x: initialFrame.minX, y: initialFrame.maxY - height,
                                   width: width, height: height), display: true)
        }

        override func mouseUp(with event: NSEvent) {
            guard initialFrame != nil else { return }
            initialFrame = nil
            guard let window else { return }
            window.delegate?.windowDidEndLiveResize?(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
        }
    }
}



/// Shared, passive presentation for lookup decisions and recoverable status messages.
/// No observers, retained services, timers or hover state are needed here.
struct LookupNotice<Actions: View>: View {
    let title: String
    let message: String
    var icon = "info.circle"
    var isBusy = false
    var source: String? = nil
    var footnote: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.accentColor.opacity(0.09))
                    if isBusy { ProgressView().controlSize(.small) }
                    else {
                        Image(systemName: icon).font(.system(size: 17, weight: .medium))
                            .foregroundColor(.accentColor).accessibilityHidden(true)
                    }
                }.frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.system(size: 17, weight: .semibold)).foregroundColor(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(message).font(AppTypography.secondary).foregroundColor(lookupSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let source, !source.isEmpty { LookupSourceText(text: source) }
            actions()
            if let footnote {
                Text(footnote).font(AppTypography.caption).foregroundColor(lookupSecondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}

struct LookupSourceText: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("原文").font(AppTypography.caption).foregroundColor(lookupSecondaryInk)
            ReadingText(text, fixedSize: 14).foregroundColor(.primary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.06)))
    }
}

/// Explicit fill and contrast keep primary actions visible in light capture panels.
/// Native Button semantics, keyboard handling and focus behavior are preserved.
struct LookupActionStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .foregroundColor(prominent ? .white : .primary)
            .background(RoundedRectangle(cornerRadius: 9)
                .fill(prominent ? Color.accentColor : Color.primary.opacity(configuration.isPressed ? 0.09 : 0.045)))
            .overlay(RoundedRectangle(cornerRadius: 9)
                .strokeBorder(prominent ? Color.clear : Color.primary.opacity(0.09)))
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.8 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 9))
    }
}
