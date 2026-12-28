import AppKit
import SwiftUI

struct FavoriteShelfMenuAction {
    let title: String?
    let isEnabled: Bool
    let perform: (() -> Void)?
    let symbol: String?
    let children: [FavoriteShelfMenuAction]?
    let quickActions: [FavoriteShelfMenuAction]
    let isSectionHeader: Bool

    init(
        title: String?,
        isEnabled: Bool = true,
        symbol: String? = nil,
        children: [FavoriteShelfMenuAction]? = nil,
        quickActions: [FavoriteShelfMenuAction] = [],
        isSectionHeader: Bool = false,
        perform: (() -> Void)?
    ) {
        self.title = title
        self.isEnabled = isEnabled
        self.perform = perform
        self.symbol = symbol
        self.children = children
        self.quickActions = quickActions
        self.isSectionHeader = isSectionHeader
    }

    static let separator = FavoriteShelfMenuAction(title: nil, perform: nil)

    static func submenu(title: String, children: [FavoriteShelfMenuAction]) -> FavoriteShelfMenuAction {
        FavoriteShelfMenuAction(title: title, children: children, perform: nil)
    }

    static func sectionHeader(_ title: String) -> FavoriteShelfMenuAction {
        FavoriteShelfMenuAction(title: title, isEnabled: false, isSectionHeader: true, perform: nil)
    }
}

/// Owns the mouse capture so dragging continues above and outside the panel.
struct FavoriteShelfInteractionView: NSViewRepresentable {
    var passthroughRange: Range<CGFloat>? = nil
    let shelfInset: CGFloat
    let shelfWidth: CGFloat
    let shelfHeight: CGFloat
    let previewSize: CGFloat
    var virtualExitWidth: CGFloat = 0
    var virtualExitFalloff: CGFloat = 2.0
    var virtualEnterWidth: CGFloat = 0
    var virtualEnterFalloff: CGFloat = 2.0
    var isExternallyPaused: Bool = false
    var onTaskEdgeSettle: (() -> Void)? = nil
    let onLocationChange: (CGPoint?, CGFloat) -> Void
    let itemAt: (CGPoint) -> String?
    let iconCenterForItem: (String) -> CGPoint?
    let iconTopForItem: (String) -> CGPoint?
    let iconForItem: (String) -> NSImage?
    let canDragItem: (String) -> Bool
    let onClick: (String) -> Void
    let onContextMenu: (String) -> [FavoriteShelfMenuAction]
    let onContextMenuVisibilityChange: (String?) -> Void
    let onDragUpdate: (String, CGSize, Bool, CGFloat) -> Void
    let onDragEnd: (Bool) -> Void
    let onRemove: (String) -> Void
    let onDropPreview: ([URL], CGFloat) -> Bool
    let onDropURLs: ([URL], CGFloat) -> Bool
    let onExternalDragChanged: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        configure(view)
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) { configure(view) }

    private func configure(_ view: TrackingView) {
        view.passthroughRange = passthroughRange
        view.shelfInset = shelfInset
        view.shelfWidth = shelfWidth
        view.shelfHeight = shelfHeight
        view.previewSize = previewSize
        view.virtualExitWidth = virtualExitWidth
        view.virtualExitFalloff = virtualExitFalloff
        view.virtualEnterWidth = virtualEnterWidth
        view.virtualEnterFalloff = virtualEnterFalloff
        if view.isExternallyPaused != isExternallyPaused {
            view.isExternallyPaused = isExternallyPaused
            if !isExternallyPaused {
                view.resetExternalPauseState()
            }
        }
        view.onTaskEdgeSettle = onTaskEdgeSettle
        view.onLocationChange = onLocationChange
        view.itemAt = itemAt
        view.iconCenterForItem = iconCenterForItem
        view.iconTopForItem = iconTopForItem
        view.iconForItem = iconForItem
        view.canDragItem = canDragItem
        view.onClick = onClick
        view.onContextMenu = onContextMenu
        view.onContextMenuVisibilityChange = onContextMenuVisibilityChange
        view.onDragUpdate = onDragUpdate
        view.onDragEnd = onDragEnd
        view.onRemove = onRemove
        view.onDropURLs = onDropURLs
        view.onDropPreview = onDropPreview
        view.onExternalDragChanged = onExternalDragChanged
    }

    static func dismantleNSView(_ view: TrackingView, coordinator: ()) {
        view.cancelInteraction()
    }

    final class TrackingView: NSView {
        var passthroughRange: Range<CGFloat>?
        var shelfInset: CGFloat = 0
        var shelfWidth: CGFloat = .greatestFiniteMagnitude
        var shelfHeight: CGFloat = 0
        var previewSize: CGFloat = 40
        var virtualExitWidth: CGFloat = 0
        var virtualExitFalloff: CGFloat = 2.0
        var virtualEnterWidth: CGFloat = 0
        var virtualEnterFalloff: CGFloat = 2.0
        var isExternallyPaused: Bool = false
        var onTaskEdgeSettle: (() -> Void)?
        var onLocationChange: ((CGPoint?, CGFloat) -> Void)?
        var itemAt: ((CGPoint) -> String?)?
        var iconCenterForItem: ((String) -> CGPoint?)?
        var iconTopForItem: ((String) -> CGPoint?)?
        var iconForItem: ((String) -> NSImage?)?
        var canDragItem: ((String) -> Bool)?
        var onClick: ((String) -> Void)?
        var onContextMenu: ((String) -> [FavoriteShelfMenuAction])?
        var onContextMenuVisibilityChange: ((String?) -> Void)?
        var onDragUpdate: ((String, CGSize, Bool, CGFloat) -> Void)?
        var onDragEnd: ((Bool) -> Void)?
        var onRemove: ((String) -> Void)?
        var onDropPreview: (([URL], CGFloat) -> Bool)?
        var onDropURLs: (([URL], CGFloat) -> Bool)?
        var onExternalDragChanged: ((Bool) -> Void)?
        private var externalDragActive = false
        private var hoverArea: NSTrackingArea?
        private var pressedID: String?
        private var startPoint = CGPoint.zero
        private var grabOffset = CGPoint.zero
        private var lastDragOutside: Bool?
        private var dragging = false
        private var removalState = FavoriteDragRemovalState()
        private var removalTimer: Timer?
        private var longPressTimer: Timer?
        private var captureHeartbeat: Timer?
        private var preview: NSPanel?
        private var escapeMonitor: Any?
        private var taskEdgeTimer: Timer?
        private var taskEdgeSettled = false
        private var pendingLocation: CGPoint?
        private var pendingVirtualFalloff: CGFloat = 2.0
        private var enteredVirtualFromRealIcon = false
        private var updateScheduled = false
        private var lastLocationSentAt: CFTimeInterval = 0
        private var pendingDrag: (id: String, translation: CGSize, outside: Bool, x: CGFloat)?
        private var dragUpdateScheduled = false
        private var dragUpdateGeneration = 0
        private var contextPanel: DockContextMenuPanel?
        private var contextDismissMonitor: Any?
        private var contextGlobalDismissMonitor: Any?

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            registerForDraggedTypes([.fileURL])
        }

        required init?(coder: NSCoder) { nil }

        private var shelfRect: NSRect {
            NSRect(x: shelfInset, y: 0, width: min(shelfWidth, max(0, bounds.width - 2 * shelfInset)), height: shelfHeight)
        }

        private var dragRect: NSRect {
            NSRect(x: shelfInset, y: 0, width: max(0, bounds.width - 2 * shelfInset), height: shelfHeight)
        }

        private func isOutside(_ point: CGPoint) -> Bool {
            !dragRect.insetBy(dx: -12, dy: -12).contains(point)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let location = convert(point, from: superview)
            if passthroughRange?.contains(location.x) == true { return nil }
            guard bounds.contains(location), shelfRect.contains(location) || itemAt?(location) != nil else { return nil }
            return self
        }

        override func updateTrackingAreas() {
            if let hoverArea { removeTrackingArea(hoverArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
                .activeAlways, .enabledDuringMouseDrag, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
            super.updateTrackingAreas()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor); self.escapeMonitor = nil }
            guard window != nil else { cancelInteraction(); return }
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.dragging, event.keyCode == 53 else { return event }
                self.cancelInteraction()
                return nil
            }
        }

        override func mouseDown(with event: NSEvent) {
            guard contextPanel == nil else { return }
            startPoint = convert(event.locationInWindow, from: nil)
            pressedID = itemAt?(startPoint)
            longPressTimer?.invalidate()
            longPressTimer = nil
            if let pressedID, let iconCenter = iconCenterForItem?(pressedID) {
                grabOffset = CGPoint(x: startPoint.x - iconCenter.x,
                                     y: startPoint.y - iconCenter.y)
            } else {
                grabOffset = .zero
            }
            if let id = pressedID {
                let timer = Timer(timeInterval: FavoriteShelfInteractionMetrics.holdDuration, repeats: false) { [weak self] _ in
                    guard let self, self.pressedID == id, !self.dragging,
                          NSEvent.pressedMouseButtons & 1 != 0,
                          let window = self.window else { return }
                    let point = self.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                    guard hypot(point.x - self.startPoint.x, point.y - self.startPoint.y) < FavoriteShelfInteractionMetrics.holdMovementTolerance,
                          self.itemAt?(point) == id else { return }
                    self.pressedID = nil
                    self.longPressTimer = nil
                    self.showContextMenu(for: id, event: nil)
                }
                longPressTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            let location = convert(event.locationInWindow, from: nil)
            if hypot(location.x - startPoint.x, location.y - startPoint.y) >= FavoriteShelfInteractionMetrics.holdMovementTolerance {
                longPressTimer?.invalidate()
                longPressTimer = nil
            }
            guard let id = pressedID, canDragItem?(id) == true,
                  !event.modifierFlags.contains(.option) else { return }
            let translation = CGSize(width: location.x - startPoint.x, height: location.y - startPoint.y)
            guard dragging || hypot(translation.width, translation.height) >= FavoriteShelfInteractionMetrics.dragDistance else { return }
            let justStarted = !dragging
            if justStarted {
                dragging = true
                let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                    guard let self, self.dragging else { return }
                    guard NSEvent.pressedMouseButtons & 1 != 0 else {
                        self.cancelInteraction()
                        return
                    }
                    // Renew the controller's refresh pause even when the mouse stops in the shelf.
                    self.onExternalDragChanged?(true)
                }
                captureHeartbeat = timer
                RunLoop.main.add(timer, forMode: .common)
            }
            let outside = isOutside(location)
            if justStarted || lastDragOutside != outside {
                // Entering or leaving the shelf must update the real icon before
                // the floating preview appears or disappears.
                dragUpdateGeneration += 1
                pendingDrag = nil
                dragUpdateScheduled = false
                onDragUpdate?(id, translation, outside, location.x)
            } else {
                scheduleDragUpdate(id: id, translation: translation,
                    outside: outside, x: location.x)
            }
            lastDragOutside = outside
            updateRemoval(outside: outside, id: id)
            updatePreview(outside: outside, id: id)
        }

        private func scheduleDragUpdate(id: String, translation: CGSize,
                                        outside: Bool, x: CGFloat) {
            pendingDrag = (id, translation, outside, x)
            guard !dragUpdateScheduled else { return }
            dragUpdateScheduled = true
            let generation = dragUpdateGeneration
            let framesPerSecond = min(120, max(60,
                window?.screen?.maximumFramesPerSecond ?? 60))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / Double(framesPerSecond)) { [weak self] in
                guard let self, self.dragUpdateGeneration == generation else { return }
                self.dragUpdateScheduled = false
                guard let update = self.pendingDrag else { return }
                self.pendingDrag = nil
                self.onDragUpdate?(update.id, update.translation,
                    update.outside, update.x)
            }
        }

        override func mouseUp(with event: NSEvent) {
            longPressTimer?.invalidate()
            longPressTimer = nil
            let id = pressedID
            let wasDragging = dragging
            let location = convert(event.locationInWindow, from: nil)
            let outside = isOutside(location)
            if wasDragging, !outside, let id {
                let translation = CGSize(width: location.x - startPoint.x,
                                         height: location.y - startPoint.y)
                onDragUpdate?(id, translation, false, location.x)
            }
            let shouldRemove = wasDragging && removalState.shouldRemove(onReleaseOutside: outside,
                now: ProcessInfo.processInfo.systemUptime)
            resetCapture()
            if shouldRemove, let id {
                onRemove?(id)
            } else if wasDragging {
                onDragEnd?(outside)
            } else if let id {
                let stayedNearPress = hypot(location.x - startPoint.x,
                                            location.y - startPoint.y) < 8
                if itemAt?(location) == id || stayedNearPress { onClick?(id) }
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            guard contextPanel == nil else { return }
            longPressTimer?.invalidate()
            longPressTimer = nil
            guard !dragging, let id = itemAt?(convert(event.locationInWindow, from: nil)) else { return }
            showContextMenu(for: id, event: event)
        }

        private func showContextMenu(for id: String, event: NSEvent?) {
            let rawActions = onContextMenu?(id) ?? []
            let actions = DockNativeMenuListView.normalizedActions(rawActions)
            guard !actions.isEmpty else { return }
            guard let window else { return }
            closeContextMenu()
            let pointInWindow = event?.locationInWindow
                ?? window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let iconCenterX = iconCenterForItem?(id).map { convert($0, to: nil).x }
                ?? pointInWindow.x
            let screenPoint = window.convertPoint(toScreen: CGPoint(
                x: iconCenterX, y: pointInWindow.y
            ))
            let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
            let contentView = AnyView(DockNativeMenuListView(actions: actions) { [weak self] action in
                self?.closeContextMenu()
                action()
            })
            let probe = NSHostingController(rootView: contentView)
            let fit = probe.sizeThatFits(in: CGSize(width: visibleFrame.width - 16, height: visibleFrame.height - 24))
            let menuWidth = max(168, min(fit.width, visibleFrame.width - 16))
            let menuHeight = fit.height + 10
            let menuSize = NSSize(width: menuWidth, height: menuHeight)
            let originX = min(max(screenPoint.x - 30, visibleFrame.minX + 8),
                              visibleFrame.maxX - menuSize.width - 8)
            let iconTopY = iconTopForItem?(id).map {
                window.convertPoint(toScreen: convert($0, to: nil)).y
            } ?? (screenPoint.y + min(previewSize, 44) / 2)
            let originY = min(iconTopY + 14,
                              visibleFrame.maxY - menuSize.height - 8)
            let arrowX = min(max(screenPoint.x - originX, 20), menuSize.width - 20)
            let pad = FloatingBubbleFramedContentView.shadowOutset
            let logicalFrame = NSRect(origin: CGPoint(x: originX, y: originY), size: menuSize)
            let panel = DockContextMenuPanel(
                contentRect: logicalFrame.insetBy(dx: -pad, dy: -pad),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.appearance = NSApp.effectiveAppearance
            panel.hasShadow = false
            panel.level = .popUpMenu
            panel.acceptsMouseMovedEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = FloatingBubbleFramedContentView(
                rootView: AnyView(FloatingBubbleSurface(arrowX: arrowX) { contentView }),
                bubbleSize: menuSize,
                arrowX: arrowX,
                showsArrow: true,
                appearance: panel.effectiveAppearance
            )
            contextPanel = panel
            onContextMenuVisibilityChange?(id)
            panel.makeKeyAndOrderFront(nil)
            contextDismissMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown, .keyDown]
            ) { [weak self] event in
                guard let self else { return event }
                if event.type == .keyDown && event.keyCode == 53 {
                    self.closeContextMenu()
                    return nil
                }
                if event.type != .keyDown {
                    let loc = NSEvent.mouseLocation
                    let insidePanel = self.contextPanel.map {
                        FloatingBubbleFramedContentView.bubbleScreenFrame(for: $0).contains(loc)
                    } ?? false
                    let insideSubmenu = NSApp.windows.contains {
                        $0 is DockSubmenuPanel && $0.isVisible
                            && FloatingBubbleFramedContentView.bubbleScreenFrame(for: $0).contains(loc)
                    }
                    if !insidePanel && !insideSubmenu {
                        // A second right-click switches menus without leaving the shelf.
                        // Keep its magnification reservation until the new menu takes over.
                        let switchesFavorite = event.type == .rightMouseDown && event.window === self.window
                            && self.itemAt?(self.convert(event.locationInWindow, from: nil)) != nil
                        self.closeContextMenu(preservingFavoriteHover: switchesFavorite)
                        return event
                    }
                }
                return event
            }
            contextGlobalDismissMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                guard let self else { return }
                let location = NSEvent.mouseLocation
                let overSubmenu = NSApp.windows.contains {
                    $0 is DockSubmenuPanel && $0.isVisible
                        && FloatingBubbleFramedContentView.bubbleScreenFrame(for: $0).contains(location)
                }
                let overContext = self.contextPanel.map {
                    FloatingBubbleFramedContentView.bubbleScreenFrame(for: $0).contains(location)
                } ?? false
                if overSubmenu
                    || self.window?.frame.contains(location) == true
                    || overContext { return }
                self.closeContextMenu()
            }
        }

        private func closeContextMenu(preservingFavoriteHover: Bool = false) {
            let wasOpen = contextPanel != nil
            if let contextDismissMonitor { NSEvent.removeMonitor(contextDismissMonitor) }
            if let contextGlobalDismissMonitor { NSEvent.removeMonitor(contextGlobalDismissMonitor) }
            contextDismissMonitor = nil
            contextGlobalDismissMonitor = nil
            contextPanel?.close()
            contextPanel = nil
            if wasOpen {
                if !preservingFavoriteHover {
                    enteredVirtualFromRealIcon = false
                    pendingLocation = nil
                    onContextMenuVisibilityChange?(nil)
                    onLocationChange?(nil, virtualExitFalloff)
                }
            }
        }

        private func updateRemoval(outside: Bool, id: String) {
            removalState.update(isOutside: outside, now: ProcessInfo.processInfo.systemUptime)
            if !outside {
                removalTimer?.invalidate()
                removalTimer = nil
                return
            }
            guard removalTimer == nil else { return }
            let timer = Timer(timeInterval: FavoriteDragRemovalState.delay, repeats: false) { [weak self] _ in
                guard let self else { return }
                self.removalTimer = nil
                guard self.dragging, self.pressedID == id, NSEvent.pressedMouseButtons & 1 != 0,
                      self.removalState.isReady(now: ProcessInfo.processInfo.systemUptime),
                      let window = self.window else { return }
                let point = self.convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
                guard self.isOutside(point) else {
                    self.removalState.cancel()
                    self.preview?.orderOut(nil)
                    self.onDragUpdate?(id, CGSize(width: point.x - self.startPoint.x,
                                                  height: point.y - self.startPoint.y), false, point.x)
                    return
                }
                // Only arm the action. The item remains in SettingsStore until mouse-up.
                self.updatePreview(outside: true, id: id)
            }
            removalTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        private func updatePreview(outside: Bool, id: String) {
            guard outside else { preview?.orderOut(nil); return }
            if preview == nil {
                let content = FavoriteDragPreviewView(icon: iconForItem?(id), iconSize: previewSize)
                let panel = NSPanel(contentRect: content.bounds,
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = false
                panel.ignoresMouseEvents = true
                panel.level = .popUpMenu
                panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                panel.contentView = content
                preview = panel
            }
            (preview?.contentView as? FavoriteDragPreviewView)?.setReady(
                removalState.isReady(now: ProcessInfo.processInfo.systemUptime))
            let mouse = NSEvent.mouseLocation
            preview?.setFrameOrigin(NSPoint(x: mouse.x - grabOffset.x - (preview?.frame.width ?? 140) / 2,
                                            y: mouse.y - grabOffset.y - previewSize / 2 - 8))
            preview?.orderFrontRegardless()
        }

        private func resetCapture() {
            dragUpdateGeneration += 1
            pendingDrag = nil
            dragUpdateScheduled = false
            captureHeartbeat?.invalidate()
            captureHeartbeat = nil
            removalTimer?.invalidate()
            removalTimer = nil
            longPressTimer?.invalidate()
            longPressTimer = nil
            removalState.cancel()
            preview?.orderOut(nil)
            preview = nil
            pressedID = nil
            dragging = false
            lastDragOutside = nil
            grabOffset = .zero
        }

        func cancelInteraction() {
            resetTaskEdge()
            let wasDragging = dragging
            closeContextMenu()
            resetCapture()
            if wasDragging { onDragEnd?(true) }
            endExternalDrag()
            enteredVirtualFromRealIcon = false
            onLocationChange?(nil, virtualExitFalloff)
            if window == nil, let escapeMonitor {
                NSEvent.removeMonitor(escapeMonitor)
                self.escapeMonitor = nil
            }
        }

        private func resetTaskEdge() {
            taskEdgeTimer?.invalidate()
            taskEdgeTimer = nil
            taskEdgeSettled = false
        }

        private func settleTaskEdgeIfNeeded() {
            guard !taskEdgeSettled, taskEdgeTimer == nil else { return }
            let timer = Timer(timeInterval: TaskHoverDwell.delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.taskEdgeTimer = nil
                    guard !self.dragging, self.contextPanel == nil, !self.isExternallyPaused,
                          self.window != nil else { return }
                    self.taskEdgeSettled = true
                    self.onTaskEdgeSettle?()
                    self.enteredVirtualFromRealIcon = false
                    self.pendingLocation = nil
                    self.onLocationChange?(nil, self.virtualExitFalloff)
                }
            }
            taskEdgeTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        func resetExternalPauseState() {
            resetTaskEdge()
            enteredVirtualFromRealIcon = false
            pendingLocation = nil
        }

        override func mouseEntered(with event: NSEvent) { updateLocation(event) }
        override func mouseMoved(with event: NSEvent) { updateLocation(event) }
        override func mouseExited(with event: NSEvent) {
            resetTaskEdge()
            guard contextPanel == nil, !isExternallyPaused else { return }
            enteredVirtualFromRealIcon = false
            pendingLocation = nil
            onLocationChange?(nil, virtualExitFalloff)
        }

        private func updateLocation(_ event: NSEvent) {
            guard !dragging, contextPanel == nil, !isExternallyPaused else { return }
            let location = convert(event.locationInWindow, from: nil)
            // Animation headroom is not a hover target. Continue over the shelf,
            // a magnified icon extending past its original slots, or the configured
            // virtual edge transition zone.
            let isOverRealIcon = bounds.contains(location)
                && (shelfRect.contains(location) || itemAt?(location) != nil)
            if isOverRealIcon {
                resetTaskEdge()
                enteredVirtualFromRealIcon = true
                pendingLocation = location
                pendingVirtualFalloff = virtualExitFalloff
            } else if bounds.contains(location), location.y >= 0, location.y <= shelfHeight {
                let dist: CGFloat
                if location.x > shelfRect.maxX {
                    dist = location.x - shelfRect.maxX
                } else if location.x < shelfRect.minX {
                    dist = shelfRect.minX - location.x
                } else {
                    dist = .greatestFiniteMagnitude
                }
                if enteredVirtualFromRealIcon {
                    // 图标 → 任务项
                    if virtualExitWidth >= 0.5 && dist <= virtualExitWidth {
                        pendingLocation = location
                        pendingVirtualFalloff = virtualExitFalloff
                    } else {
                        enteredVirtualFromRealIcon = false
                        pendingLocation = nil
                    }
                } else {
                    // 任务项 → 图标
                    if virtualEnterWidth >= 0.5 && dist <= virtualEnterWidth {
                        pendingLocation = location
                        pendingVirtualFalloff = virtualEnterFalloff
                    } else {
                        pendingLocation = nil
                    }
                }
            } else {
                enteredVirtualFromRealIcon = false
                pendingLocation = nil
            }
            if !isOverRealIcon && location.x > shelfRect.maxX && bounds.contains(location) && location.y <= shelfHeight {
                if taskEdgeSettled { pendingLocation = nil }
                else if pendingLocation != nil { settleTaskEdgeIfNeeded() }
            } else if !isOverRealIcon {
                resetTaskEdge()
            }
            let interval = FavoriteMagnificationTiming.pointerThrottleInterval(
                screenMaxFPS: window?.screen?.maximumFramesPerSecond)
            let now = CACurrentMediaTime()
            if !updateScheduled, now - lastLocationSentAt >= interval {
                lastLocationSentAt = now
                onLocationChange?(pendingLocation, pendingVirtualFalloff)
                return
            }
            guard !updateScheduled else { return }
            updateScheduled = true
            let remaining = max(0.001, interval - (now - lastLocationSentAt))
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
                guard let self else { return }
                self.updateScheduled = false
                if !self.dragging, self.contextPanel == nil, !self.isExternallyPaused {
                    self.lastLocationSentAt = CACurrentMediaTime()
                    self.onLocationChange?(self.pendingLocation, self.pendingVirtualFalloff)
                }
            }
        }

        private func droppedURLs(_ sender: NSDraggingInfo) -> [URL] {
            let objects = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            // Preserve aliases and symbolic links themselves when moving to Trash.
            return objects.filter { $0.isFileURL && FileManager.default.fileExists(atPath: $0.path) }
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            enteredVirtualFromRealIcon = false
            onLocationChange?(nil, virtualExitFalloff)
            return draggingUpdated(sender)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            let location = convert(sender.draggingLocation, from: nil)
            guard !dragging, shelfRect.contains(location),
                  !droppedURLs(sender).isEmpty,
                  onDropPreview?(droppedURLs(sender), location.x - shelfInset) == true
                else { endExternalDrag(); return [] }
            externalDragActive = true
            onExternalDragChanged?(true)
            return itemAt?(location) == "utility:trash" ? .move : .copy
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            !draggingUpdated(sender).isEmpty
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            defer { endExternalDrag() }
            guard !draggingUpdated(sender).isEmpty else { return false }
            let x = convert(sender.draggingLocation, from: nil).x - shelfInset
            return onDropURLs?(droppedURLs(sender), x) ?? false
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { endExternalDrag() }
        override func draggingEnded(_ sender: NSDraggingInfo) { endExternalDrag() }

        private func endExternalDrag() {
            guard externalDragActive else { return }
            externalDragActive = false
            onExternalDragChanged?(false)
        }

        deinit {
            closeContextMenu()
            removalTimer?.invalidate()
            captureHeartbeat?.invalidate()
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        }
    }
}

private final class DockContextMenuPanel: NSPanel {
    var onPointerEvent: ((NSPoint) -> Void)?
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .mouseMoved, .mouseEntered, .mouseExited,
             .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
             .leftMouseDown, .rightMouseDown, .otherMouseDown:
            onPointerEvent?(event.locationInWindow)
        default: break
        }
        super.sendEvent(event)
    }
}

extension View {
    @ViewBuilder func dockMenuFocusAppearance() -> some View {
        if #available(macOS 14, *) {
            focusEffectDisabled()
        } else {
            self
        }
    }
}
