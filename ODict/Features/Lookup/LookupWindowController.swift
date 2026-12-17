import AppKit
import Carbon.HIToolbox
import SwiftUI

struct LookupWindowActions {
    var openSettings: () -> Void
    var captureSelection: () -> Void
    var captureScreenshot: () -> Void
    var editQuery: () -> Void
    var interacted: () -> Void
    var dismissed: (_ restoresSourceFocus: Bool) -> Void
    var openAISettings: () -> Void = {}
    var openSetup: (SettingsCategory) -> Void = { _ in }
}

/// Owns window placement, bounded content sizing and visible-session event monitors.
@MainActor
final class LookupWindowController: NSObject, NSWindowDelegate {
    private let panel = LookupPanel(contentRect: CGRect(origin: .zero, size: LookupWindowLayout.defaultSize),
        styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
    private let model: LookupModel
    private let status: MenuBarController
    private let actions: LookupWindowActions
    private let presentation = LookupPresentation()
    private let preferences: UserDefaults
    private static let sizeKey = "lookup.windowSize.v1"
    private static let panelExitDismissDelay: TimeInterval = 0.35
    private var normalSize = LookupWindowLayout.defaultSize
    private var autoDismissWork: DispatchWorkItem?
    private var openedByHover = false
    private var prefersSideAvoidance = false
    private var anchorPlacement: CaptureAnchorPlacement?
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var userPositioned = false
    private var isResizing = false
    private var anchor: CGRect?
    private var pinnedCaptureOrigin: CGPoint?
    private var containerView: LookupWindowContainerView?
    private var appliedBackdrop: (frosted: Bool, hex: String)?

    init(model: LookupModel, status: MenuBarController, actions: LookupWindowActions, preferences: UserDefaults = .standard) {
        self.model = model
        self.status = status
        self.actions = actions
        self.preferences = preferences
        super.init()
        configure()
        NotificationCenter.default.addObserver(self, selector: #selector(captureSettingsChanged),
            name: CaptureWindowSettings.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(captureWidthChanged),
            name: CaptureWindowSettings.widthChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(captureHeightChanged),
            name: CaptureWindowSettings.heightChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(captureAppearanceChanged),
            name: CaptureWindowSettings.appearanceChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBackdropChanged),
            name: LookupWindowSettings.backdropChanged, object: nil)
    }

    private(set) var isHover = false
    func contains(_ point: CGPoint) -> Bool { panel.isVisible && panel.frame.contains(point) }

    var isCapture: Bool { presentation.mode == .capture }
    // A persistent capture window can still receive subsequent hover results.
    var acceptsHoverLookup: Bool { !isVisible || isCapture }

    var isVisible: Bool { panel.isVisible }

    /// An ordered-in window may still be behind another app or on another Space.
    /// Nonactivating floating panels can own keyboard focus without activating ODict.
    var isPresentedForInteraction: Bool {
        panel.isVisible && panel.isKeyWindow && panel.isOnActiveSpace
            && panel.occlusionState.contains(.visible)
            && (panel.isFloatingPanel || NSApp.isActive)
    }

    /// Restore an existing manual session without resetting its query or AI override.
    func showManual() {
        guard panel.isVisible, !isCapture else {
            show(anchor: nil)
            return
        }
        focusManualWindow()
    }

    private func focusManualWindow() {
        // Settings shares the normal window level with lookup. Activate the app
        // before ordering lookup so it can come forward from behind another app.
        if !panel.isFloatingPanel { NSApp.activate(ignoringOtherApps: true) }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        model.focusRequest = UUID()
    }

    /// Settings uses a normal window. While it is open, use the same level so
    /// ordinary click/activation ordering works without hiding either window.
    func setSettingsPresented(_ presented: Bool) {
        panel.isFloatingPanel = !presented
        panel.level = presented ? .normal : .floating
    }

    private func configure() {
        panel.delegate = self
        panel.onInteraction = { [weak self] in self?.promote() }
        panel.onEscape = { [weak self] in
            guard let self, self.isCapture, self.isVisible else { return false }
            self.hide()
            return true
        }
        panel.contentMinSize = LookupWindowLayout.minimumSize
        if let saved = preferences.array(forKey: Self.sizeKey) as? [Double], saved.count == 2,
           saved.allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 4096 }) {
            panel.setContentSize(NSSize(width: max(saved[0], LookupWindowLayout.minimumSize.width),
                                       height: max(saved[1], LookupWindowLayout.minimumSize.height)))
        }
        normalSize = panel.frame.size
        panel.onMouseEntered = { [weak self] in self?.cancelAutoDismiss() }
        panel.onMouseExited = { [weak self] in self?.requestHoverAutoDismiss(exitedPanel: true) }
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.title = "ODict 查词"
        panel.acceptsMouseMovedEvents = true
        let hostingView = NSHostingView(rootView: LookupView(model: model,
            openSettings: actions.openSettings,
            close: { [weak self] in self?.hide() },
            captureSelection: actions.captureSelection, captureScreenshot: actions.captureScreenshot,
            editQuery: actions.editQuery, openAISettings: actions.openAISettings, presentation: presentation,
            dragWindow: { [weak self] event in self?.dragWindow(event) },
            togglePin: { [weak self] in self?.togglePin() },
            toggleExpand: { [weak self] in self?.toggleExpand() },
            openSetup: actions.openSetup))
        if #available(macOS 13.0, *) { hostingView.sizingOptions = [] }
        let cornerRadius: CGFloat
        if #available(macOS 26.0, *) {
            cornerRadius = 16
        } else {
            cornerRadius = 12
        }
        let container = LookupWindowContainerView(
            frame: CGRect(origin: .zero, size: panel.contentLayoutRect.size),
            cornerRadius: cornerRadius,
            contentView: hostingView)
        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: panel,
            userInfo: nil)
        container.addTrackingArea(tracking)
        panel.contentView = container
        self.containerView = container
        applyWindowBackdrop(force: true)
    }

    /// 仅更新位于 NSHostingView 下方的底板视图与窗口外观，不移出内容视图，避免查词结果消失。
    private func applyWindowBackdrop(force: Bool = false) {
        let frosted = LookupWindowSettings.frostedGlassEnabled(in: preferences)
        let hex = LookupWindowSettings.backgroundColorHex(in: preferences)
        if !force, let appliedBackdrop, appliedBackdrop.frosted == frosted, appliedBackdrop.hex == hex {
            return
        }
        appliedBackdrop = (frosted, hex)
        let tintColor = LookupWindowSettings.backgroundColor(in: preferences)
        panel.appearance = LookupWindowSettings.preferredAppearance(for: tintColor)
        containerView?.updateBackdrop(frosted: frosted, tintColor: tintColor)
        panel.invalidateShadow()
    }

    private func targetScreen() -> NSScreen? {
        if let anchor {
            return NSScreen.screens.max { left, right in
                let l = left.frame.intersection(anchor), r = right.frame.intersection(anchor)
                return (l.isNull ? 0 : l.width * l.height) < (r.isNull ? 0 : r.width * r.height)
            } ?? panel.screen ?? NSScreen.main
        }
        return status.screen ?? panel.screen ?? NSScreen.main
    }

    private func targetCaptureHeight(on screen: NSScreen?) -> CGFloat {
        let desired = presentation.isExpanded
            ? CaptureWindowSettings.maximumHeight(in: preferences)
            : CaptureWindowSettings.height(in: preferences)
        guard let screen else { return desired }
        let available = screen.visibleFrame.insetBy(dx: 8, dy: 8).height
        return min(max(desired, LookupWindowLayout.minimumCaptureSize.height), available)
    }

    private func updateBarPlacement() {
        guard isCapture else {
            if presentation.placesBarAtBottom { presentation.placesBarAtBottom = false }
            return
        }
        // 已固定窗口保持当前栏位稳定不跳变；未固定窗口在翻至单词上方时将工具栏吸附到底部以贴近鼠标
        guard !presentation.isPinned else { return }
        let atBottom = anchorPlacement == .above
        if presentation.placesBarAtBottom != atBottom {
            presentation.placesBarAtBottom = atBottom
        }
    }

    private func updateMovability() {
        let locked = isCapture && presentation.isPinned
        panel.isMovable = !locked
        panel.isMovableByWindowBackground = !locked
    }

    private func position() {
        if let anchor = anchor {
            guard let screen = targetScreen() else { return }
            fitToScreen(screen)
            let placed = CaptureGeometry.placedOrigin(
                size: panel.frame.size, anchor: anchor, visible: screen.visibleFrame,
                hover: isHover || prefersSideAvoidance)
            anchorPlacement = placed.placement
            updateBarPlacement()
            panel.setFrameOrigin(placed.origin)
            return
        }
        guard let anchor = status.anchor else { return }
        let screen = status.screen ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        if let screen { fitToScreen(screen) }
        let size = panel.frame.size
        let x = min(max(anchor.midX - size.width / 2, visible.minX + 8), visible.maxX - size.width - 8)
        let top = min(anchor.minY - 6, visible.maxY - 6)
        let y = max(visible.minY + 8, top - size.height)
        anchorPlacement = nil
        updateBarPlacement()
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func show(anchor: CGRect?, hover: Bool = false, mode: LookupPresentationMode = .manual) {
        let mode: LookupPresentationMode = hover ? .capture : mode
        let updatingHover = hover && panel.isVisible && presentation.mode == .capture
        let startsSession = !panel.isVisible || presentation.mode != mode
        cancelAutoDismiss()
        if startsSession {
            userPositioned = false
            anchorPlacement = nil
            if presentation.isExpanded { presentation.isExpanded = false }
            openedByHover = hover
        } else if mode == .capture {
            if hover { openedByHover = true }
            else if !panel.isVisible { openedByHover = false }
        } else {
            openedByHover = false
        }
        if presentation.mode != mode {
            presentation.mode = mode
        }
        // 保留悬停单词或选区真实的屏幕矩形，仅在缺少锚点时回退至鼠标坐标
        self.anchor = mode == .capture
            ? (anchor ?? CGRect(origin: NSEvent.mouseLocation, size: CGSize(width: 1, height: 1)))
            : anchor
        prefersSideAvoidance = hover
        updateMovability()
        updateSizingPolicy(restoresSize: startsSession)
        captureAppearanceChanged()
        if mode == .manual { model.beginManual() }
        // 根据背景色亮度统一匹配窗口外观（同时覆盖主查词与取词模式）。
        panel.appearance = LookupWindowSettings.preferredAppearance(
            for: LookupWindowSettings.backgroundColor(in: preferences))
        model.resume()
        LifecycleDiagnostics.record("lookup.show.begin", panel: panel)
        isHover = hover && !panel.isKeyWindow
        panel.acceptsKeyboard = !isHover
        let acceptsSearchFocus = mode == .manual
        if model.acceptsSearchFocus != acceptsSearchFocus { model.acceptsSearchFocus = acceptsSearchFocus }

        if mode == .capture {
            if presentation.isPinned, let origin = pinnedCaptureOrigin {
                panel.setFrameOrigin(origin)
                if let screen = NSScreen.screens.first(where: { $0.frame.contains(origin) }) {
                    fitToScreen(screen)
                }
                constrainToScreen()
                pinnedCaptureOrigin = panel.frame.origin
            } else {
                // 未固定时跟随最新取词位置，使用恒定偏好尺寸一步到位显现
                userPositioned = false
                let screen = targetScreen()
                let width = CaptureWindowSettings.width(in: preferences)
                let height = targetCaptureHeight(on: screen)
                if abs(panel.frame.width - width) >= 1 || abs(panel.frame.height - height) >= 1 {
                    panel.setContentSize(NSSize(width: width, height: height))
                }
                position()
            }
        } else if !userPositioned {
            position()
        }

        if hover {
            if isHover { panel.makeFirstResponder(nil) }
            panel.orderFrontRegardless()
        } else if mode == .manual {
            focusManualWindow()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
        updateClickMonitors()
        status.highlight(true)
        LifecycleDiagnostics.record(updatingHover ? "lookup.hoverUpdated" : "lookup.show.end", panel: panel)
    }

    func promote() {
        guard isHover else { return }
        isHover = false
        panel.acceptsKeyboard = true
        model.acceptsSearchFocus = presentation.mode == .manual
        actions.interacted()
        panel.makeKey()
    }

    func hide(restoringSourceFocus: Bool = true) {
        LifecycleDiagnostics.record("lookup.hide.requested", panel: panel)
        stopClickMonitors()
        cancelAutoDismiss()
        anchorPlacement = nil
        openedByHover = false
        prefersSideAvoidance = false
        model.acceptsSearchFocus = false
        panel.endEditing(for: nil)
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        isResizing = false
        isHover = false
        userPositioned = false
        // 固定与展开状态仅在单次可见会话内保持，关闭后复位
        if presentation.isPinned { presentation.isPinned = false }
        if presentation.isExpanded { presentation.isExpanded = false }
        if presentation.placesBarAtBottom { presentation.placesBarAtBottom = false }
        pinnedCaptureOrigin = nil
        updateMovability()
        status.highlight(false)
        actions.dismissed(restoringSourceFocus)
    }

    private func togglePin() {
        presentation.isPinned.toggle()
        pinnedCaptureOrigin = presentation.isPinned ? panel.frame.origin : nil
        if presentation.isPinned { cancelAutoDismiss() }
        updateMovability()
        updateClickMonitors()
    }

    /// 在默认高度与展开深读高度之间切换，按源单词相对方位锁边延展
    private func toggleExpand() {
        guard isCapture, let screen = panel.screen ?? targetScreen() else { return }
        promote()
        presentation.isExpanded.toggle()
        let target = targetCaptureHeight(on: screen)
        guard abs(panel.frame.height - target) >= 1 else { return }
        let followAnchor = !userPositioned && !presentation.isPinned ? anchor : nil
        let resized = CaptureGeometry.resizedFrame(
            current: panel.frame, targetHeight: target,
            anchor: followAnchor, placement: anchorPlacement,
            visible: screen.visibleFrame, hover: isHover || prefersSideAvoidance)
        if followAnchor != nil {
            anchorPlacement = resized.placement
            updateBarPlacement()
        }
        panel.setFrame(resized.frame, display: true)
        if presentation.isPinned { pinnedCaptureOrigin = panel.frame.origin }
    }

    private func dragWindow(_ event: NSEvent) {
        guard !(isCapture && presentation.isPinned) else { return }
        promote()
        userPositioned = true
        panel.performDrag(with: event)
    }

    /// 鼠标离开源单词（已经历底层宽限期）或从弹窗内移出后，执行延迟自动收起检查
    func requestHoverAutoDismiss(exitedPanel: Bool = false) {
        guard panel.isVisible, isCapture, openedByHover, !presentation.isPinned,
              CaptureWindowSettings.hoverAutoDismiss(in: preferences) else { return }
        scheduleAutoDismiss(delay: exitedPanel ? Self.panelExitDismissDelay : 0.08)
    }

    private func scheduleAutoDismiss(delay: TimeInterval) {
        autoDismissWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.autoDismissWork = nil
            self.performAutoDismissIfEligible()
        }
        autoDismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelAutoDismiss() {
        autoDismissWork?.cancel()
        autoDismissWork = nil
    }

    private func performAutoDismissIfEligible() {
        guard panel.isVisible, isCapture, openedByHover, !presentation.isPinned,
              CaptureWindowSettings.hoverAutoDismiss(in: preferences),
              !isResizing, !panel.inLiveResize else { return }
        let mouse = NSEvent.mouseLocation
        if panel.frame.insetBy(dx: -4, dy: -4).contains(mouse) { return }
        if let anchor, anchor.insetBy(dx: -4, dy: -4).contains(mouse) { return }
        // 若发音气泡或词典选择菜单仍处于打开状态，暂缓收起以免中断用户操作
        if !(panel.childWindows ?? []).filter(\.isVisible).isEmpty {
            scheduleAutoDismiss(delay: 0.45)
            return
        }
        if NSApp.windows.contains(where: { $0 !== panel && $0.isVisible && $0.level >= .popUpMenu }) {
            scheduleAutoDismiss(delay: 0.45)
            return
        }
        hide(restoringSourceFocus: false)
    }

    private func constrainToScreen() {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let frame = panel.frame
        panel.setFrameOrigin(NSPoint(
            x: max(visible.minX, min(frame.minX, visible.maxX - frame.width)),
            y: max(visible.minY, min(frame.minY, visible.maxY - frame.height))))
    }

    func screenChanged() {
        guard panel.isVisible else { return }
        if let screen = panel.screen { fitToScreen(screen) }
        if userPositioned || (isCapture && presentation.isPinned) {
            constrainToScreen()
            if isCapture && presentation.isPinned { pinnedCaptureOrigin = panel.frame.origin }
        } else { position() }
    }
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        if isCapture && presentation.isPinned { return sender.frame.size }
        return frameSize
    }

    // Native live resizing drives the flexible hosting view directly; no per-frame published state.
    func windowWillStartLiveResize(_ notification: Notification) {
        guard !(isCapture && presentation.isPinned) else { return }
        isResizing = true
        promote()
        userPositioned = true
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        isResizing = false
        constrainToScreen()
        if isCapture && presentation.isPinned { pinnedCaptureOrigin = panel.frame.origin }
        if isCapture {
            // 手动拖动取词窗口大小后直接持久化为默认宽高（展开态下更新展开高度）
            let width = CaptureWindowSettings.boundedWidth(Int(panel.frame.width.rounded()))
            preferences.set(width, forKey: CaptureWindowSettings.defaultWidthKey)
            if presentation.isExpanded {
                let expanded = CaptureWindowSettings.boundedMaximumHeight(Int(panel.frame.height.rounded()))
                preferences.set(expanded, forKey: CaptureWindowSettings.maximumHeightKey)
            } else {
                let height = CaptureWindowSettings.boundedHeight(Int(panel.frame.height.rounded()))
                preferences.set(height, forKey: CaptureWindowSettings.defaultHeightKey)
            }
        } else {
            normalSize = panel.frame.size
            preferences.set([normalSize.width, normalSize.height], forKey: Self.sizeKey)
        }
    }

    @objc private func captureSettingsChanged() {
        updateClickMonitors()
        if !CaptureWindowSettings.hoverAutoDismiss(in: preferences) {
            cancelAutoDismiss()
        }
        if isCapture, panel.isVisible, presentation.isExpanded, !panel.inLiveResize, !isResizing {
            let target = targetCaptureHeight(on: panel.screen)
            if abs(panel.frame.height - target) >= 1 {
                setSizePreservingTop(NSSize(width: panel.frame.width, height: target))
            }
        }
    }

    @objc private func captureAppearanceChanged() {
        panel.alphaValue = isCapture
            ? CaptureWindowSettings.alpha(in: preferences)
            : LookupWindowSettings.mainAlpha(in: preferences)
    }

    @objc private func windowBackdropChanged() {
        applyWindowBackdrop()
    }

    @objc private func captureWidthChanged() {
        guard isCapture, panel.isVisible, !panel.inLiveResize, !isResizing else { return }
        let target = CaptureWindowSettings.width(in: preferences)
        guard abs(panel.frame.width - target) >= 1 else { return }
        setSizePreservingTop(NSSize(width: target, height: panel.frame.height))
    }

    @objc private func captureHeightChanged() {
        guard isCapture, panel.isVisible, !presentation.isExpanded, !panel.inLiveResize, !isResizing else { return }
        let target = targetCaptureHeight(on: panel.screen)
        guard abs(panel.frame.height - target) >= 1 else { return }
        setSizePreservingTop(NSSize(width: panel.frame.width, height: target))
    }

    private func setSizePreservingTop(_ size: NSSize) {
        let top = panel.frame.maxY
        panel.setContentSize(size)
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: top - panel.frame.height))
        if let screen = panel.screen { fitToScreen(screen) }
        constrainToScreen()
        if isCapture && presentation.isPinned { pinnedCaptureOrigin = panel.frame.origin }
    }

    private func updateSizingPolicy(restoresSize: Bool = false) {
        panel.contentMinSize = isCapture ? LookupWindowLayout.minimumCaptureSize : LookupWindowLayout.minimumSize
        if restoresSize {
            let size = isCapture
                ? NSSize(width: CaptureWindowSettings.width(in: preferences),
                         height: targetCaptureHeight(on: targetScreen()))
                : normalSize
            setSizePreservingTop(size)
        }
    }

    private func updateClickMonitors() {
        let enabled = panel.isVisible && isCapture && !presentation.isPinned
            && preferences.bool(forKey: CaptureWindowSettings.closesOnOutsideClickKey)
        guard enabled else { stopClickMonitors(); return }
        guard localClickMonitor == nil, globalClickMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleOutsideClick(event)
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleOutsideClick(event)
        }
    }

    private func handleOutsideClick(_ event: NSEvent) {
        guard panel.isVisible, isCapture, !presentation.isPinned,
              !panel.frame.contains(NSEvent.mouseLocation) else { return }
        // Native menus and child windows belong to the current interaction.
        if let window = event.window {
            if window.level >= .popUpMenu { return }
            var parent: NSWindow? = window
            while let current = parent {
                if current === panel { return }
                parent = current.parent
            }
        }
        hide(restoringSourceFocus: false)
    }

    private func stopClickMonitors() {
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        localClickMonitor = nil
        globalClickMonitor = nil
    }

    deinit {
        autoDismissWork?.cancel()
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        NotificationCenter.default.removeObserver(self)
    }

    private func fitToScreen(_ screen: NSScreen) {
        let available = screen.visibleFrame.insetBy(dx: 8, dy: 8).size
        panel.contentMaxSize = NSSize(width: max(panel.contentMinSize.width, available.width),
                                     height: max(panel.contentMinSize.height, available.height))
        let size = NSSize(width: min(panel.frame.width, panel.contentMaxSize.width),
                          height: min(panel.frame.height, panel.contentMaxSize.height))
        if size != panel.frame.size { panel.setContentSize(size) }
    }

}

private final class LookupPanel: NSPanel {
    var acceptsKeyboard = true
    var onInteraction: (() -> Void)?
    var onEscape: (() -> Bool)?
    var onMouseEntered: (() -> Void)?
    var onMouseExited: (() -> Void)?

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onMouseEntered?()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onMouseExited?()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == kVK_Escape,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           onEscape?() == true { return }
        if event.type == .leftMouseDown || event.type == .rightMouseDown { onInteraction?() }
        super.sendEvent(event)
    }

    override var canBecomeKey: Bool { acceptsKeyboard }
    override var canBecomeMain: Bool { false }
}

/// 固定根容器：始终保持内容视图在最上层不脱离窗口，仅切换或更新底层背景视图。
private final class LookupWindowContainerView: NSView {
    private let cornerRadius: CGFloat
    private let contentView: NSView
    private var backdropView: NSView?
    private var tintOverlayView: LookupTintOverlayView?

    init(frame: NSRect, cornerRadius: CGFloat, contentView: NSView) {
        self.cornerRadius = cornerRadius
        self.contentView = contentView
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.masksToBounds = true

        contentView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentView)
        pinToBounds(contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateBackdrop(frosted: Bool, tintColor: NSColor?) {
        if frosted {
            let material: NSVisualEffectView
            if let existing = backdropView as? NSVisualEffectView {
                material = existing
            } else {
                backdropView?.removeFromSuperview()
                let created = NSVisualEffectView(frame: bounds)
                created.blendingMode = .behindWindow
                // 取词窗口以非激活浮窗弹出，必须固定为 .active，避免未选中时失活变灰或丢失背景色。
                created.state = .active
                created.wantsLayer = true
                created.layer?.cornerRadius = cornerRadius
                created.layer?.masksToBounds = true
                installBackdrop(created)
                material = created
            }
            // 有自定义背景色时用更通透的 .underWindowBackground 叠加半透明着色层，避免自带白雾盖住毛玻璃感；
            // 跟随系统时使用原生 .popover 弹窗毛玻璃。
            material.material = tintColor == nil ? .popover : .underWindowBackground

            if let tintColor {
                let overlay: LookupTintOverlayView
                if let existing = tintOverlayView {
                    overlay = existing
                } else {
                    let created = LookupTintOverlayView(frame: bounds, cornerRadius: cornerRadius)
                    created.translatesAutoresizingMaskIntoConstraints = false
                    addSubview(created, positioned: .below, relativeTo: contentView)
                    pinToBounds(created)
                    tintOverlayView = created
                    overlay = created
                }
                overlay.tintColor = tintColor.withAlphaComponent(0.45)
            } else {
                tintOverlayView?.removeFromSuperview()
                tintOverlayView = nil
            }
        } else {
            tintOverlayView?.removeFromSuperview()
            tintOverlayView = nil
            let solid: LookupSolidBackdropView
            if let existing = backdropView as? LookupSolidBackdropView {
                solid = existing
            } else {
                backdropView?.removeFromSuperview()
                let created = LookupSolidBackdropView(frame: bounds, cornerRadius: cornerRadius)
                installBackdrop(created)
                solid = created
            }
            solid.customColor = tintColor
        }
    }

    private func installBackdrop(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view, positioned: .below, relativeTo: contentView)
        pinToBounds(view)
        backdropView = view
    }

    private func pinToBounds(_ view: NSView) {
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

/// 毛玻璃模式下叠加在 NSVisualEffectView 上方的半透明着色层与细边框。
private final class LookupTintOverlayView: NSView {
    private let cornerRadius: CGFloat
    var tintColor: NSColor? {
        didSet { needsDisplay = true }
    }

    override var wantsUpdateLayer: Bool { true }

    init(frame: NSRect, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = tintColor?.cgColor
            layer?.cornerRadius = cornerRadius
            layer?.masksToBounds = true
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 关闭毛玻璃效果时使用的不透明实色圆角容器，支持自定义色或跟随系统背景色。
private final class LookupSolidBackdropView: NSView {
    private let cornerRadius: CGFloat
    var customColor: NSColor? {
        didSet { needsDisplay = true }
    }

    override var wantsUpdateLayer: Bool { true }

    init(frame: NSRect, cornerRadius: CGFloat) {
        self.cornerRadius = cornerRadius
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (customColor ?? NSColor.windowBackgroundColor).cgColor
            layer?.cornerRadius = cornerRadius
            layer?.masksToBounds = true
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
