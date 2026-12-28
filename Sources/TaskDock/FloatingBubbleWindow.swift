import AppKit
import SwiftUI

extension View {
    func floatingBubbleWindow<Content: View>(isPresented: Binding<Bool>, anchorOffset: CGSize = .zero,
                                            anchorSize: CGSize? = nil, locksPositionWhileVisible: Bool = false,
                                            staticRootWhilePresented: Bool = false,
                                            estimatedContentSize: CGSize? = nil,
                                            @ViewBuilder content: @escaping () -> Content) -> some View {
        background(LeadingArrowPopoverAnchor(isPresented: isPresented, content: { AnyView(content()) },
            anchorOffset: anchorOffset, anchorSize: anchorSize,
            locksPositionWhileVisible: locksPositionWhileVisible,
            staticRootWhilePresented: staticRootWhilePresented,
            estimatedContentSize: estimatedContentSize))
    }
    func floatingBubbleContextMenu(actions: @autoclosure @escaping () -> [FavoriteShelfMenuAction],
                                   iconCenterX: CGFloat? = nil, onIconClick: (() -> Void)? = nil,
                                   anchorMetrics: (() -> (offset: CGSize, size: CGSize))? = nil,
                                   onVisibilityChange: @escaping (Bool) -> Void) -> some View {
        modifier(FloatingBubbleContextMenuModifier(actions: actions, iconCenterX: iconCenterX,
            onIconClick: onIconClick, anchorMetrics: anchorMetrics, onVisibilityChange: onVisibilityChange))
    }
}

/// Shared window rows for collapsed groups in both taskbar layouts.
struct FloatingBubbleWindowChoiceRow: View {
    let title: String
    let weChatBadge: WeChatWindowBadge?
    let isSettingsWindow: Bool
    var profileAvatar: BrowserProfileAvatar? = nil
    let isMinimized: Bool
    let isFocused: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    if let profileAvatar {
                        BrowserProfileAvatarBadge(avatar: profileAvatar, size: 16)
                            .equatable()
                    }
                    if let weChatBadge {
                        WeChatCornerBadge(kind: weChatBadge, size: 16)
                    }
                    TaskWindowTitle.title(title, settings: isSettingsWindow, size: NSFont.systemFontSize)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isMinimized { Image(systemName: "minus.circle") }
                    if isFocused { Image(systemName: "checkmark") }
                }
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .help(title)
            .accessibilityLabel("切换到窗口：\(title)")
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(isHovered ? Color.white : Color.secondary)
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
            }
            .help("关闭窗口")
            .accessibilityLabel("关闭窗口：\(title)")
        }
        .buttonStyle(.plain)
        .dockMenuFocusAppearance()
        .padding(.horizontal, 9)
        .foregroundStyle(isHovered ? Color.white : Color.primary)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(isHovered ? Color.accentColor : .clear))
        .contentShape(Rectangle())
        .background(TaskbarPointerHoverTracker { isHovered = $0 })
        .onHover { isHovered = $0 }
    }
}

private struct FloatingBubbleContextMenuModifier: ViewModifier {
    let actions: () -> [FavoriteShelfMenuAction]
    let iconCenterX: CGFloat?
    let onIconClick: (() -> Void)?
    let anchorMetrics: (() -> (offset: CGSize, size: CGSize))?
    let onVisibilityChange: (Bool) -> Void

    func body(content: Content) -> some View {
        content.overlay(FloatingBubbleContextAnchor(actions: actions, iconCenterX: iconCenterX,
            onClick: onIconClick, anchorMetrics: anchorMetrics, onVisibilityChange: onVisibilityChange))
    }
}

extension Notification.Name {
    static let taskDockConsumedLeftMouseUp = Notification.Name("taskDock.consumedLeftMouseUp")
}

private struct FloatingBubbleContextAnchor: NSViewRepresentable {
    let actions: () -> [FavoriteShelfMenuAction]
    let iconCenterX: CGFloat?
    let onClick: (() -> Void)?
    let anchorMetrics: (() -> (offset: CGSize, size: CGSize))?
    let onVisibilityChange: (Bool) -> Void
    func makeNSView(context: Context) -> ContextView { ContextView() }
    func updateNSView(_ view: ContextView, context: Context) {
        view.actions = actions
        view.iconCenterX = iconCenterX
        view.onVisibilityChange = onVisibilityChange
        view.onClick = onClick
        view.anchorMetrics = anchorMetrics
        view.updateClickMonitor()
    }
    static func dismantleNSView(_ view: ContextView, coordinator: ()) {
        view.stopClickMonitor()
        view.presenter.close()
    }

    final class ContextView: NSView {
        private final class WeakBox {
            weak var view: ContextView?
            init(_ view: ContextView) { self.view = view }
        }
        private static var monitoredViews: [ObjectIdentifier: WeakBox] = [:]
        private static var sharedClickMonitor: Any?
        private static weak var activeMenu: ContextView?
        let presenter = LeadingArrowPopoverAnchor.Coordinator()
        var actions: () -> [FavoriteShelfMenuAction] = { [] }
        var iconCenterX: CGFloat?
        var onVisibilityChange: ((Bool) -> Void)?
        var onClick: (() -> Void)?
        var anchorMetrics: (() -> (offset: CGSize, size: CGSize))?
        private var isRegisteredForClicks = false
        private var pressStart: CGPoint?
        private var holdTimer: Timer?
        // The press belongs to the menu through mouse-up, even if SwiftUI replaces its anchor.
        private static var menuOwnsPress = false

        deinit {
            stopClickMonitor()
            presenter.close()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateClickMonitor()
        }

        private static func installSharedMonitorIfNeeded() {
            guard sharedClickMonitor == nil, !monitoredViews.isEmpty else { return }
            sharedClickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { event in
                if event.type == .leftMouseDown {
                    menuOwnsPress = false
                } else if menuOwnsPress {
                    // Never start a reorder whose mouse-up would be swallowed by this menu.
                    if event.type == .leftMouseUp { menuOwnsPress = false }
                    return nil
                }
                var currentEvent: NSEvent? = event
                var deadKeys: [ObjectIdentifier] = []
                for (key, box) in monitoredViews {
                    guard let view = box.view else {
                        deadKeys.append(key)
                        continue
                    }
                    guard let activeEvent = currentEvent else { break }
                    currentEvent = view.trackClick(activeEvent)
                }
                for key in deadKeys { monitoredViews.removeValue(forKey: key) }
                if monitoredViews.isEmpty, let monitor = sharedClickMonitor {
                    NSEvent.removeMonitor(monitor)
                    sharedClickMonitor = nil
                }
                return currentEvent
            }
        }

        func updateClickMonitor() {
            guard window != nil, onClick != nil else { stopClickMonitor(); return }
            guard !isRegisteredForClicks else { return }
            isRegisteredForClicks = true
            Self.monitoredViews[ObjectIdentifier(self)] = WeakBox(self)
            Self.installSharedMonitorIfNeeded()
        }

        func stopClickMonitor() {
            if isRegisteredForClicks {
                isRegisteredForClicks = false
                Self.monitoredViews.removeValue(forKey: ObjectIdentifier(self))
                if Self.monitoredViews.isEmpty, let monitor = Self.sharedClickMonitor {
                    NSEvent.removeMonitor(monitor)
                    Self.sharedClickMonitor = nil
                }
            }
            cancelHold()
        }

        private func cancelHold() {
            holdTimer?.invalidate()
            holdTimer = nil
            pressStart = nil
        }

        private func trackClick(_ event: NSEvent) -> NSEvent? {
            guard let window, event.window === window, !isHiddenOrHasHiddenAncestor else {
                cancelHold()
                return event
            }
            switch event.type {
            case .leftMouseDown:
                cancelHold()
                guard !event.modifierFlags.contains(.control),
                      bounds.intersection(visibleRect).contains(convert(event.locationInWindow, from: nil)) else { return event }
                pressStart = event.locationInWindow
                let timer = Timer(timeInterval: FavoriteShelfInteractionMetrics.holdDuration, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let start = self.pressStart,
                              NSEvent.pressedMouseButtons & 1 != 0,
                              let window = self.window, !self.isHiddenOrHasHiddenAncestor else {
                            self?.cancelHold()
                            return
                        }
                        let pointInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
                        guard hypot(pointInWindow.x - start.x, pointInWindow.y - start.y) < FavoriteShelfInteractionMetrics.holdMovementTolerance,
                              self.bounds.intersection(self.visibleRect).contains(self.convert(pointInWindow, from: nil)) else {
                            self.cancelHold()
                            return
                        }
                        self.cancelHold()
                        guard !Self.menuOwnsPress else { return }
                        Self.menuOwnsPress = true
                        NotificationCenter.default.post(name: .taskDockConsumedLeftMouseUp, object: nil)
                        self.showMenu()
                    }
                }
                holdTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            case .leftMouseDragged, .leftMouseUp:
                guard let start = pressStart else { break }
                let delta = CGPoint(x: event.locationInWindow.x - start.x, y: event.locationInWindow.y - start.y)
                let distance = hypot(delta.x, delta.y)
                if distance >= FavoriteShelfInteractionMetrics.holdMovementTolerance {
                    holdTimer?.invalidate()
                    holdTimer = nil
                }
                if distance >= FavoriteShelfInteractionMetrics.dragDistance {
                    cancelHold()
                } else if event.type == .leftMouseUp {
                    cancelHold()
                    NotificationCenter.default.post(name: .taskDockConsumedLeftMouseUp, object: nil)
                    let open = onClick
                    DispatchQueue.main.async { open?() }
                    return nil
                }
            default:
                break
            }
            return event
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return nil }
            return super.hitTest(point)
        }
        override func mouseDown(with event: NSEvent) { rightMouseDown(with: event) }
        override func rightMouseDown(with event: NSEvent) { showMenu() }

        func showMenu() {
            let actions = actions()
            guard !actions.isEmpty else { return }
            if Self.activeMenu !== self {
                Self.activeMenu?.cancelHold()
                Self.activeMenu?.presenter.close()
            }
            Self.activeMenu = self
            presenter.close()
            presenter.dismiss = { [weak self] in self?.presenter.close() }
            presenter.didClose = { [weak self] in
                if Self.activeMenu === self { Self.activeMenu = nil }
                self?.onVisibilityChange?(false)
            }
            let metrics = anchorMetrics?()
            presenter.shouldShow = true
            presenter.show(AnyView(DockNativeMenuListView(actions: actions) { [weak self] action in
                self?.presenter.close()
                action()
            }), relativeTo: self, iconCenterX: iconCenterX,
                anchorOffset: metrics?.offset ?? .zero,
                anchorSize: metrics?.size,
                minWidth: 168)
            onVisibilityChange?(true)
        }
    }
}

private struct LeadingArrowPopoverAnchor: NSViewRepresentable {
    @Binding var isPresented: Bool
    let content: () -> AnyView
    let anchorOffset: CGSize
    let anchorSize: CGSize?
    let locksPositionWhileVisible: Bool
    var staticRootWhilePresented = false
    var estimatedContentSize: CGSize? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSView { AnchorView(frame: .zero) }
    func updateNSView(_ view: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.dismiss = { isPresented = false }
        coordinator.shouldShow = isPresented
        if isPresented {
            if staticRootWhilePresented, coordinator.isShowingPanel {
                return
            }
            let makeContent = content
            let estimated = estimatedContentSize
            DispatchQueue.main.async { [weak view, weak coordinator] in
                guard let view, let coordinator, coordinator.shouldShow, view.window != nil else { return }
                if staticRootWhilePresented, coordinator.isShowingPanel {
                    return
                }
                coordinator.show(makeContent(), relativeTo: view, anchorOffset: anchorOffset, anchorSize: anchorSize,
                    locksPositionWhileVisible: locksPositionWhileVisible, estimatedContentSize: estimated)
            }
        } else { coordinator.close() }
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.close() }

    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    final class Coordinator {
        var dismiss: (() -> Void)?
        var shouldShow = false
        var didClose: (() -> Void)?
        var isShowingPanel: Bool { panel != nil }
        private var panel: ArrowPanel?
        private var localMonitor: Any?
        private var globalMonitor: Any?
        private var anchorHitRect = CGRect.zero
        private var panelArrowX: CGFloat?
        private var lockedTargetX: CGFloat?
        private var lockedAnchorMaxY: CGFloat?
        private var lockedWindowOrigin: CGPoint?
        private var lastVisibleFrame: CGRect = .zero
        private var lastMinWidth: CGFloat = 260
        private var cachedContentSize: CGSize?
        private var measurementController: NSHostingController<AnyView>?
        private var parentMoveObserver: NSObjectProtocol?

        private func wrappedSurface(arrowX: CGFloat, content: AnyView) -> AnyView {
            AnyView(
                FloatingBubbleSurface(arrowX: arrowX) { [weak self] in
                    content.background(
                        BubbleContentSizeTracker { size in
                            self?.resizeToFitContent(size)
                        }
                    )
                }
            )
        }

        private func resizeToFitContent(_ contentSize: CGSize) {
            guard shouldShow,
                  contentSize.width > 1, contentSize.height > 1 else { return }
            cachedContentSize = contentSize
            guard let existing = panel,
                  let container = existing.contentView as? FloatingBubbleFramedContentView,
                  let lockedTargetX,
                  let lockedAnchorMaxY else { return }
            let visible = lastVisibleFrame.isEmpty
                ? ((existing.screen ?? NSScreen.main)?.visibleFrame ?? existing.frame.insetBy(dx: -500, dy: -500))
                : lastVisibleFrame
            let pad = FloatingBubbleFramedContentView.shadowOutset
            let width = max(lastMinWidth, min(contentSize.width, visible.width - 16))
            let height = min(contentSize.height + 10, visible.height - 16)
            let x = min(max(lockedTargetX - 30, visible.minX + 8), visible.maxX - width - 8)
            let y = min(lockedAnchorMaxY + 14, visible.maxY - height - 8)
            let nextArrowX = min(max(lockedTargetX - x, 18), width - 18)
            let logicalFrame = NSRect(x: x, y: y, width: width, height: height)
            let targetFrame = logicalFrame.insetBy(dx: -pad, dy: -pad)
            let currentFrame = existing.frame
            let frameChanged = abs(currentFrame.minX - targetFrame.minX) >= 0.5
                || abs(currentFrame.minY - targetFrame.minY) >= 0.5
                || abs(currentFrame.width - targetFrame.width) >= 0.5
                || abs(currentFrame.height - targetFrame.height) >= 0.5
            guard frameChanged else { return }
            panelArrowX = nextArrowX
            lockedWindowOrigin = targetFrame.origin
            existing.setFrame(targetFrame, display: false)
            container.resizeBubble(
                bubbleSize: logicalFrame.size,
                arrowX: nextArrowX,
                showsArrow: true,
                appearance: existing.effectiveAppearance
            )
            existing.displayIfNeeded()
        }

        private func measureContent(_ content: AnyView, maxSize: CGSize) -> CGSize {
            if let controller = measurementController {
                controller.rootView = content
                return controller.sizeThatFits(in: maxSize)
            }
            let controller = NSHostingController(rootView: content)
            measurementController = controller
            return controller.sizeThatFits(in: maxSize)
        }

        func show(_ content: AnyView, relativeTo anchor: NSView, iconCenterX: CGFloat? = nil,
                  anchorOffset: CGSize = .zero, anchorSize: CGSize? = nil, locksPositionWhileVisible: Bool = false,
                  minWidth: CGFloat = 260, estimatedContentSize: CGSize? = nil) {
            guard let parent = anchor.window, parent.isVisible, !parent.isMiniaturized,
                  !anchor.isHiddenOrHasHiddenAncestor else { close(); return }
            let restingRect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            let size = anchorSize ?? restingRect.size
            let rect = CGRect(x: restingRect.midX + anchorOffset.width - size.width / 2,
                y: restingRect.midY + anchorOffset.height - size.height / 2,
                width: size.width, height: size.height)
            let visible = (parent.screen ?? NSScreen.main)?.visibleFrame ?? rect.insetBy(dx: -500, dy: -500)
            lastVisibleFrame = visible
            lastMinWidth = minWidth
            let maxFitSize = CGSize(width: max(minWidth, visible.width - 16), height: max(200, visible.height - 16))
            let pad = FloatingBubbleFramedContentView.shadowOutset
            if locksPositionWhileVisible,
               let currentArrowX = panelArrowX,
               lockedTargetX != nil,
               lockedAnchorMaxY != nil,
               let existing = panel,
               let container = existing.contentView as? FloatingBubbleFramedContentView {
                // BubbleContentSizeTracker inside wrappedSurface already resizes the panel
                // whenever content dimensions actually change; avoid offscreen double-layout.
                container.hostingView.rootView = wrappedSurface(arrowX: currentArrowX, content: content)
                existing.displayIfNeeded()
                return
            }
            anchorHitRect = rect
            let targetX = iconCenterX.map { offset in
                parent.convertPoint(toScreen: anchor.convert(NSPoint(
                    x: anchor.bounds.minX + min(max(offset, 0), anchor.bounds.width),
                    y: anchor.bounds.midY), to: nil)).x
            } ?? rect.midX
            let initialEstimate = estimatedContentSize.flatMap { _ in cachedContentSize ?? estimatedContentSize }
            let fittingSize = initialEstimate ?? measureContent(content, maxSize: maxFitSize)
            let width = max(minWidth, min(fittingSize.width, visible.width - 16))
            let height = fittingSize.height + 10
            let x = min(max(targetX - 30, visible.minX + 8), visible.maxX - width - 8)
            let arrowX = min(max(targetX - x, 18), width - 18)
            panelArrowX = arrowX
            lockedTargetX = targetX
            lockedAnchorMaxY = rect.maxY
            let y = min(rect.maxY + 14, visible.maxY - height - 8)
            let logicalFrame = NSRect(x: x, y: y, width: width, height: height)
            let panelFrame = logicalFrame.insetBy(dx: -pad, dy: -pad)
            lockedWindowOrigin = panelFrame.origin
            let root = wrappedSurface(arrowX: arrowX, content: content)
            if let existing = panel, let container = existing.contentView as? FloatingBubbleFramedContentView {
                existing.appearance = NSApp.effectiveAppearance
                existing.setFrame(panelFrame, display: false)
                container.update(
                    rootView: root,
                    bubbleSize: logicalFrame.size,
                    arrowX: arrowX,
                    showsArrow: true,
                    appearance: existing.effectiveAppearance
                )
                existing.displayIfNeeded()
                return
            }
            let window = ArrowPanel(contentRect: panelFrame,
                                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.appearance = NSApp.effectiveAppearance
            window.hasShadow = false
            window.level = .popUpMenu
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.dismiss = { [weak self] in self?.dismiss?() }
            let container = FloatingBubbleFramedContentView(
                rootView: root,
                bubbleSize: logicalFrame.size,
                arrowX: arrowX,
                showsArrow: true,
                appearance: window.effectiveAppearance
            )
            window.contentView = container
            panel = window
            parent.addChildWindow(window, ordered: .above)
            if locksPositionWhileVisible {
                parentMoveObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didMoveNotification, object: parent, queue: .main
                ) { [weak self, weak window] _ in
                    // AppKit moves child windows along with the taskbar panel.
                    guard let self, let origin = self.lockedWindowOrigin, let window else { return }
                    if window.frame.origin != origin { window.setFrameOrigin(origin) }
                }
            }
            window.makeKeyAndOrderFront(nil)
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self else { return event }
                if event.type == .keyDown, event.keyCode == 53 {
                    if let editor = self.panel?.firstResponder as? NSTextView,
                       editor.delegate is ApplicationSearchField { return event }
                    self.dismiss?()
                    return nil
                }
                if event.type != .keyDown {
                    let loc = NSEvent.mouseLocation
                    let insidePanel = self.panel.map {
                        FloatingBubbleFramedContentView.bubbleScreenFrame(for: $0).contains(loc)
                    } ?? false
                    let insideSubmenu = NSApp.windows.contains {
                        $0 is DockSubmenuPanel && $0.isVisible
                            && FloatingBubbleFramedContentView.bubbleScreenFrame(for: $0).contains(loc)
                    }
                    if !insidePanel && !insideSubmenu && !self.anchorHitRect.contains(loc) {
                        self.dismiss?()
                    }
                }
                return event
            }
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                let loc = NSEvent.mouseLocation
                let overSubmenu = NSApp.windows.contains {
                    $0 is DockSubmenuPanel && $0.isVisible
                        && FloatingBubbleFramedContentView.bubbleScreenFrame(for: $0).contains(loc)
                }
                if !overSubmenu { self?.dismiss?() }
            }
        }
        func close() {
            let wasOpen = panel != nil
            shouldShow = false
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            localMonitor = nil; globalMonitor = nil
            if let parentMoveObserver { NotificationCenter.default.removeObserver(parentMoveObserver) }
            parentMoveObserver = nil
            if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil); panel.close() }
            panel = nil
            panelArrowX = nil
            lockedTargetX = nil
            lockedAnchorMaxY = nil
            lockedWindowOrigin = nil
            measurementController = nil
            if wasOpen { didClose?() }
        }
        deinit { close() }
    }
}

private final class ArrowPanel: NSPanel {
    var dismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { dismiss?() }
}

private struct BubbleContentSizeTracker: View {
    let onSizeChange: (CGSize) -> Void

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .onAppear {
                    let size = proxy.size
                    DispatchQueue.main.async { onSizeChange(size) }
                }
                .onChange(of: proxy.size) { newSize in
                    DispatchQueue.main.async { onSizeChange(newSize) }
                }
        }
        .allowsHitTesting(false)
    }
}

/// Same-window container that surrounds `NSHostingView` with a transparent `shadowOutset`
/// margin and draws a multi-layer exterior shadow in the same `NSPanel`.
/// Keeping the shadow inside the same window prevents `NSVisualEffectView(.behindWindow)`
/// from blurring its own drop shadow inward into the white frosted glass.
final class FloatingBubbleFramedContentView: NSView {
    static let shadowOutset: CGFloat = 34

    static func bubbleScreenFrame(for window: NSWindow) -> CGRect {
        if window.contentView is FloatingBubbleFramedContentView {
            return window.frame.insetBy(dx: shadowOutset, dy: shadowOutset)
        }
        return window.frame
    }

    private let shadowView = ShadowCanvasView()
    let hostingView: NSHostingView<AnyView>

    init(
        rootView: AnyView,
        bubbleSize: CGSize,
        arrowX: CGFloat,
        showsArrow: Bool,
        appearance: NSAppearance
    ) {
        let pad = Self.shadowOutset
        let totalSize = CGSize(width: bubbleSize.width + pad * 2, height: bubbleSize.height + pad * 2)
        hostingView = NSHostingView(rootView: rootView)
        if #available(macOS 13.0, *) {
            hostingView.sizingOptions = []
        }
        super.init(frame: NSRect(origin: .zero, size: totalSize))
        shadowView.frame = NSRect(origin: .zero, size: totalSize)
        shadowView.autoresizingMask = [.width, .height]
        hostingView.frame = NSRect(x: pad, y: pad, width: bubbleSize.width, height: bubbleSize.height)
        // Place shadowView above hostingView (its interior is 100% cleared and hitTest returns nil)
        // so hostingView's NSVisualEffectView(.behindWindow) never blurs shadowView inward.
        addSubview(hostingView)
        addSubview(shadowView)
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        shadowView.configure(arrowX: arrowX, showsArrow: showsArrow, isDark: isDark)
    }

    required init?(coder: NSCoder) { nil }

    func update(
        rootView: AnyView,
        bubbleSize: CGSize,
        arrowX: CGFloat,
        showsArrow: Bool,
        appearance: NSAppearance
    ) {
        hostingView.rootView = rootView
        resizeBubble(bubbleSize: bubbleSize, arrowX: arrowX, showsArrow: showsArrow, appearance: appearance)
    }

    func resizeBubble(
        bubbleSize: CGSize,
        arrowX: CGFloat,
        showsArrow: Bool,
        appearance: NSAppearance
    ) {
        let pad = Self.shadowOutset
        let totalSize = CGSize(width: bubbleSize.width + pad * 2, height: bubbleSize.height + pad * 2)
        if frame.size != totalSize {
            frame = NSRect(origin: .zero, size: totalSize)
        }
        shadowView.frame = NSRect(origin: .zero, size: totalSize)
        hostingView.frame = NSRect(x: pad, y: pad, width: bubbleSize.width, height: bubbleSize.height)
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        shadowView.configure(arrowX: arrowX, showsArrow: showsArrow, isDark: isDark)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let pad = Self.shadowOutset
        guard bounds.insetBy(dx: pad, dy: pad).contains(point) else { return nil }
        return super.hitTest(point)
    }

    private final class ShadowCanvasView: NSView {
        private var arrowX: CGFloat = 30
        private var showsArrow: Bool = true
        private var isDark: Bool = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(arrowX: CGFloat, showsArrow: Bool, isDark: Bool) {
            self.arrowX = arrowX
            self.showsArrow = showsArrow
            self.isDark = isDark
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            let pad = FloatingBubbleFramedContentView.shadowOutset
            guard bounds.width > pad * 2 + 10,
                  bounds.height > pad * 2 + 10,
                  let ctx = NSGraphicsContext.current?.cgContext else { return }

            let bubbleRect = bounds.insetBy(dx: pad, dy: pad)
            let localPath = FloatingBubbleShape(arrowX: arrowX, isSmall: false, showsArrow: showsArrow)
                .path(in: CGRect(origin: .zero, size: bubbleRect.size)).cgPath
            var translate = CGAffineTransform(translationX: bubbleRect.minX, y: bubbleRect.minY)
            guard let bubblePath = localPath.copy(using: &translate) else { return }

            ctx.saveGState()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)

            // 1. Wide native ambient elevation shadow
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: isDark ? -9 : -8),
                blur: isDark ? 26 : 24,
                color: NSColor(calibratedWhite: 0, alpha: isDark ? 0.56 : 0.38).cgColor
            )
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(bubblePath)
            ctx.fillPath()
            ctx.restoreGState()

            // 2. Mid-field depth shadow for unmistakable stacked submenu separation
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -2.5),
                blur: isDark ? 9 : 8,
                color: NSColor(calibratedWhite: 0, alpha: isDark ? 0.36 : 0.24).cgColor
            )
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(bubblePath)
            ctx.fillPath()
            ctx.restoreGState()

            // 3. Tight contact rim shadow around perimeter
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -0.5),
                blur: isDark ? 2.5 : 2.0,
                color: NSColor(calibratedWhite: 0, alpha: isDark ? 0.42 : 0.24).cgColor
            )
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(bubblePath)
            ctx.fillPath()
            ctx.restoreGState()

            // 4. Clear interior AND anti-aliased 1pt perimeter fringe completely
            //    so no dark Porter-Duff edge halo remains along corners or arrow curves.
            ctx.setBlendMode(.clear)
            ctx.addPath(bubblePath)
            ctx.fillPath()
            ctx.setLineWidth(1.0)
            ctx.addPath(bubblePath)
            ctx.strokePath()

            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }
}

struct FloatingBubbleSurface<Content: View>: View {
    let arrowX: CGFloat
    var isSmall = false
    var showsArrow = true
    @ViewBuilder let content: () -> Content
    @AppStorage(DeveloperDebugSettings.bubbleTransparencyKey) private var transparency = 0.0
    @AppStorage(DeveloperDebugSettings.largeBubbleGlassStrengthKey) private var largeBubbleGlassStrength = 1.0
    @Environment(\.colorScheme) private var colorScheme
    private var strengthFactor: Double {
        let adjustment = transparency.isFinite ? min(0.9, max(0, transparency)) : 0
        return 1 - adjustment / 0.9
    }
    private var tintOpacity: Double {
        let baseOpacity = colorScheme == .light ? (isSmall ? 0.24 : 0.18) : (isSmall ? 0.28 : 0.12)
        return baseOpacity * strengthFactor
    }
    private var luminanceLift: Double {
        colorScheme == .light ? (isSmall ? 0.20 : 0.23) * strengthFactor : 0
    }
    private var glassOpacity: Double {
        guard !isSmall else { return 1 }
        let strength = largeBubbleGlassStrength.isFinite ? min(1, max(0, largeBubbleGlassStrength)) : 1
        return 0.8 + 0.2 * strength
    }
    var body: some View {
        let shape = FloatingBubbleShape(arrowX: arrowX, isSmall: isSmall, showsArrow: showsArrow)
        content()
            .frame(maxWidth: isSmall ? nil : .infinity, alignment: .leading)
            .padding(.bottom, showsArrow ? (isSmall ? SmallBubbleMetrics.tailHeight : 10) : 0)
            .background {
                FrostedBubbleBackground(
                    arrowX: arrowX,
                    isSmall: isSmall,
                    showsArrow: showsArrow,
                    glassOpacity: glassOpacity
                )
                .overlay {
                    if luminanceLift > 0.001 {
                        PlusLighterBubbleOverlay(
                            arrowX: arrowX,
                            isSmall: isSmall,
                            showsArrow: showsArrow,
                            amount: luminanceLift
                        )
                    }
                }
                .overlay {
                    shape.fill((colorScheme == .light ? Color.white : Color(nsColor: .windowBackgroundColor))
                        .opacity(tintOpacity))
                }
            }
            .overlay {
                shape
                    .stroke(Color.white.opacity(colorScheme == .light ? 0.82 : 0.18), lineWidth: 1.1)
                    .clipShape(shape)
            }
            .overlay(
                shape.stroke(
                    Color.black.opacity(colorScheme == .light ? (isSmall ? 0.22 : 0.14) : 0.38),
                    lineWidth: (colorScheme == .light && isSmall) ? 0.75 : 0.5
                )
            )
    }
}

struct FloatingBubbleSearchBar: View {
    let placeholder: String
    @Binding var query: String
    let focusRequest: UUID?
    var fontSize: CGFloat = 13.5
    var height: CGFloat = 32

    @FocusState private var isFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: fontSize - 0.5, weight: .medium))
                .foregroundStyle(Color.primary.opacity(colorScheme == .light ? 0.52 : 0.58))

            searchInput

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: fontSize - 1.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .dockMenuFocusAppearance()
                .accessibilityLabel("清除搜索")
            }
        }
        .font(.system(size: fontSize))
        .padding(.horizontal, 9)
        .frame(height: height)
        .background(
            shape.fill(
                colorScheme == .light
                    ? Color.black.opacity(0.05)
                    : Color.white.opacity(isFocused ? 0.10 : 0.08)
            )
        )
        .overlay(
            shape.strokeBorder(
                colorScheme == .light
                    ? Color.black.opacity(isFocused ? 0.22 : 0.16)
                    : Color.white.opacity(isFocused ? 0.24 : 0.16),
                lineWidth: 1
            )
        )
        .contentShape(shape)
        .onTapGesture {
            isFocused = true
        }
    }

    @ViewBuilder
    private var searchInput: some View {
        if #available(macOS 13, *) {
            baseField.defaultFocus($isFocused, focusRequest != nil)
        } else {
            baseField
        }
    }

    private var baseField: some View {
        TextField("", text: $query)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .dockMenuFocusAppearance()
            .accessibilityLabel(placeholder)
            .overlay(alignment: .leading) {
                if query.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(Color.primary.opacity(colorScheme == .light ? 0.46 : 0.50))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                }
            }
            .task(id: focusRequest) {
                guard focusRequest != nil else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                isFocused = true
            }
    }
}

private struct FloatingBubbleControlWellModifier: ViewModifier {
    var cornerRadius: CGFloat = 8
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                shape.fill(
                    colorScheme == .light
                        ? Color.black.opacity(0.055)
                        : Color.white.opacity(0.08)
                )
            )
            .overlay(
                shape.strokeBorder(
                    colorScheme == .light
                        ? Color.black.opacity(0.12)
                        : Color.white.opacity(0.14),
                    lineWidth: 0.75
                )
            )
    }
}

extension View {
    func floatingBubbleControlWell(cornerRadius: CGFloat = 8) -> some View {
        modifier(FloatingBubbleControlWellModifier(cornerRadius: cornerRadius))
    }
}

/// Compact capsule hints share the glass material while keeping their own outline.
enum SmallBubbleMetrics {
    private static var cachedFontSize: CGFloat = value(DeveloperDebugSettings.smallBubbleFontSizeKey, fallback: 12, range: 9...20)
    private static var cachedIconGap: CGFloat = value(DeveloperDebugSettings.smallBubbleIconGapKey, fallback: 3, range: 0...30)
    private static var widthCache: [String: CGFloat] = [:]
    private static let observer: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main
    ) { _ in
        let nextFontSize = value(DeveloperDebugSettings.smallBubbleFontSizeKey, fallback: 12, range: 9...20)
        if nextFontSize != cachedFontSize {
            cachedFontSize = nextFontSize
            widthCache.removeAll(keepingCapacity: true)
        }
        cachedIconGap = value(DeveloperDebugSettings.smallBubbleIconGapKey, fallback: 3, range: 0...30)
    }

    static var fontSize: CGFloat { _ = observer; return cachedFontSize }
    static var iconGap: CGFloat { _ = observer; return cachedIconGap }
    static let textVerticalPadding: CGFloat = 12
    static let tailHeight: CGFloat = 6
    static let shadowOutset: CGFloat = 16
    static var height: CGFloat { fontSize + textVerticalPadding + tailHeight }
    static func width(for title: String, sizeScale: CGFloat) -> CGFloat {
        _ = observer
        let textWidth: CGFloat
        if let cached = widthCache[title] {
            textWidth = cached
        } else {
            let font = NSFont.systemFont(ofSize: cachedFontSize, weight: .regular)
            let measured = ceil((title as NSString).size(withAttributes: [.font: font]).width)
            if widthCache.count > 256 { widthCache.removeAll(keepingCapacity: true) }
            widthCache[title] = measured
            textWidth = measured
        }
        return min(280 * sizeScale, textWidth + 28)
    }

    static func placement(width: CGFloat, iconCenter: CGFloat,
                          horizontalBounds: ClosedRange<CGFloat>) -> (left: CGFloat, arrow: CGFloat) {
        let left = min(max(iconCenter - width / 2, horizontalBounds.lowerBound),
            max(horizontalBounds.lowerBound, horizontalBounds.upperBound - width))
        return (left, iconCenter - left)
    }

    private static func value(_ key: String, fallback: Double, range: ClosedRange<Double>) -> CGFloat {
        let number = (UserDefaults.standard.object(forKey: key) as? NSNumber)?.doubleValue ?? fallback
        return CGFloat(number.isFinite ? min(range.upperBound, max(range.lowerBound, number)) : fallback)
    }
}

final class FloatingBubbleHintView: NSView {
    private let hostingView: NSHostingView<AnyView>
    private let shadowView = SmallBubbleShadowView()
    private let contentOutset: CGFloat
    private var previous: (String, CGFloat, CGFloat, CGFloat)?
    private var appearanceObserver: NSObjectProtocol?
    private var currentWidth: CGFloat = 28
    private var currentHeight: CGFloat = SmallBubbleMetrics.height
    private var currentArrowX: CGFloat = 14

    init(title: String, width: CGFloat, fontSize: CGFloat, arrowX: CGFloat, contentOutset: CGFloat = 0) {
        self.contentOutset = contentOutset
        self.hostingView = NSHostingView(rootView: AnyView(EmptyView()))
        if #available(macOS 13.0, *) {
            hostingView.sizingOptions = []
        }
        let initialSize = CGSize(
            width: width + contentOutset * 2,
            height: SmallBubbleMetrics.height + contentOutset * 2
        )
        super.init(frame: NSRect(origin: .zero, size: initialSize))
        wantsLayer = true
        layer?.masksToBounds = false
        shadowView.wantsLayer = true
        shadowView.layer?.masksToBounds = false
        // Place shadowView above hostingView (interior cleared via .clear blendMode)
        // so NSHostingView neither clips the shadow nor blurs it via .behindWindow.
        addSubview(hostingView)
        addSubview(shadowView)
        followSystemAppearance()
        appearanceObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async { self?.followSystemAppearance() }
        }
        update(title: title, width: width, fontSize: fontSize, arrowX: arrowX)
    }

    @MainActor required dynamic init?(coder: NSCoder) { nil }

    deinit {
        if let appearanceObserver {
            DistributedNotificationCenter.default().removeObserver(appearanceObserver)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        syncFrames()
    }

    private func syncFrames() {
        let pad = SmallBubbleMetrics.shadowOutset
        let bubbleOrigin = CGPoint(x: contentOutset, y: contentOutset)
        let bubbleFrame = NSRect(origin: bubbleOrigin, size: CGSize(width: currentWidth, height: currentHeight))
        if hostingView.frame != bubbleFrame {
            hostingView.frame = bubbleFrame
        }
        let shadowFrame = bubbleFrame.insetBy(dx: -pad, dy: -pad)
        if shadowView.frame != shadowFrame {
            shadowView.frame = shadowFrame
        }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        shadowView.configure(
            bubbleSize: bubbleFrame.size,
            pad: pad,
            arrowX: currentArrowX,
            isDark: isDark
        )
    }

    private func followSystemAppearance() {
        let appAppearance = NSApp.effectiveAppearance
        appearance = appAppearance
        hostingView.appearance = appAppearance
        let isDark = appAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        shadowView.configure(
            bubbleSize: CGSize(width: currentWidth, height: currentHeight),
            pad: SmallBubbleMetrics.shadowOutset,
            arrowX: currentArrowX,
            isDark: isDark
        )
    }

    func update(title: String, width: CGFloat, fontSize: CGFloat, arrowX: CGFloat) {
        let snappedArrowX = (arrowX * 2).rounded() / 2
        let height = fontSize + SmallBubbleMetrics.textVerticalPadding + SmallBubbleMetrics.tailHeight
        currentWidth = width
        currentHeight = height
        currentArrowX = snappedArrowX
        followSystemAppearance()
        syncFrames()
        if let previous, previous.0 == title, previous.1 == width,
           previous.2 == fontSize, previous.3 == snappedArrowX { return }
        previous = (title, width, fontSize, snappedArrowX)
        hostingView.rootView = AnyView(FloatingBubbleSurface(arrowX: snappedArrowX, isSmall: true) {
            Text(title).font(.system(size: fontSize, weight: .regular))
                .foregroundStyle(Color.primary).lineLimit(1)
                .frame(width: width, height: fontSize + SmallBubbleMetrics.textVerticalPadding)
        })
    }

    private final class SmallBubbleShadowView: NSView {
        private var bubbleSize: CGSize = .zero
        private var pad: CGFloat = SmallBubbleMetrics.shadowOutset
        private var arrowX: CGFloat = 14
        private var isDark = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func configure(bubbleSize: CGSize, pad: CGFloat, arrowX: CGFloat, isDark: Bool) {
            guard self.bubbleSize != bubbleSize || self.pad != pad
                    || self.arrowX != arrowX || self.isDark != isDark else { return }
            self.bubbleSize = bubbleSize
            self.pad = pad
            self.arrowX = arrowX
            self.isDark = isDark
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard bubbleSize.width > 4, bubbleSize.height > 4,
                  let ctx = NSGraphicsContext.current?.cgContext else { return }
            let localPath = FloatingBubbleShape(arrowX: arrowX, isSmall: true, showsArrow: true)
                .path(in: CGRect(origin: .zero, size: bubbleSize)).cgPath
            var translate = CGAffineTransform(translationX: pad, y: pad)
            guard let bubblePath = localPath.copy(using: &translate) else { return }

            ctx.saveGState()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)

            // 1. Soft ambient elevation shadow
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -2.5),
                blur: isDark ? 12 : 10,
                color: NSColor(calibratedWhite: 0, alpha: isDark ? 0.44 : 0.20).cgColor
            )
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(bubblePath)
            ctx.fillPath()
            ctx.restoreGState()

            // 2. Crisp perimeter contact shadow
            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -0.6),
                blur: 2.2,
                color: NSColor(calibratedWhite: 0, alpha: isDark ? 0.36 : 0.16).cgColor
            )
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.addPath(bubblePath)
            ctx.fillPath()
            ctx.restoreGState()

            // 3. Punch out interior + 1pt perimeter so FrostedView never blurs the shadow
            //    and zero rectangular or anti-aliased fringe remains.
            ctx.setBlendMode(.clear)
            ctx.addPath(bubblePath)
            ctx.fillPath()
            ctx.setLineWidth(1.0)
            ctx.addPath(bubblePath)
            ctx.strokePath()

            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
    }
}

private struct PlusLighterBubbleOverlay: NSViewRepresentable {
    let arrowX: CGFloat
    var isSmall = false
    var showsArrow = true
    let amount: Double

    func makeNSView(context: Context) -> ShapeHostView {
        let view = ShapeHostView()
        view.configure(arrowX: arrowX, isSmall: isSmall, showsArrow: showsArrow, amount: amount)
        return view
    }

    func updateNSView(_ view: ShapeHostView, context: Context) {
        view.configure(arrowX: arrowX, isSmall: isSmall, showsArrow: showsArrow, amount: amount)
    }

    final class ShapeHostView: NSView {
        private var arrowX: CGFloat = 30
        private var isSmall = false
        private var showsArrow = true
        private let shapeLayer: CAShapeLayer = {
            let s = CAShapeLayer()
            s.compositingFilter = "plusL"
            s.fillColor = .clear
            return s
        }()

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.backgroundColor = .clear
            layer?.addSublayer(shapeLayer)
        }

        required init?(coder: NSCoder) { nil }

        func configure(arrowX: CGFloat, isSmall: Bool, showsArrow: Bool, amount: Double) {
            self.arrowX = arrowX
            self.isSmall = isSmall
            self.showsArrow = showsArrow
            let clamped = CGFloat(min(1, max(0, amount)))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shapeLayer.fillColor = NSColor(calibratedWhite: 1, alpha: clamped).cgColor
            CATransaction.commit()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shapeLayer.frame = bounds
            if bounds.width > 0, bounds.height > 10 {
                shapeLayer.path = FloatingBubbleShape(arrowX: arrowX, isSmall: isSmall, showsArrow: showsArrow)
                    .path(in: CGRect(origin: .zero, size: bounds.size)).cgPath
            } else {
                shapeLayer.path = nil
            }
            CATransaction.commit()
        }
    }
}

private struct FrostedBubbleBackground: NSViewRepresentable {
    let arrowX: CGFloat
    var isSmall = false
    var showsArrow = true
    var glassOpacity = 1.0
    func makeNSView(context: Context) -> FrostedView {
        let view = FrostedView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.isEmphasized = false
        view.alphaValue = glassOpacity
        view.arrowX = arrowX
        view.isSmall = isSmall
        view.showsArrow = showsArrow
        return view
    }
    func updateNSView(_ view: FrostedView, context: Context) {
        view.arrowX = arrowX
        view.isSmall = isSmall
        view.showsArrow = showsArrow
        view.material = .hudWindow
        view.alphaValue = glassOpacity
        view.needsLayout = true
    }
    final class FrostedView: NSVisualEffectView {
        var arrowX: CGFloat = 30
        var isSmall = false
        var showsArrow = true
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            guard bounds.width > 0, bounds.height > 10 else { return }
            let size = bounds.size
            let path = FloatingBubbleShape(arrowX: arrowX, isSmall: isSmall, showsArrow: showsArrow)
                .path(in: CGRect(origin: .zero, size: size)).cgPath
            maskImage = NSImage(size: size, flipped: true) { _ in
                guard let context = NSGraphicsContext.current?.cgContext else { return false }
                context.setFillColor(NSColor.black.cgColor)
                context.addPath(path)
                context.fillPath()
                return true
            }
        }
    }
}

private struct FloatingBubbleShape: Shape {
    let arrowX: CGFloat
    var isSmall = false
    var showsArrow = true
    func path(in rect: CGRect) -> Path {
        if !showsArrow {
            return Path(roundedRect: rect, cornerRadius: isSmall ? min(rect.height / 2, rect.width / 2) : 12)
        }
        let tail: CGFloat = isSmall ? SmallBubbleMetrics.tailHeight : 10
        let bottom = rect.maxY - tail
        let r: CGFloat = isSmall ? min(bottom / 2, rect.width / 2) : 12
        let scale: CGFloat = isSmall ? 0.6 : 1
        let a = arrowX
        var p = Path()
        p.move(to: CGPoint(x: r, y: 0))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: 0))
        p.addQuadCurve(to: CGPoint(x: rect.maxX, y: r), control: CGPoint(x: rect.maxX, y: 0))
        p.addLine(to: CGPoint(x: rect.maxX, y: bottom - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: bottom), control: CGPoint(x: rect.maxX, y: bottom))
        // Horizontal tangents at both shoulders and a rounded tip keep the
        // pointer continuous with the bottom edge instead of looking attached.
        let minimumShoulder: CGFloat = isSmall ? 6 : 12
        let shoulder = min(isSmall ? 11 : 18, max(minimumShoulder, a - r), max(minimumShoulder, rect.maxX - a - r))
        p.addLine(to: CGPoint(x: a + shoulder, y: bottom))
        p.addCurve(to: CGPoint(x: a + 7 * scale, y: bottom + 6 * scale),
                   control1: CGPoint(x: a + shoulder - 6 * scale, y: bottom),
                   control2: CGPoint(x: a + 11 * scale, y: bottom + 2 * scale))
        p.addCurve(to: CGPoint(x: a, y: rect.maxY),
                   control1: CGPoint(x: a + 3 * scale, y: rect.maxY),
                   control2: CGPoint(x: a + 2 * scale, y: rect.maxY))
        p.addCurve(to: CGPoint(x: a - 7 * scale, y: bottom + 6 * scale),
                   control1: CGPoint(x: a - 2 * scale, y: rect.maxY),
                   control2: CGPoint(x: a - 3 * scale, y: rect.maxY))
        p.addCurve(to: CGPoint(x: a - shoulder, y: bottom),
                   control1: CGPoint(x: a - 11 * scale, y: bottom + 2 * scale),
                   control2: CGPoint(x: a - shoulder + 6 * scale, y: bottom))
        p.addLine(to: CGPoint(x: r, y: bottom))
        p.addQuadCurve(to: CGPoint(x: 0, y: bottom - r), control: CGPoint(x: 0, y: bottom))
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addQuadCurve(to: CGPoint(x: r, y: 0), control: .zero)
        p.closeSubpath()
        return p
    }
}

/// Coordinates single-row hover state across list rows without mutating parent SwiftUI `@State`,
/// preventing full-popover `body` re-evaluations on every pointer move.
final class FloatingListHoverCoordinator {
    private var activeRowID: String?
    private var clearActiveRow: (() -> Void)?

    func setHovered(_ isHovered: Bool, id: String, clear: @escaping () -> Void) {
        if isHovered {
            if activeRowID != id {
                let previousClear = clearActiveRow
                activeRowID = id
                clearActiveRow = clear
                previousClear?()
            } else {
                clearActiveRow = clear
            }
        } else if activeRowID == id {
            activeRowID = nil
            clearActiveRow = nil
        }
    }

    func reset() {
        let previousClear = clearActiveRow
        activeRowID = nil
        clearActiveRow = nil
        previousClear?()
    }
}

/// Applies a pure CoreAnimation `CAGradientLayer` mask directly on `NSScrollView.layer`,
/// avoiding SwiftUI `.mask(...)` offscreen re-rasterization and `@State` updates during 120Hz scrolling.
struct ScrollViewBottomFadeAttachment: NSViewRepresentable {
    let itemCount: Int
    let isEnabled: Bool
    var fadeHeight: CGFloat = 50

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isEnabled = isEnabled
        view.fadeHeight = fadeHeight
        view.lastItemCount = itemCount
        return view
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        var changed = false
        if nsView.isEnabled != isEnabled {
            nsView.isEnabled = isEnabled
            changed = true
        }
        if abs(nsView.fadeHeight - fadeHeight) > 0.5 {
            nsView.fadeHeight = fadeHeight
            changed = true
        }
        if nsView.lastItemCount != itemCount {
            nsView.lastItemCount = itemCount
            changed = true
        }
        if changed {
            nsView.scheduleSync()
        }
    }

    static func dismantleNSView(_ nsView: ProbeView, coordinator: ()) {
        nsView.detach()
    }

    final class ProbeView: NSView {
        var isEnabled = true
        var fadeHeight: CGFloat = 50
        var lastItemCount: Int = -1

        private weak var trackedScrollView: NSScrollView?
        private weak var trackedDocView: NSView?
        private var observers: [NSObjectProtocol] = []
        private let gradientMask: CAGradientLayer = {
            let layer = CAGradientLayer()
            layer.startPoint = CGPoint(x: 0.5, y: 0.0)
            layer.endPoint = CGPoint(x: 0.5, y: 1.0)
            return layer
        }()
        private var appliedStrength: CGFloat = -1
        private var appliedSize: CGSize = .zero
        private var pendingAsync = false

        deinit {
            detach()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                detach()
            } else {
                scheduleSync()
            }
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            if window != nil {
                scheduleSync()
            }
        }

        func scheduleSync() {
            guard !pendingAsync else { return }
            pendingAsync = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingAsync = false
                self.syncMask()
            }
        }

        private func attachIfNeeded() {
            guard let scrollView = enclosingScrollView else { return }
            let docView = scrollView.documentView
            guard scrollView !== trackedScrollView || docView !== trackedDocView else { return }
            removeObservers()
            trackedScrollView = scrollView
            trackedDocView = docView
            scrollView.wantsLayer = true

            let clipView = scrollView.contentView
            clipView.postsBoundsChangedNotifications = true
            scrollView.postsFrameChangedNotifications = true
            docView?.postsFrameChangedNotifications = true

            let nc = NotificationCenter.default
            observers.append(
                nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                    self?.syncMask()
                }
            )
            observers.append(
                nc.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView, queue: .main) { [weak self] _ in
                    self?.syncMask()
                }
            )
            if let docView {
                observers.append(
                    nc.addObserver(forName: NSView.frameDidChangeNotification, object: docView, queue: .main) { [weak self] _ in
                        self?.syncMask()
                    }
                )
            }
        }

        private func removeObservers() {
            let nc = NotificationCenter.default
            for token in observers {
                nc.removeObserver(token)
            }
            observers.removeAll()
        }

        func detach() {
            removeObservers()
            if let scrollView = trackedScrollView, scrollView.layer?.mask === gradientMask {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                scrollView.layer?.mask = nil
                CATransaction.commit()
            }
            trackedScrollView = nil
            trackedDocView = nil
            appliedStrength = -1
            appliedSize = .zero
        }

        private func syncMask() {
            attachIfNeeded()
            guard let scrollView = trackedScrollView,
                  let scrollLayer = scrollView.layer else { return }

            guard isEnabled, let docView = scrollView.documentView else {
                if scrollLayer.mask != nil {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    scrollLayer.mask = nil
                    CATransaction.commit()
                }
                appliedStrength = 0
                return
            }

            let bounds = scrollView.bounds
            guard bounds.height > 1, bounds.width > 1 else { return }

            let visibleRect = scrollView.contentView.documentVisibleRect
            let docHeight = docView.frame.height
            let remainingBottom: CGFloat = docView.isFlipped
                ? max(0, docHeight - visibleRect.maxY)
                : max(0, visibleRect.minY)

            let strength: CGFloat
            if remainingBottom <= 2.0 {
                strength = 0
            } else if remainingBottom >= 34.0 {
                strength = 1
            } else {
                strength = ((remainingBottom / 34.0) * 8.0).rounded() / 8.0
            }

            // Fast path: 95%+ of scroll events stay at strength == 1 with unchanged bounds,
            // so return immediately without touching CoreAnimation at all.
            if strength == appliedStrength && bounds.size == appliedSize {
                if (strength <= 0 && scrollLayer.mask == nil) || (strength > 0 && scrollLayer.mask === gradientMask) {
                    return
                }
            }

            appliedStrength = strength
            appliedSize = bounds.size

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if strength <= 0.001 {
                if scrollLayer.mask != nil {
                    scrollLayer.mask = nil
                }
            } else {
                gradientMask.frame = bounds
                let h = bounds.height
                let fadeStart = max(0, min(0.95, (h - fadeHeight) / h))
                let span = 1.0 - fadeStart
                gradientMask.locations = [
                    0.0,
                    NSNumber(value: Double(fadeStart)),
                    NSNumber(value: Double(fadeStart + span * 0.34)),
                    NSNumber(value: Double(fadeStart + span * 0.70)),
                    1.0
                ]
                gradientMask.colors = [
                    NSColor.black.cgColor,
                    NSColor.black.cgColor,
                    NSColor(calibratedWhite: 0, alpha: 1.0 - 0.28 * strength).cgColor,
                    NSColor(calibratedWhite: 0, alpha: 1.0 - 0.72 * strength).cgColor,
                    NSColor(calibratedWhite: 0, alpha: 1.0 - 1.00 * strength).cgColor
                ]
                if scrollLayer.mask !== gradientMask {
                    scrollLayer.mask = gradientMask
                }
            }
            CATransaction.commit()
        }
    }
}

// The field editor owns marked text, candidate navigation and the placeholder.
final class ApplicationSearchField: NSTextField {}

struct ApplicationSearchInput: NSViewRepresentable {
    @Binding var query: String
    let focusRequest: UUID?
    let move: (Int) -> Void
    let submit: () -> Void
    let dismiss: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> ApplicationSearchField {
        let field = ApplicationSearchField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.font = .systemFont(ofSize: 13.5)
        field.placeholderString = "搜索所有应用程序"
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: ApplicationSearchField, context: Context) {
        let delegate = context.coordinator
        delegate.input = self
        if (field.currentEditor() as? NSTextView)?.hasMarkedText() != true && field.stringValue != query {
            field.stringValue = query
        }
        if let request = focusRequest, request != delegate.request {
            delegate.request = request
            DispatchQueue.main.async { [weak field] in field?.window?.makeFirstResponder(field) }
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var input: ApplicationSearchInput
        var request: UUID?
        init(_ input: ApplicationSearchInput) { self.input = input }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            input.query = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveDown(_:)): input.move(1)
            case #selector(NSResponder.moveUp(_:)): input.move(-1)
            case #selector(NSResponder.insertNewline(_:)): input.submit()
            case #selector(NSResponder.cancelOperation(_:)):
                if textView.string.isEmpty { input.dismiss() }
                else { textView.string = ""; control.stringValue = ""; input.query = "" }
            default: return false
            }
            return true
        }
    }
}
