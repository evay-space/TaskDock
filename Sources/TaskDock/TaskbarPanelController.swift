import AppKit
import Combine
import QuartzCore
import SwiftUI
import TaskDockBrowserProtocol

@MainActor
final class TaskbarPanelController {
    private struct ReservationContext: Equatable {
        let panelFrame: CGRect
        let screenFrame: CGRect
        let visibleFrame: CGRect
        let enabled: Bool
        let layoutMode: TaskDockLayoutMode
    }

    private struct AppFocusObserver {
        let observer: AXObserver
        let application: AXUIElement
        var observedWindowIDs: Set<String> = []
    }

    private let permissionService = AccessibilityPermissionService()
    private let windowService = AXWindowService()
    private let dockGeometryService = DockGeometryService()
    private let settings = SettingsStore()
    private let dockFavoritesSync = DockFavoritesSyncService()
    private var lastDockFavoritesPollAt = Date.distantPast
    private var lastDockFavoritesSnapshot: DockFavoritesSyncService.Snapshot?
    private var pendingDockFavoritesPush: DispatchWorkItem?
    private let systemDockVisibility = SystemDockVisibilityController()
    private var nativeReservationWasActive = false
    private var usesNativeDockReservation: Bool {
        NativeDockReservationSettings.isEnabled && settings.layoutMode.isTaskbar
            && hasLicenseAccess && !isHiddenInDock
    }
    // The native Dock is a higher-level window than ordinary floating panels.
    // Only the reservation overlay needs to cover it; menus remain above us.
    private var taskbarPanelLevel: NSWindow.Level {
        usesNativeDockReservation ? .statusBar : .floating
    }

    private let trashStatus = TrashStatusService()
    private let favoriteBadges = FavoriteBadgeStore()
    private let windowProgress = WindowProgressStore()
    private let progressScanner = WindowProgressScanner()
    private let license: LicenseService
    private let onOpenLicense: () -> Void
    private var licenseObservation: AnyCancellable?
    private var hasLicenseAccess: Bool { license.isUnlocked || LicenseStatus.hasValidPurchase }
    private let collapseAnimator = TaskbarCollapseAnimator()
    private let badgePollQueue = DispatchQueue(label: "taskdock.dock-badges", qos: .utility)
    private let progressPollQueue = DispatchQueue(label: "taskdock.window-progress", qos: .utility)
    private let safariPollQueue = DispatchQueue(label: "taskdock.safari-downloads", qos: .utility)
    private var panel: NSPanel?
    private var timer: Timer?
    private var windowAvoidanceTimer: Timer?
    private var progressTimer: Timer?
    private var safariTimer: Timer?
    private var progressPollInFlight = false
    private var safariPollInFlight = false
    private var progressPollGeneration = 0
    private var browserDownloads: [BrowserDownloadTask] = []
    private var safariDownloads: [BrowserDownloadTask] = []
    private var windows: [WindowModel] = []
    private let bulkVisibility = ApplicationVisibilityToggle()
    private var taskbarHiddenPIDs: Set<pid_t> = []
    private var recentApplications: [FavoriteApp] = []
    private var recentQuitRequests: [String: Set<pid_t>] = [:]
    private let recentAppPopoverState = RecentAppPopoverState()
    private let favoriteFolderPopoverState = FavoriteFolderPopoverState()
    private var runningApplicationIDs: Set<String> = []
    private var recentWindowFocusDates: [String: Date] = [:]
    private var hostingView: NSHostingView<TaskbarView>?
    private var dockFinderPanel: NSPanel?
    private var dockFinderHostingView: NSHostingView<TaskbarView>?
    private var settingsWindowController: SettingsWindowController?
    private var reorderRefreshPauseUntil: Date?
    private var favoriteHoverActiveUntil: Date?
    private var favoriteHoverRefreshPauseUntil: Date?
    private var minimalHoverMotionUntil = Date.distantPast
    private var settingsRefreshPauseUntil: Date?
    private var pendingLayoutRefreshToken: UUID?
    private var lastReservationContext: ReservationContext?
    private var lastReservationUpdateAt = Date.distantPast
    private var isHiddenInDock = false
    private var isSuppressedForFullscreen = false
    private var lastFullscreenVisibilityCheckAt = Date.distantPast
    private var lastWindowAvoidanceCheckCompletedAt = Date.distantPast
    private var dockRestoreAvailableAt = Date.distantPast
    private var shortcutMonitor: ModifierDoubleTapMonitor?
    private var layoutSwitchHotKeyMonitor: GlobalMinimizeHotKeyMonitor?
    private var registeredLayoutSwitchShortcut: String?
    private var minimizeHotKeyMonitor: GlobalMinimizeHotKeyMonitor?
    private var minimizeShortcutEnabled: Bool?
    private var registeredMinimizeShortcut: String?
    private var optionHotKeyMonitor: OptionWindowHotKeyMonitor?
    private var registeredOptionShortcuts = OptionWindowHotKeyMonitor.Registered()
    private var registeredWindowCount = -1
    private var registeredFavoriteCount = -1
    private var registeredShortcutMode: TaskDockLayoutMode?
    private var lastRenderedWindowSignature = ""
    private var lastBadgePollAt = Date.distantPast
    private var badgePollInFlight = false
    private var appFocusObservers: [pid_t: AppFocusObserver] = [:]
    private var nextFocusObserverAttemptAt: [pid_t: Date] = [:]
    private var lastFocusObserverSyncAt = Date.distantPast
    private var appliedLayoutMode: TaskDockLayoutMode?
    private var minimalCanvasWidth: CGFloat?
    private var minimalPanelResize: DispatchWorkItem?
    private var stableDockGeometry: DockGeometrySnapshot?
    private var pendingDockGeometry: DockGeometrySnapshot?
    private var pendingDockGeometrySince: Date?

    private static let focusObserverCallback: AXObserverCallback = { _, element, notification, context in
        guard let context else { return }
        let controller = Unmanaged<TaskbarPanelController>.fromOpaque(context).takeUnretainedValue()
        Task { @MainActor [weak controller] in
            controller?.windowService.observeWindowLifecycle(element, notification: notification as String)
            controller?.refresh()
        }
    }

    init(license: LicenseService, onOpenLicense: @escaping () -> Void) {
        self.license = license
        self.onOpenLicense = onOpenLicense
    }

    func show() {
        settings.onFavoritesChanged = { [weak self] in self?.scheduleFavoritesPush() }
        pollDockFavorites(force: true)
        synchronizeSystemDockVisibility()
        seedRecentApplications()
        let view = makeTaskbarView(windows: taskbarWindows, showsFavorites: true, showsControls: true, showsEmptyState: true)
        let hosting = NSHostingView(rootView: view)
        hostingView = hosting
        let panel = makePanel(contentView: hosting)
        self.panel = panel

        let finderView = makeTaskbarView(windows: [], showsFavorites: false, showsControls: false, showsEmptyState: false)
        let finderHosting = NSHostingView(rootView: finderView)
        dockFinderHostingView = finderHosting
        dockFinderPanel = makePanel(contentView: finderHosting)
        optionHotKeyMonitor = OptionWindowHotKeyMonitor { [weak self] target in
            self?.shortcutMonitor?.cancelLongOptionHold()
            switch target {
            case .window(let index): self?.openShortcutWindow(index)
            case .favorite(let index): self?.openShortcutFavorite(index)
            }
        }
        minimizeHotKeyMonitor = GlobalMinimizeHotKeyMonitor { [weak self] in
            self?.shortcutMonitor?.cancelLongOptionHold()
            guard UserDefaults.standard.object(forKey: "taskdock.optionDEnabledV1") as? Bool ?? true else { return }
            self?.performTrialAction { self?.toggleAllAppVisibility() }
        }
        synchronizeMinimizeShortcut()
        layoutSwitchHotKeyMonitor = GlobalMinimizeHotKeyMonitor(id: 2) { [weak self] in
            guard let self, self.hasLicenseAccess,
                  UserDefaults.standard.object(forKey: SettingsStore.layoutSwitchShortcutEnabledKey) as? Bool ?? true
            else { return }
            self.shortcutMonitor?.cancelLongOptionHold()
            self.setLayoutMode(self.settings.layoutMode == .minimal ? .taskbar : .minimal)
        }
        synchronizeLayoutSwitchShortcut()
        shortcutMonitor = ModifierDoubleTapMonitor(
            settings: settings,
            onDoubleTap: { [weak self] in self?.toggleTaskbarVisibility() },
            onOptionHoldChanged: { [weak self] isHeld in self?.setOptionShortcutsVisible(isHeld) },
            onLongOptionHold: { [weak self] in self?.checkOverlappingWindowsOnDemand() }
        )
        shortcutMonitor?.start()
        reposition()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.automaticRefresh() }
        }
        timer?.tolerance = 0.35
        progressTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollWindowProgress() }
        }
        progressTimer?.tolerance = 0.4
        let safariTimer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollSafariDownloads() }
        }
        safariTimer.tolerance = 0.25
        RunLoop.main.add(safariTimer, forMode: .common)
        self.safariTimer = safariTimer
        let avoidanceTimer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = Date()
                if self.settings.layoutMode == .minimal && now < self.minimalHoverMotionUntil { return }
                self.synchronizeFullscreenVisibility()
                guard now.timeIntervalSince(self.lastWindowAvoidanceCheckCompletedAt) >= 0.45 else { return }
                self.checkWindowAvoidance()
                self.lastWindowAvoidanceCheckCompletedAt = Date()
            }
        }
        avoidanceTimer.tolerance = 0.1
        RunLoop.main.add(avoidanceTimer, forMode: .common)
        windowAvoidanceTimer = avoidanceTimer
        pollWindowProgress()
        pollSafariDownloads()
        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceNotifications.addObserver(self, selector: #selector(workspaceChanged), name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        workspaceNotifications.addObserver(self, selector: #selector(workspaceChanged), name: NSWorkspace.didTerminateApplicationNotification, object: nil)
        workspaceNotifications.addObserver(self, selector: #selector(workspaceChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        workspaceNotifications.addObserver(self, selector: #selector(workspaceChanged), name: NSWorkspace.didHideApplicationNotification, object: nil)
        workspaceNotifications.addObserver(self, selector: #selector(workspaceChanged), name: NSWorkspace.didUnhideApplicationNotification, object: nil)
        workspaceNotifications.addObserver(self, selector: #selector(workspaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        syncAppFocusObservers(force: true)
        licenseObservation = license.$isUnlocked.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.licenseAccessChanged() }
    }

    func stop() {
        licenseObservation?.cancel()
        licenseObservation = nil
        pendingDockFavoritesPush?.cancel()
        pendingDockFavoritesPush = nil
        settings.onFavoritesChanged = nil
        bulkVisibility.restore()
        for pid in taskbarHiddenPIDs {
            NSRunningApplication(processIdentifier: pid)?.unhide()
        }
        taskbarHiddenPIDs = []
        minimizeHotKeyMonitor?.stop()
        minimizeHotKeyMonitor = nil
        layoutSwitchHotKeyMonitor?.stop()
        layoutSwitchHotKeyMonitor = nil
        registeredLayoutSwitchShortcut = nil
        systemDockVisibility.restore()
        pendingLayoutRefreshToken = nil
        timer?.invalidate()
        windowAvoidanceTimer?.invalidate()
        windowAvoidanceTimer = nil
        progressTimer?.invalidate()
        progressTimer = nil
        safariTimer?.invalidate()
        safariTimer = nil
        progressPollGeneration += 1
        progressPollInFlight = false
        safariPollInFlight = false
        browserDownloads = []
        safariDownloads = []
        windowProgress.update([:])
        windowProgress.updateDownloads([])
        let scanner = progressScanner
        progressPollQueue.async { scanner.clear() }
        shortcutMonitor?.stop()
        stopRegisteredHotKeys()
        settings.activeTaskbarShortcutIndices = []
        settings.activeFavoriteShortcutIndices = []
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        removeAllAppFocusObservers()
        nextFocusObserverAttemptAt.removeAll()
        lastFocusObserverSyncAt = .distantPast
        windowService.clearWindowSpaceReservations(restore: true, windows: windows)
        minimalPanelResize?.cancel()
        minimalPanelResize = nil
        minimalCanvasWidth = nil
        panel?.orderOut(nil)
        dockFinderPanel?.orderOut(nil)
        isSuppressedForFullscreen = false
        lastFullscreenVisibilityCheckAt = .distantPast
    }

    func restoreFromDock() {
        guard isHiddenInDock, Date() >= dockRestoreAvailableAt else { return }
        isHiddenInDock = false
        NSApp.setActivationPolicy(.accessory)
        refresh()
        // The native Dock needs a moment to retreat. Re-enumerate every window
        // after TaskDock is visible, then apply the normal overlap rules once.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, !self.isHiddenInDock else { return }
            self.refresh()
            self.checkWindowAvoidance()
        }
    }

    var currentLayoutMode: TaskDockLayoutMode { settings.layoutMode }
    var isTaskDockHidden: Bool { isHiddenInDock }
    var toggleModifierLabel: String { String(settings.toggleModifier.label.prefix(1)) }
    var canRestoreHiddenApplications: Bool {
        bulkVisibility.canRestore
    }

    func toggleAllApplications() {
        performTrialAction { toggleAllAppVisibility() }
    }

    func setLayoutMode(_ mode: TaskDockLayoutMode) {
        guard settings.layoutMode != mode else { return }
        setOptionShortcutsVisible(false)
        stopRegisteredHotKeys()
        settings.layoutMode = mode
        synchronizeSystemDockVisibility()
        reposition()
        redrawPanels()
        refresh()
    }

    func presentSettings() {
        openSettings()
    }

    func hideTaskDock() {
        hideInDock()
    }

    func showTaskDock() {
        dockRestoreAvailableAt = .distantPast
        restoreFromDock()
    }

    private func makePanel(contentView: NSView) -> NSPanel {
        let panel = TaskbarExperimentalGlass.makePanel()
        (panel as? TaskbarAppearancePanel)?.permitsExperimentalGlass = true
        panel.level = taskbarPanelLevel
        panel.collectionBehavior = [.canJoinAllSpaces]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = TaskDockAppearance.fixed
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.acceptsMouseMovedEvents = true
        panel.contentView = TaskbarNativeContentView(hosting: contentView)
        return panel
    }

    private func makeTaskbarView(
        windows: [WindowModel],
        showsFavorites: Bool,
        showsControls: Bool,
        showsEmptyState: Bool
    ) -> TaskbarView {
        TaskbarView(
            windows: windows,
            trashWindow: showsControls && settings.layoutMode.isTaskbar ? preferredTrashWindow : nil,
            recentAppPopoverState: recentAppPopoverState,
            favoriteFolderPopoverState: favoriteFolderPopoverState,
            runningApplicationIDs: settings.layoutMode.isTaskbar ? runningApplicationIDs : [],
            favoriteBadges: favoriteBadges,
            windowProgress: windowProgress,
            isAccessibilityTrusted: permissionService.isTrusted,
            minimalIdleWidth: settings.layoutMode == .minimal ? minimalTaskbarWidth() : 0,
            minimalCanvasWidth: minimalCanvasWidth,
            canRestoreHiddenApplications: canRestoreHiddenApplications,
            onRequestPermission: { [weak self] in self?.requestPermission() },
            onSelect: { [weak self] window in self?.performTrialAction { self?.select(window) } },
            onToggleAllApplications: { [weak self] in self?.performTrialAction { self?.toggleAllAppVisibility() } },
            onOpenTrash: { [weak self] in self?.performTrialAction { self?.openTrash() } },
            onEmptyTrash: { [weak self] in self?.performTrialAction { self?.emptyTrash() } },
            onRestoreLatestTrashItem: { [weak self] in self?.performTrialAction { self?.restoreLatestTrashItem() } },
            onOpenFolder: { [weak self] folder in
                self?.performTrialAction { NSWorkspace.shared.open(folder.url) }
            },
            onShowAppWindows: { [weak self] window in self?.performTrialAction { self?.showAppWindows(for: window) } },
            onBlockWindowType: { [weak self] window in self?.performTrialAction { self?.blockWindowType(window) } },
            onClose: { [weak self] window in self?.performTrialAction { self?.close(window) } },
            onCloseGroup: { [weak self] windows in self?.performTrialAction { self?.closeGroup(windows) } },
            onOpenFavorite: { [weak self] favorite in self?.performTrialAction { self?.openFavorite(favorite) } },
            onPerformWindowAction: { [weak self] action in self?.performTrialAction(action) },
            onQuitRecentApp: { [weak self] favorite in self?.performTrialAction { self?.quitRecentApp(favorite) } },
            showsFavorites: showsFavorites,
            showsControls: showsControls,
            showsEmptyState: showsEmptyState,
            settings: settings,
            trashStatus: trashStatus,
            onSettingsChanged: { [weak self] in
                self?.lastRenderedWindowSignature = ""
                self?.refresh()
            },
            onRecentPopoverVisibilityChanged: { [weak self] isOpen in
                guard let self else { return }
                if !isOpen { self.refresh() }
            },
            onAppDragChanged: { [weak self] isDragging in self?.setAppReordering(isDragging) },
            onFavoriteHoverActivity: { [weak self] isActive in self?.setFavoriteHoverActivity(isActive) },
            onMinimalHoverMotion: { [weak self] duration in
                guard let self else { return }
                let deadline = Date().addingTimeInterval(duration + 0.025)
                self.minimalHoverMotionUntil = max(self.minimalHoverMotionUntil, deadline)
            },
            onResizeTaskbarHeight: { [weak self] newHeight in
                guard let self else { return }
                let rounded = (newHeight * 2).rounded() / 2
                let clamped = min(max(rounded, SettingsStore.taskbarHeightRange.lowerBound),
                                  SettingsStore.taskbarHeightRange.upperBound)
                guard abs(self.settings.taskbarHeight - clamped) >= 0.4 else { return }
                self.settings.taskbarHeight = clamped
                self.refreshLayoutSettings()
            }
        )
    }

    private func performTrialAction(_ action: () -> Void) {
        guard hasLicenseAccess else {
            onOpenLicense()
            return
        }
        action()
    }

    private func reposition() {
        guard let screen = NSScreen.screens.first, let panel else { return }
        let screenFrame = screen.frame

        let layoutChanged = appliedLayoutMode != settings.layoutMode
        if layoutChanged {
            windowService.clearWindowSpaceReservations(restore: true, windows: [])
            appliedLayoutMode = settings.layoutMode
            panel.appearance = TaskDockAppearance.fixed
            dockFinderPanel?.appearance = TaskDockAppearance.fixed
            if settings.layoutMode == .dockCompanion {
                stableDockGeometry = nil
                pendingDockGeometry = nil
                pendingDockGeometrySince = nil
            }
        }

        if settings.layoutMode == .dockCompanion {
            minimalPanelResize?.cancel()
            minimalPanelResize = nil
            minimalCanvasWidth = nil
            repositionBesideDock(on: screen)
            return
        }
        dockFinderPanel?.orderOut(nil)
        panel.level = taskbarPanelLevel
        dockFinderPanel?.level = taskbarPanelLevel

        let scale = settings.taskbarHeight / SettingsStore.layoutReferenceTaskbarHeight
        // Keep the transparent side margins inside the window so magnified
        // icons can draw and receive pointer events beyond the idle bar.
        let peakScale = FavoriteMagnificationLayout.configuredScale(settings.favoriteMagnificationScale,
            enabled: settings.favoriteMagnificationEnabled,
            reducesMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let sharedHeadroom = FavoriteMagnificationLayout.headroom(for: scale, peakScale: peakScale)
        let headroom = settings.layoutMode == .minimal
            ? max(sharedHeadroom, SmallBubbleMetrics.height + SmallBubbleMetrics.iconGap + 2)
            : FavoriteMagnificationLayout.headroom(for: scale, peakScale: settings.favoriteMagnificationScale)
        let height = settings.taskbarHeight + headroom
        let transparentSideSpace = permissionService.isTrusted
            ? 2 * MinimalTaskbarSizing.hoverSideClearance(for: scale) : 0
        let compactWidth = settings.layoutMode == .minimal
            ? min(screenFrame.width, max(64, minimalTaskbarWidth()) + transparentSideSpace)
            : screenFrame.width
        let origin = NSPoint(x: screenFrame.midX - compactWidth / 2, y: screenFrame.minY)
        let frame = NSRect(origin: origin, size: NSSize(width: compactWidth, height: height))
        let previousCanvasWidth = minimalCanvasWidth
        minimalCanvasWidth = settings.layoutMode == .minimal ? compactWidth : nil
        let canAnimateWidth = minimalCanvasWidth != nil && !layoutChanged
            && panel.isVisible && panel.frame.width > 4
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && abs(panel.frame.midX - screenFrame.midX) <= 1
            && abs(panel.frame.minY - origin.y) < 0.5
            && abs(panel.frame.height - height) < 0.5
        if canAnimateWidth, previousCanvasWidth == compactWidth, minimalPanelResize != nil { return }
        minimalPanelResize?.cancel()
        minimalPanelResize = nil
        guard canAnimateWidth, let previousCanvasWidth,
              abs(previousCanvasWidth - compactWidth) >= 0.5,
              compactWidth < panel.frame.width - 0.5 else {
            // Growing (any delta) expands the transparent panel host immediately so the
            // screen-anchored 120Hz glass animation always has full room without clipping.
            setPanelFrameIfNeeded(frame)
            return
        }

        // Shrinking keeps the wider host while the glass pill animates inward,
        // then trims the invisible transparent margins once settled.
        let resize = DispatchWorkItem { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel,
                  self.minimalCanvasWidth == compactWidth else { return }
            self.minimalPanelResize = nil
            self.setPanelFrameIfNeeded(frame)
        }
        minimalPanelResize = resize
        DispatchQueue.main.asyncAfter(deadline: .now() + MinimalTaskbarSizing.widthAnimationDuration + 0.04,
            execute: resize)
    }

    private func repositionBesideDock(on screen: NSScreen) {
        let screenFrame = screen.visibleFrame
        if !settings.dockCompanionOverlayEnabled {
            panel?.level = .floating
            dockFinderPanel?.level = .floating
        }
        guard let observedDockGeometry = dockGeometryService.bottomDockGeometry(
            on: screen,
            minimizedWindowCount: windows.filter(\.isMinimized).count
        ) else {
            // Accessibility can briefly omit the Dock during login/relaunch.
            // Keep TaskDock usable at the bottom-right until the next refresh.
            if !settings.dockCompanionShowsBottomBar && otherWindows.isEmpty {
                panel?.orderOut(nil)
                dockFinderPanel?.orderOut(nil)
                return
            }
            let fallbackWidth = min(screenFrame.width - 24, taskbarDesiredWidth(for: otherWindows, showsFavorites: false, showsControls: true))
            let fallbackDockHeight = DockCompanionSizing.baselineDockHeight
            let fallbackHeight = DockCompanionSizing.panelHeight(for: fallbackDockHeight)
            settings.dockCompanionHeight = fallbackDockHeight
            setPanelFrameIfNeeded(NSRect(
                x: screenFrame.maxX - fallbackWidth - 4,
                y: screenFrame.minY + 4,
                width: fallbackWidth,
                height: fallbackHeight
            ), animated: shouldAnimateDockPanel(panel))
            dockFinderPanel?.orderOut(nil)
            return
        }
        let dockFrame = stabilizedDockFrame(for: observedDockGeometry)

        let overlayEnabled = settings.dockCompanionOverlayEnabled && dockFrame.width >= 360
        let dockPanelLevel: NSWindow.Level = overlayEnabled ? .statusBar : .floating
        panel?.level = dockPanelLevel
        dockFinderPanel?.level = dockPanelLevel

        let gap: CGFloat = 2
        let edgeInset: CGFloat = 4
        let rightSpace = max(0, screenFrame.maxX - dockFrame.maxX - gap - edgeInset)
        let leftSpace = max(0, dockFrame.minX - screenFrame.minX - gap - edgeInset)
        let baseHeight = min(max(dockFrame.height, 34), 96)
        if abs(settings.dockCompanionHeight - baseHeight) > 0.5 {
            settings.dockCompanionHeight = baseHeight
        }

        let rightDesiredWidth = taskbarDesiredWidth(for: otherWindows, showsFavorites: false, showsControls: true)
        let hasBottomBar = settings.dockCompanionShowsBottomBar
        let shouldShowRightPanel = hasBottomBar || !otherWindows.isEmpty
        let leftDesiredWidth = taskbarDesiredWidth(for: finderWindows, showsFavorites: false, showsControls: false)
        let shouldShowLeftPanel = !finderWindows.isEmpty && (!overlayEnabled ? leftSpace >= 80 : true)
        let overlayHasBothSides = shouldShowLeftPanel && shouldShowRightPanel
        let overlayMaximumWidth = dockFrame.width * (overlayHasBothSides ? 0.46 : 0.78)
        var rightWidth = hasBottomBar
            ? min(rightDesiredWidth, max(180, rightSpace))
            : min(rightDesiredWidth, rightSpace)
        var leftWidth = shouldShowLeftPanel ? min(leftDesiredWidth, leftSpace) : 0
        if overlayEnabled {
            let availableDockWidth = max(0, dockFrame.width - 12)
            rightWidth = shouldShowRightPanel ? min(rightDesiredWidth, overlayMaximumWidth) : 0
            leftWidth = shouldShowLeftPanel ? min(leftDesiredWidth, overlayMaximumWidth) : 0
            let combinedWidth = rightWidth + leftWidth
            if combinedWidth > availableDockWidth, combinedWidth > 0 {
                let fitScale = availableDockWidth / combinedWidth
                rightWidth *= fitScale
                leftWidth *= fitScale
            }
        }
        if shouldShowRightPanel {
            setPanelFrameIfNeeded(NSRect(
                x: overlayEnabled
                    ? dockFrame.maxX - rightWidth - edgeInset
                    : min(dockFrame.maxX + gap, screenFrame.maxX - rightWidth - edgeInset),
                y: dockFrame.minY,
                width: rightWidth,
                height: DockCompanionSizing.panelHeight(for: baseHeight)
            ), animated: shouldAnimateDockPanel(panel), animationDuration: 0.2)
        } else {
            panel?.orderOut(nil)
        }

        if !shouldShowLeftPanel || leftWidth < 1 {
            dockFinderPanel?.orderOut(nil)
        } else {
            setPanelFrameIfNeeded(
                NSRect(
                    x: overlayEnabled
                        ? dockFrame.minX + edgeInset
                        : dockFrame.minX - gap - leftWidth,
                    y: dockFrame.minY,
                    width: leftWidth,
                    height: DockCompanionSizing.panelHeight(for: baseHeight)
                ),
                panel: dockFinderPanel,
                animated: shouldAnimateDockPanel(dockFinderPanel),
                animationDuration: 0.2
            )
        }
    }

    private func minimalTaskbarWidth() -> CGFloat {
        let scale = settings.taskbarHeight / SettingsStore.layoutReferenceTaskbarHeight
        let grouped = Dictionary(grouping: taskbarWindows, by: \.appKey)
        let idleCount = settings.displayedFavoriteApps.filter { grouped[$0.id] == nil }.count
        let widths = grouped.flatMap { appID, group -> [CGFloat] in
            if group.count == 1 || settings.singleIconAppIDs.contains(appID) { return [MinimalTaskbarSizing.iconSlotWidth * scale] }
            if settings.taskbarCollapseSameAppWindows && group.count >= 3 {
                return [minimalItemWidth("\(group[0].applicationName) (\(group.count))", scale: scale)]
            }
            return group.map { minimalItemWidth(TaskbarItemSizing.displayTitle($0.title, bundleIdentifier: $0.bundleIdentifier), scale: scale) }
        }
        let count = idleCount + widths.count + settings.favoriteFolders.count
        let insets = 2 * MinimalTaskbarSizing.edgeInset + 3 * MinimalTaskbarSizing.contentInset * scale
        let foldersWidth = CGFloat(settings.favoriteFolders.count) * MinimalTaskbarSizing.iconSlotWidth
        let itemsWidth = (CGFloat(idleCount) * MinimalTaskbarSizing.iconSlotWidth + foldersWidth) * scale + widths.reduce(0, +)
        let downloadsWidth = MinimalTaskbarSizing.downloadLaneWidth(
            taskWidths: windowProgress.downloads.map { task in
                TaskbarItemSizing.downloadWidth(title: task.download.filename, isComplete: task.download.isComplete,
                    mode: settings.taskbarItemWidthMode, fontSize: settings.taskbarItemFontSize, scale: scale)
            }, fontSize: settings.taskbarItemFontSize, scale: scale)
        let hasApps = idleCount + widths.count > 0
        // Separators: before folder+applications section (if any apps) + before Trash.
        let separatorCount = (hasApps ? 1 : 0) + 1
        let separatorWidth = CGFloat(separatorCount) * MinimalTaskbarSizing.separatorExtraSpacing * scale
        return insets + itemsWidth + downloadsWidth + separatorWidth
            + (CGFloat(max(0, count - 1)) * MinimalTaskbarSizing.itemSpacing
                + MinimalTaskbarSizing.utilitiesWidth) * scale
    }

    private func minimalItemWidth(_ title: String, scale: CGFloat) -> CGFloat {
        settings.taskbarWindowWidth(title: title, scale: scale)
    }

    private func taskbarDesiredWidth(
        for displayedWindows: [WindowModel],
        showsFavorites: Bool,
        showsControls: Bool
    ) -> CGFloat {
        let isDockCompanion = settings.layoutMode == .dockCompanion
        let dockHeight = isDockCompanion
            ? settings.dockCompanionHeight
            : DockCompanionSizing.baselineDockHeight
        let panelScale = isDockCompanion ? DockCompanionSizing.scale(for: dockHeight) : 1
        let preferredItemWidth = isDockCompanion
            ? DockCompanionSizing.preferredItemWidth(for: dockHeight)
            : 174
        let shelfApps = isDockCompanion ? settings.favoriteApps : settings.displayedFavoriteApps
        let favoriteWidth: CGFloat
        if !showsFavorites {
            favoriteWidth = 0
        } else if isDockCompanion {
            favoriteWidth = shelfApps.isEmpty ? 0
                : CGFloat(shelfApps.count) * 32
                    + CGFloat(max(shelfApps.count - 1, 0)) * 2 + 14
        } else {
            favoriteWidth = TaskbarFavoriteLaneLayout.contentWidth(
                appCount: shelfApps.count,
                folderCount: showsControls ? settings.favoriteFolders.count : 0,
                showsTrash: showsControls,
                showsApplications: showsControls && settings.layoutMode == .taskbar) + 5
        }
        let recentApplicationWidth: CGFloat = showsFavorites || isDockCompanion || !showsControls
            ? 0 : 40
        let resolvedShowsControls = showsControls && (!isDockCompanion || settings.dockCompanionShowsBottomBar)
        let controlsAndPadding: CGFloat
        if isDockCompanion {
            if showsControls {
                controlsAndPadding = (settings.dockCompanionShowsBottomBar ? 48 : 8) * panelScale
            } else {
                controlsAndPadding = 0
            }
        } else {
            controlsAndPadding = (resolvedShowsControls ? 48 : 16) * panelScale
                + favoriteWidth + recentApplicationWidth
        }
        let spacing = isDockCompanion ? DockCompanionSizing.itemSpacing(for: dockHeight) : 4
        let displayCount = isDockCompanion
            ? FusionDisplayPolicy.displayCount(
                appKeys: displayedWindows.map(\.appKey),
                collapseThreshold: settings.dockCompanionCollapseThreshold
            )
            : settings.taskbarCollapseSameAppWindows
                ? FusionDisplayPolicy.displayCount(
                    appKeys: displayedWindows.map(\.appKey), collapseThreshold: 3)
                : displayedWindows.count
        let itemSpacing = CGFloat(max(displayCount - 1, 0)) * spacing
        if !permissionService.isTrusted { return 600 }
        if displayCount == 0 { return resolvedShowsControls ? controlsAndPadding : 0 }
        return CGFloat(displayCount) * preferredItemWidth + itemSpacing + controlsAndPadding
    }

    private func stabilizedDockFrame(for observed: DockGeometrySnapshot) -> CGRect {
        if stableDockGeometry == nil {
            if !observed.isMagnified {
                stableDockGeometry = observed
            }
            return observed.frame
        }
        guard let stableDockGeometry else { return observed.frame }

        if observed.isMagnified {
            return stableDockGeometry.frame
        }
        if observed.layoutSignature == stableDockGeometry.layoutSignature {
            pendingDockGeometry = nil
            pendingDockGeometrySince = nil
            return stableDockGeometry.frame
        }

        if pendingDockGeometry?.layoutSignature != observed.layoutSignature {
            pendingDockGeometry = observed
            pendingDockGeometrySince = Date()
            return stableDockGeometry.frame
        }
        pendingDockGeometry = observed
        guard let pendingDockGeometrySince,
              Date().timeIntervalSince(pendingDockGeometrySince) >= 1.5 else {
            return stableDockGeometry.frame
        }

        self.stableDockGeometry = observed
        pendingDockGeometry = nil
        self.pendingDockGeometrySince = nil
        return observed.frame
    }

    private func setPanelFrameIfNeeded(
        _ frame: NSRect,
        panel targetPanel: NSPanel? = nil,
        animated: Bool = false,
        animationDuration: TimeInterval = 0.16,
        animationTimingFunction: CAMediaTimingFunction? = nil
    ) {
        guard let panel = targetPanel ?? panel else { return }
        let current = panel.frame
        let unchanged = abs(current.minX - frame.minX) < 0.5 &&
            abs(current.minY - frame.minY) < 0.5 &&
            abs(current.width - frame.width) < 0.5 &&
            abs(current.height - frame.height) < 0.5
        guard !unchanged else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animationDuration
                context.timingFunction = animationTimingFunction ?? CAMediaTimingFunction(name: .easeOut)
                context.allowsImplicitAnimation = true
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    private func shouldAnimateDockPanel(_ panel: NSPanel?) -> Bool {
        guard let panel else { return false }
        return panel.isVisible && panel.frame.width > 4 && panel.frame.height > 4
    }

    private var dockCompanionWindows: [WindowModel] {
        let countsByApp = Dictionary(grouping: windows, by: \.appKey).mapValues(\.count)
        let availableAppKeys = Set(countsByApp.keys)
        let recentIDs: Set<String>
        if settings.dockCompanionShowsRecentWindows {
            let candidates = windows.map { window in
                FusionDisplayPolicy.Candidate(
                    id: window.id,
                    appKey: window.appKey,
                    isFocused: window.isFocused,
                    isAllowedOnRight: settings.dockCompanionSide(
                        for: window.appKey, availableAppKeys: availableAppKeys
                    ) == .right
                )
            }
            recentIDs = FusionDisplayPolicy.recentWindowIDs(
                from: candidates,
                focusedAt: recentWindowFocusDates,
                minimumWindowCount: settings.dockCompanionMinimumWindowCount,
                now: Date()
            )
        } else {
            recentIDs = []
        }
        return windows.filter {
            let isFinder = $0.bundleIdentifier == "com.apple.finder" && !$0.isTrashWindow
            guard isFinder || $0.isTrashWindow || countsByApp[$0.appKey, default: 0] >= settings.dockCompanionMinimumWindowCount
                    || recentIDs.contains($0.id) else {
                return false
            }
            return settings.dockCompanionSide(
                for: $0.appKey,
                availableAppKeys: availableAppKeys
            ) != .hidden
        }
    }

    private var finderWindows: [WindowModel] {
        let availableAppKeys = Set(windows.map(\.appKey))
        return dockCompanionWindows.filter {
            settings.dockCompanionSide(for: $0.appKey, availableAppKeys: availableAppKeys) == .left
        }
    }

    private var otherWindows: [WindowModel] {
        let availableAppKeys = Set(windows.map(\.appKey))
        return dockCompanionWindows.filter {
            settings.dockCompanionSide(for: $0.appKey, availableAppKeys: availableAppKeys) == .right
        }
    }

    private func synchronizeMinimizeShortcut() {
        let enabled = UserDefaults.standard.object(forKey: "taskdock.optionDEnabledV1") as? Bool ?? true
        let shortcut = MinimizeShortcutSettings.current()
        let identifier = "\(shortcut.keyCode):\(shortcut.modifiers)"
        guard enabled != minimizeShortcutEnabled || identifier != registeredMinimizeShortcut else { return }
        minimizeShortcutEnabled = enabled
        registeredMinimizeShortcut = identifier
        if enabled { _ = minimizeHotKeyMonitor?.start(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) } else { minimizeHotKeyMonitor?.stop() }
    }

    private func synchronizeLayoutSwitchShortcut() {
        let enabled = UserDefaults.standard.object(forKey: SettingsStore.layoutSwitchShortcutEnabledKey) as? Bool ?? true
        let shortcut = LayoutSwitchShortcutSettings.current()
        let identifier = enabled ? "\(shortcut.keyCode):\(shortcut.modifiers)" : nil
        guard identifier != registeredLayoutSwitchShortcut else { return }
        registeredLayoutSwitchShortcut = identifier
        if enabled {
            _ = layoutSwitchHotKeyMonitor?.start(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers)
        } else {
            layoutSwitchHotKeyMonitor?.stop()
        }
    }

    private func refresh() {
        synchronizeFullscreenVisibility()
        synchronizeMinimizeShortcut()
        synchronizeLayoutSwitchShortcut()
        // Avoid a full AX scan competing with the brief window animation.
        if windowService.isAnimatingWindowAvoidance { return }
        if recentAppPopoverState.isPresented || favoriteFolderPopoverState.isPresented { return }
        if isHiddenInDock { setOptionShortcutsVisible(false) }
        // Focus notifications can arrive during a drag even while the timer is paused.
        // Do not enumerate windows or resize the panel until the gesture has settled.
        if let pauseUntil = reorderRefreshPauseUntil, pauseUntil > Date() { return }
        synchronizeSystemDockVisibility()
        syncAppFocusObservers()
        let refreshedWindows = windowService.enumerateWindows(
            excludingPID: ProcessInfo.processInfo.processIdentifier,
            showHiddenApps: settings.showHiddenApps,
            taskbarHiddenPIDs: taskbarHiddenPIDs,
            blacklistedAppKeys: settings.blacklistedAppKeys,
            blockedWindowRules: settings.blockedWindowRules,
            finderTabsAsWindows: settings.finderTabsAsWindows
        )
        // Some apps omit a minimized window from AXWindows. A closed WeChat
        // window must not be kept as a minimized task merely because the app
        // process remains running.
        let refreshedIDs = Set(refreshedWindows.map(\.id))
        let refreshedWeChatPIDs = Set(refreshedWindows.filter {
            $0.bundleIdentifier == "com.tencent.xinWeChat"
        }.map(\.pid))
        let retainedWindows = windows.filter {
            // Finder publishes its minimized windows in AXWindows, but may stop
            // publishing their old tab elements. Retaining those stale rows adds
            // a second copy beside the current minimized window.
            guard $0.bundleIdentifier != "com.apple.finder",
                  !refreshedIDs.contains($0.id),
                  let app = NSRunningApplication(processIdentifier: $0.pid) else { return false }
            // A past minimize click is not evidence that a window still exists:
            // it may have been restored externally and then closed with Command-W.
            if $0.bundleIdentifier == "com.tencent.xinWeChat" {
                return !refreshedWeChatPIDs.contains($0.pid) && windowService.isMinimized($0)
            }
            return (taskbarHiddenPIDs.contains($0.pid) && app.isHidden) ||
                windowService.isMinimized($0)
        }.map { window in
            return WindowModel(
                id: window.id, nativeWindowID: window.nativeWindowID, pid: window.pid,
                bundleIdentifier: window.bundleIdentifier, applicationName: window.applicationName,
                applicationIcon: window.applicationIcon, rawTitle: window.rawTitle, title: window.title,
                accessibilityRole: window.accessibilityRole, accessibilitySubrole: window.accessibilitySubrole,
                isMinimized: true, isFocused: false,
                isMain: window.isMain,
                axWindow: window.axWindow, finderTab: window.finderTab, isTrashWindow: window.isTrashWindow
            )
        }
        let updatedWindows = refreshedWindows + retainedWindows
        updateDelayedTaskItems(updatedWindows)
        windows = updatedWindows
        observeWindowLifecycles(windows)
        synchronizeBulkVisibilityState()
        updateRecentWindowFocus()
        refreshRecentApplications()
        refreshFavoriteBadgesIfNeeded()
        if settings.layoutMode.isTaskbar { trashStatus.refresh() }
        if settings.layoutMode.isTaskbar {
            settings.reconcileTaskbarOrder(with: taskbarWindows)
            if settings.layoutMode == .minimal {
                settings.reconcileMinimalAppOrder(with: settings.orderedWindows(taskbarWindows).map(\.appKey))
            }
        } else {
            settings.reconcileAppOrder(with: windows.map(\.appKey))
        }
        synchronizeHotKeys()
        reposition()
        let signature = windowRenderSignature(isTrusted: permissionService.isTrusted)
        let contentChanged = signature != lastRenderedWindowSignature
        updateWindowSpaceReservations(force: contentChanged)
        if contentChanged {
            lastRenderedWindowSignature = signature
            redrawPanels()
        }
        synchronizePanelVisibility()
    }

    private func synchronizePanelVisibility() {
        guard !isHiddenInDock, !isSuppressedForFullscreen, hasLicenseAccess else {
            panel?.orderOut(nil)
            dockFinderPanel?.orderOut(nil)
            return
        }
        if settings.layoutMode != .dockCompanion || settings.dockCompanionShowsBottomBar || !otherWindows.isEmpty {
            if panel?.isVisible != true { panel?.orderFrontRegardless() }
        } else {
            panel?.orderOut(nil)
        }
        if settings.layoutMode == .dockCompanion, !finderWindows.isEmpty {
            if dockFinderPanel?.isVisible != true { dockFinderPanel?.orderFrontRegardless() }
        } else {
            dockFinderPanel?.orderOut(nil)
        }
    }

    private func requestPermission() { permissionService.requestAccess(); refresh() }
    private func select(_ window: WindowModel) {
        if settings.layoutMode.isTaskbar {
            toggleTaskbarWindow(window, animate: true)
            return
        }
        _ = windowService.toggle(window)
        refreshAfterWindowAction()
    }

    private func toggleTaskbarWindow(_ window: WindowModel, animate: Bool) {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else { return }
        let isWeChat = window.bundleIdentifier == "com.tencent.xinWeChat"
        let isMultiWindowApp = Set(windows.filter { $0.pid == window.pid }.map(\.nativeWindowID)).count > 1
        let needsWindowMinimization = isWeChat || isMultiWindowApp ||
            window.bundleIdentifier == "com.microsoft.Excel" ||
            window.bundleIdentifier == "com.apple.finder"
        if app.isHidden {
            taskbarHiddenPIDs.remove(window.pid)
            let activated = windowService.activate(window)
            if !activated && window.bundleIdentifier != "com.apple.finder" { reopenIfNoWindowAppears(app) }
        } else if !windowService.isMinimized(window) &&
                    (isWeChat ? window.isFocused : windowService.isCurrentlyFocused(window)) {
            // Prefer real window minimization for every app, including single-window
            // apps. App hiding has no native window-collapse animation.
            if !windowService.minimize(window) && !needsWindowMinimization {
                let frame = animate ? windowService.frame(of: window) : nil
                let target = NSEvent.mouseLocation
                if app.hide() {
                    taskbarHiddenPIDs.insert(window.pid)
                    if animate, panel?.frame.contains(target) == true {
                        collapseAnimator.collapse(window: window, from: frame, toward: target)
                    }
                }
            }
        } else {
            taskbarHiddenPIDs.remove(window.pid)
            let activated = windowService.activate(window)
            if !activated && window.bundleIdentifier != "com.apple.finder" { reopenIfNoWindowAppears(app) }
        }
        refreshAfterWindowAction()
    }

    private func reopenIfNoWindowAppears(_ app: NSRunningApplication) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self, weak app] in
            guard let self, let app, !app.isTerminated,
                  !app.isHidden, !self.windowService.hasOnscreenWindow(for: app.processIdentifier) else { return }
            _ = self.windowService.reopenApplication(app)
            self.refreshAfterWindowAction()
        }
    }

    private func setOptionShortcutsVisible(_ visible: Bool) {
        let shouldShow = visible && !isHiddenInDock && hasLicenseAccess && permissionService.isTrusted
        let windowIndices = shouldShow ? registeredOptionShortcuts.windows : []
        let favoriteIndices = shouldShow ? registeredOptionShortcuts.favorites : []
        if settings.activeTaskbarShortcutIndices != windowIndices {
            settings.activeTaskbarShortcutIndices = windowIndices
        }
        if settings.activeFavoriteShortcutIndices != favoriteIndices {
            settings.activeFavoriteShortcutIndices = favoriteIndices
        }
    }

    private func synchronizeHotKeys() {
        guard !isHiddenInDock,
              hasLicenseAccess,
              permissionService.isTrusted else {
            stopRegisteredHotKeys()
            setOptionShortcutsVisible(false)
            return
        }
        let isCompanion = settings.layoutMode == .dockCompanion
        let isMinimal = settings.layoutMode == .minimal
        let windowCount: Int
        let favoriteCount: Int
        if isMinimal {
            windowCount = 0
            favoriteCount = min(
                settings.minimalShortcutTargets(windows: taskbarWindows).count,
                OptionWindowHotKeyMonitor.favoriteShortcutLabels.count
            )
        } else {
            windowCount = min(
                isCompanion ? fusionShortcutWindows(for: otherWindows).count : taskbarWindows.count,
                isCompanion ? 5 : OptionWindowHotKeyMonitor.windowShortcutLabels.count
            )
            favoriteCount = min(
                isCompanion ? fusionShortcutWindows(for: finderWindows).count : settings.displayedFavoriteApps.count,
                isCompanion ? 8 : OptionWindowHotKeyMonitor.favoriteShortcutLabels.count
            )
        }
        guard windowCount != registeredWindowCount
                || favoriteCount != registeredFavoriteCount
                || settings.layoutMode != registeredShortcutMode else { return }
        registeredOptionShortcuts = optionHotKeyMonitor?.start(
            windowCount: windowCount,
            favoriteCount: favoriteCount
        ) ?? .init()
        registeredWindowCount = windowCount
        registeredFavoriteCount = favoriteCount
        registeredShortcutMode = settings.layoutMode
        if shortcutMonitor?.isOptionShortcutActive == true {
            setOptionShortcutsVisible(true)
        }
    }

    private func stopRegisteredHotKeys() {
        optionHotKeyMonitor?.stop()
        registeredOptionShortcuts = .init()
        registeredWindowCount = -1
        registeredFavoriteCount = -1
        registeredShortcutMode = nil
    }

    private func openShortcutWindow(_ index: Int) {
        guard !isHiddenInDock,
              registeredOptionShortcuts.windows.contains(index) else { return }
        let ordered = settings.layoutMode == .dockCompanion
            ? fusionShortcutWindows(for: otherWindows)
            : settings.orderedWindows(taskbarWindows)
        guard ordered.indices.contains(index - 1) else { return }
        performTrialAction { select(ordered[index - 1]) }
    }

    private func openShortcutFavorite(_ index: Int) {
        guard !isHiddenInDock,
              registeredOptionShortcuts.favorites.contains(index),
              index > 0 else { return }
        if settings.layoutMode == .dockCompanion {
            let ordered = fusionShortcutWindows(for: finderWindows)
            guard ordered.indices.contains(index - 1) else { return }
            performTrialAction { select(ordered[index - 1]) }
            return
        }
        if settings.layoutMode == .minimal {
            let targets = settings.minimalShortcutTargets(windows: taskbarWindows)
            guard targets.indices.contains(index - 1) else { return }
            switch targets[index - 1] {
            case .window(let window):
                performTrialAction { select(window) }
            case .folder(let folder):
                performTrialAction { NSWorkspace.shared.open(folder.url) }
            case .favorite(let favorite):
                let focusedWindow = taskbarWindows.first { window in
                    windowService.isCurrentlyFocused(window) && (
                        favorite.bundleIdentifier.map { $0 == window.bundleIdentifier } ?? false ||
                        favorite.bundleIdentifier == nil && window.applicationName == favorite.applicationName
                    )
                }
                performTrialAction {
                    if let focusedWindow {
                        select(focusedWindow)
                    } else {
                        openFavorite(favorite)
                    }
                }
            }
            return
        }
        let shelfApps = settings.displayedFavoriteApps
        guard shelfApps.indices.contains(index - 1) else { return }
        let favorite = shelfApps[index - 1]
        let focusedWindow = taskbarWindows.first { window in
            windowService.isCurrentlyFocused(window) && (
                favorite.bundleIdentifier.map { $0 == window.bundleIdentifier } ?? false ||
                favorite.bundleIdentifier == nil && window.applicationName == favorite.applicationName
            )
        }
        performTrialAction {
            if let focusedWindow {
                select(focusedWindow)
            } else {
                openFavorite(favorite)
            }
        }
    }
    private func toggleAllAppVisibility() {
        synchronizeBulkVisibilityState()
        let visiblePIDs = windowService.onscreenApplicationPIDs()
        let hasVisibleWindows = NSWorkspace.shared.runningApplications.contains {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier &&
                $0.activationPolicy == .regular && !$0.isHidden && !$0.isTerminated &&
                visiblePIDs.contains($0.processIdentifier)
        }
        if bulkVisibility.shouldRestore(hasVisibleWindows: hasVisibleWindows) {
            let restoredPIDs = bulkVisibility.hiddenPIDs
            bulkVisibility.restore()
            taskbarHiddenPIDs.subtract(restoredPIDs)
        } else {
            bulkVisibility.hide()
            taskbarHiddenPIDs.formUnion(bulkVisibility.hiddenPIDs)
        }
        refreshAfterWindowAction()
    }

    private func synchronizeBulkVisibilityState() {
        bulkVisibility.synchronize()
        taskbarHiddenPIDs = taskbarHiddenPIDs.filter {
            NSRunningApplication(processIdentifier: $0)?.isHidden == true
        }
        taskbarHiddenPIDs.formUnion(bulkVisibility.hiddenPIDs)
    }

    private var delayedTaskFirstSeen: [String: Date] = [:]

    private var taskbarWindows: [WindowModel] {
        windows.filter { !$0.isTrashWindow && delayedTaskFirstSeen[$0.id] == nil }
    }

    private func updateDelayedTaskItems(_ scannedWindows: [WindowModel], now: Date = Date()) {
        let qualifyingIDs = Set(scannedWindows.filter { window in
            window.bundleIdentifier == "com.tencent.xinWeChat" &&
                DelayedTaskItemPolicy.matchesWeChatViewer(title: window.rawTitle)
        }.map(\.id))
        delayedTaskFirstSeen = DelayedTaskItemPolicy.pendingWindows(qualifyingIDs,
            previouslySeen: Set(windows.map(\.id)), pending: delayedTaskFirstSeen, now: now)
    }

    private var preferredTrashWindow: WindowModel? {
        let trashWindows = windows.filter(\.isTrashWindow)
        return trashWindows.first(where: \.isFocused)
            ?? trashWindows.first(where: { !$0.isMinimized }) ?? trashWindows.first
    }

    private func openTrash() {
        if let existing = preferredTrashWindow, windowService.toggle(existing) {
            refreshAfterWindowAction()
            return
        }
        let trashURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".Trash", isDirectory: true)
        NSWorkspace.shared.open(trashURL)
    }

    private func emptyTrash() {
        guard trashStatus.isFull else { return }
        let alert = NSAlert()
        alert.messageText = "清空废纸篓？"
        alert.informativeText = "清空后，废纸篓中的文件将无法从这里恢复。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "清空废纸篓")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        TrashActions.empty { [weak self] error in
            if let error { self?.showTrashActionError(error) }
            self?.trashStatus.refresh(force: true)
        }
    }

    private func restoreLatestTrashItem() {
        TrashActions.restoreLatest { [weak self] error in
            if let error { self?.showTrashActionError(error) }
            self?.trashStatus.refresh(force: true)
        }
    }

    private func showTrashActionError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "废纸篓操作未完成"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        let needsFullDiskAccess = (error as NSError).domain == "TaskDock.Trash"
            && (error as NSError).code == 1
        if needsFullDiskAccess { alert.addButton(withTitle: "打开完全磁盘访问设置") }
        alert.addButton(withTitle: needsFullDiskAccess ? "稍后" : "好")
        let result = alert.runModal()
        if needsFullDiskAccess, result == .alertFirstButtonReturn,
           let settingsURL = URL(string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(settingsURL)
        }
    }
    private func showAppWindows(for window: WindowModel) {
        windowService.showAllWindows(for: window.pid, from: windows.filter { $0.isTrashWindow == window.isTrashWindow })
        refresh()
    }
    private func blockWindowType(_ window: WindowModel) {
        settings.blockWindowType(for: window)
        refresh()
    }
    private func close(_ window: WindowModel) {
        _ = windowService.close(window)
        refresh()
    }
    private func closeGroup(_ windows: [WindowModel]) {
        // Use a snapshot so refreshing the window list cannot skip remaining members.
        for window in windows { _ = windowService.close(window) }
        refresh()
    }
    private func openFavorite(_ favorite: FavoriteApp) {
        if favorite.bundleIdentifier == "com.apple.finder", preferredTrashWindow?.isFocused == true {
            if let window = taskbarWindows.first(where: { $0.bundleIdentifier == "com.apple.finder" }) {
                _ = windowService.activate(window)
            } else {
                NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
            }
            refreshAfterWindowAction()
            return
        }
        let runningApp = NSWorkspace.shared.runningApplications.first { app in
            if let bundleIdentifier = favorite.bundleIdentifier,
               app.bundleIdentifier == bundleIdentifier { return true }
            guard let bundlePath = favorite.bundlePath else { return false }
            return app.bundleURL?.path == bundlePath
        }
        if let runningApp {
            if windowService.reopenApplication(runningApp), let recent = recentApp(for: runningApp) {
                settings.recordRecentApp(recent)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, weak runningApp] in
                guard let self, let runningApp else { return }
                _ = self.windowService.activateApplication(runningApp)
            }
            return
        }

        let applicationURL = favorite.bundleIdentifier.flatMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        } ?? favorite.bundlePath.map(URL.init(fileURLWithPath:))
        guard let applicationURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(
            at: applicationURL,
            configuration: configuration
        )
    }
    private func openSettings() {
        let configurableWindows = windowService.enumerateWindows(
            excludingPID: ProcessInfo.processInfo.processIdentifier,
            showHiddenApps: true,
            blacklistedAppKeys: [],
            blockedWindowRules: []
        )
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(
                settings: settings,
                windows: configurableWindows,
                license: license,
                onOpenLicense: onOpenLicense,
                onChanged: { [weak self] in
                    guard let self else { return }
                    self.pendingLayoutRefreshToken = nil
                    self.settingsRefreshPauseUntil = nil
                    if self.shortcutMonitor?.isOptionShortcutActive == true {
                        self.setOptionShortcutsVisible(true)
                    }
                    self.lastRenderedWindowSignature = ""
                    self.pollDockFavorites(force: true)
                    self.refresh()
                },
                onVisualChanged: { [weak self] in self?.refreshVisualSettings() },
                onLayoutChanged: { [weak self] in self?.refreshLayoutSettings() }
            )
        }
        settingsWindowController?.update(windows: configurableWindows)
        settingsWindowController?.show()
    }

    private func automaticRefresh() {
        synchronizeFullscreenVisibility()
        let now = Date()
        // Leave the main thread free of periodic AX work while the icon is moving.
        if settings.layoutMode == .minimal, now < minimalHoverMotionUntil { return }
        pollDockFavorites()
        if recentAppPopoverState.isPresented || favoriteFolderPopoverState.isPresented { return }
        if let pauseUntil = settingsRefreshPauseUntil, pauseUntil > now { return }
        if let pauseUntil = reorderRefreshPauseUntil, pauseUntil > now { return }
        if settings.layoutMode.isTaskbar,
           settings.favoriteMagnificationEnabled {
            if let activeUntil = favoriteHoverActiveUntil, activeUntil > now { return }
            if let pauseUntil = favoriteHoverRefreshPauseUntil, pauseUntil > now { return }
        }
        reorderRefreshPauseUntil = nil
        favoriteHoverActiveUntil = nil
        favoriteHoverRefreshPauseUntil = nil
        refresh()
    }

    private func synchronizeFullscreenVisibility(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastFullscreenVisibilityCheckAt) >= 0.25 else { return }
        lastFullscreenVisibilityCheckAt = now
        let screen = panel?.screen ?? NSScreen.screens.first
        let shouldSuppress = FullscreenPresentationDetector.isCoveringTaskbarScreen(
            excludingPID: ProcessInfo.processInfo.processIdentifier, screen: screen
        )
        guard shouldSuppress != isSuppressedForFullscreen else { return }
        isSuppressedForFullscreen = shouldSuppress
        if shouldSuppress {
            recentAppPopoverState.isPresented = false
            favoriteFolderPopoverState.dismiss()
            setOptionShortcutsVisible(false)
        }
        synchronizePanelVisibility()
    }

    private func pollDockFavorites(force: Bool = false) {
        guard settings.dockFavoritesSyncEnabled else {
            lastDockFavoritesSnapshot = nil
            settings.replaceDockTransientApps([])
            return
        }
        if pendingDockFavoritesPush != nil && !force { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastDockFavoritesPollAt) >= 2 else { return }
        lastDockFavoritesPollAt = now
        do {
            let snapshot = try dockFavoritesSync.read()
            let transientApps = dockFavoritesSync.visibleUnpinnedApps(pinnedApps: snapshot.apps)
            let transientChanged = transientApps.map { $0 != settings.dockTransientApps } ?? false
            if force || snapshot != lastDockFavoritesSnapshot || transientChanged {
                lastDockFavoritesSnapshot = snapshot
                settings.replaceFavoritesFromDock(apps: snapshot.apps, folders: snapshot.folders)
                if let transientApps { settings.replaceDockTransientApps(transientApps) }
                refreshRecentApplications()
                synchronizeHotKeys()
                reposition()
                redrawPanels()
            }
            settings.dockFavoritesSyncError = nil
        } catch {
            settings.dockFavoritesSyncError = error.localizedDescription
        }
    }

    private func scheduleFavoritesPush() {
        pendingDockFavoritesPush?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingDockFavoritesPush = nil
            self?.pushFavoritesToDock()
        }
        pendingDockFavoritesPush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func pushFavoritesToDock() {
        guard settings.dockFavoritesSyncEnabled else { return }
        do {
            let desired = DockFavoritesSyncService.Snapshot(
                apps: settings.favoriteApps,
                folders: settings.favoriteFolders
            )
            let actual = try dockFavoritesSync.write(desired)
            lastDockFavoritesSnapshot = actual
            lastDockFavoritesPollAt = Date()
            settings.replaceFavoritesFromDock(apps: actual.apps, folders: actual.folders)
            settings.dockFavoritesSyncError = nil
            reposition()
            redrawPanels()
        } catch {
            pollDockFavorites(force: true)
            settings.dockFavoritesSyncError = error.localizedDescription
        }
    }

    private func redrawPanels() {
        let primaryWindows = settings.layoutMode == .dockCompanion ? otherWindows : taskbarWindows
        hostingView?.rootView = makeTaskbarView(
            windows: primaryWindows,
            showsFavorites: settings.layoutMode != .dockCompanion,
            showsControls: true,
            showsEmptyState: settings.layoutMode != .dockCompanion
        )
        dockFinderHostingView?.rootView = makeTaskbarView(
            windows: finderWindows,
            showsFavorites: false,
            showsControls: false,
            showsEmptyState: false
        )
    }

    private func refreshVisualSettings() {
        settingsRefreshPauseUntil = Date().addingTimeInterval(0.4)
        redrawPanels()
    }

    private func refreshLayoutSettings() {
        settingsRefreshPauseUntil = Date().addingTimeInterval(0.45)
        reposition()
        redrawPanels()
        let token = UUID()
        pendingLayoutRefreshToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.pendingLayoutRefreshToken == token else { return }
            self.pendingLayoutRefreshToken = nil
            self.settingsRefreshPauseUntil = nil
            self.refresh()
        }
    }

    private func setFavoriteHoverActivity(_ isActive: Bool) {
        // AX enumeration can block the main thread long enough to interrupt the Dock wave.
        // Remain paused while the pointer rests on the icons, and briefly after
        // it exits. The active deadline recovers if macOS misses mouseExited.
        let now = Date()
        if isActive {
            favoriteHoverActiveUntil = now.addingTimeInterval(10)
            favoriteHoverRefreshPauseUntil = nil
        } else {
            favoriteHoverActiveUntil = nil
            favoriteHoverRefreshPauseUntil = now.addingTimeInterval(1.5)
        }
    }

    private func setAppReordering(_ isDragging: Bool) {
        if isDragging {
            // Keep the SwiftUI root intact while the reorder gesture is active.
            // The deadline also recovers automatically when a drag is cancelled outside TaskDock.
            reorderRefreshPauseUntil = Date().addingTimeInterval(10)
        } else {
            reorderRefreshPauseUntil = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.refresh()
            }
        }
    }

    private func refreshAfterWindowAction() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.refresh()
        }
    }

    private func hideInDock() {
        setOptionShortcutsVisible(false)
        stopRegisteredHotKeys()
        isHiddenInDock = true
        synchronizeSystemDockVisibility()
        dockRestoreAvailableAt = Date().addingTimeInterval(0.8)
        settingsWindowController?.hide()
        windowService.clearWindowSpaceReservations(restore: true, windows: windows)
        NSApp.setActivationPolicy(.regular)
        panel?.orderOut(nil)
        dockFinderPanel?.orderOut(nil)
    }

    private func synchronizeSystemDockVisibility() {
        let reserve = usesNativeDockReservation
        if settings.layoutMode.isTaskbar {
            panel?.level = taskbarPanelLevel
            dockFinderPanel?.level = taskbarPanelLevel
        }
        if reserve && !nativeReservationWasActive {
            windowService.clearWindowSpaceReservations(restore: true, windows: windows)
        }
        nativeReservationWasActive = reserve
        if isHiddenInDock {
            systemDockVisibility.synchronize(hidden: false, accessAllowed: hasLicenseAccess)
        } else if reserve {
            let screen = panel?.screen ?? NSScreen.screens.first
            let inset = screen.map { $0.visibleFrame.minY - $0.frame.minY }
            let target = settings.taskbarHeight + 6
            systemDockVisibility.synchronizeReservation(height: target, measuredInset: inset)
            let status = "目标 \(Int(target)) pt · 系统当前预留 \(Int((inset ?? 0).rounded())) pt"
            if UserDefaults.standard.string(forKey: NativeDockReservationSettings.statusKey) != status {
                UserDefaults.standard.set(status, forKey: NativeDockReservationSettings.statusKey)
            }
        } else {
            systemDockVisibility.synchronize(
                hidden: settings.layoutMode.isTaskbar, accessAllowed: hasLicenseAccess)
        }
    }

    private func licenseAccessChanged() {
        if !hasLicenseAccess {
            // Return control to the native Dock even while a drag or popover
            // temporarily pauses normal taskbar refreshes.
            for pid in taskbarHiddenPIDs {
                NSRunningApplication(processIdentifier: pid)?.unhide()
            }
            taskbarHiddenPIDs.removeAll()
            setOptionShortcutsVisible(false)
            stopRegisteredHotKeys()
            windowService.clearWindowSpaceReservations(restore: true, windows: windows)
            lastReservationContext = nil
            panel?.orderOut(nil)
            dockFinderPanel?.orderOut(nil)
        }
        synchronizeSystemDockVisibility()
        lastRenderedWindowSignature = ""
        refresh()
        if !hasLicenseAccess { onOpenLicense() }
    }

    private func toggleTaskbarVisibility() {
        if isHiddenInDock {
            dockRestoreAvailableAt = .distantPast
            restoreFromDock()
        } else {
            hideInDock()
        }
    }

    private func windowRenderSignature(isTrusted: Bool) -> String {
        let windowState = windows.map {
            "\($0.id)|\($0.appKey)|\($0.title)|\($0.isMinimized)|\($0.isFocused)|\($0.isMain)"
        }.joined(separator: "\u{1F}")
        let pendingState = delayedTaskFirstSeen.keys.sorted().joined(separator: ",")
        let recentState = recentApplications.map(\.id).joined(separator: "\u{1F}")
        let runningState = runningApplicationIDs.sorted().joined(separator: "\u{1F}")
        let fusionState = settings.layoutMode == .dockCompanion
            ? dockCompanionWindows.map(\.id).joined(separator: "\u{1F}") : ""
        let minimalWidth = settings.layoutMode == .minimal ? minimalTaskbarWidth() : 0
        return "\(isTrusted)|\(settings.layoutMode.rawValue)|\(bulkVisibility.canRestore)|\(windowState)|\(recentState)|\(runningState)|\(fusionState)|\(minimalWidth)|\(minimalCanvasWidth ?? 0)|\(pendingState)"
    }

    private func updateRecentWindowFocus() {
        let now = Date()
        let liveIDs = Set(windows.map(\.id))
        recentWindowFocusDates = recentWindowFocusDates.filter {
            liveIDs.contains($0.key) && now.timeIntervalSince($0.value) <= FusionDisplayPolicy.recentLifetime
        }
        let focusedID = windows.first(where: \.isFocused)?.id
        if let focusedID {
            recentWindowFocusDates[focusedID] = now
        }
    }

    private func fusionShortcutWindows(for displayedWindows: [WindowModel]) -> [WindowModel] {
        let ordered = settings.orderedWindows(displayedWindows)
        let grouped = Dictionary(grouping: ordered, by: \.appKey)
        var seen = Set<String>()
        return ordered.compactMap { window in
            guard let group = grouped[window.appKey] else { return nil }
            if group.count >= settings.dockCompanionCollapseThreshold {
                guard seen.insert(window.appKey).inserted else { return nil }
                return group.first(where: \.isFocused) ?? group[0]
            }
            return window
        }
    }

    private func appKey(for application: NSRunningApplication) -> String? {
        guard application.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !application.isTerminated else { return nil }
        if let bundleIdentifier = application.bundleIdentifier, !bundleIdentifier.isEmpty {
            return bundleIdentifier
        }
        guard let name = application.localizedName, !name.isEmpty else { return nil }
        return "name:\(name)"
    }

    private func recentApp(for application: NSRunningApplication) -> FavoriteApp? {
        guard application.activationPolicy == .regular,
              let id = appKey(for: application),
              let name = application.localizedName else { return nil }
        guard !settings.blacklistedAppKeys.contains(id) else { return nil }
        return FavoriteApp(
            id: id,
            bundleIdentifier: application.bundleIdentifier,
            applicationName: name,
            bundlePath: application.bundleURL?.path
        )
    }

    private func seedRecentApplications() {
        let running = NSWorkspace.shared.runningApplications
            .sorted { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }
        for application in running {
            guard let recent = recentApp(for: application),
                  !settings.recentApps.contains(where: { $0.id == recent.id }) else { continue }
            settings.recordRecentApp(recent, openedAt: application.launchDate ?? .distantPast)
        }
        refreshRecentApplications()
    }

    private func refreshRecentApplications() {
        runningApplicationIDs = Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.compactMap(appKey(for:)))
        if recentAppPopoverState.runningApplicationIDs != runningApplicationIDs {
            recentAppPopoverState.runningApplicationIDs = runningApplicationIDs
        }
        let displayedIDs = Set(settings.favoriteApps.map(\.id) + settings.appGroupPins.map(\.id))
        recentApplications = RecentAppDisplayPolicy.visible(
            from: settings.recentAppsByClosingTime,
            excluding: { displayedIDs.contains($0.id) }
        )
    }

    private func refreshFavoriteBadgesIfNeeded() {
        guard settings.layoutMode.isTaskbar, !isHiddenInDock,
              permissionService.isTrusted, !settings.displayedFavoriteApps.isEmpty else {
            favoriteBadges.update([:])
            return
        }
        let now = Date()
        guard !badgePollInFlight,
              now.timeIntervalSince(lastBadgePollAt) >= 2,
              favoriteHoverActiveUntil.map({ $0 <= now }) ?? true,
              let dockPID = NSRunningApplication.runningApplications(
                  withBundleIdentifier: "com.apple.dock"
              ).first?.processIdentifier else { return }
        lastBadgePollAt = now
        badgePollInFlight = true
        let favorites = settings.displayedFavoriteApps
        badgePollQueue.async { [weak self] in
            let badges = DockBadgeService.badges(for: favorites, dockPID: dockPID)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.badgePollInFlight = false
                guard self.settings.layoutMode.isTaskbar, !self.isHiddenInDock else { return }
                self.favoriteBadges.update(badges)
            }
        }
    }

    private func pollWindowProgress() {
        guard settings.layoutMode.isTaskbar, !isHiddenInDock,
              permissionService.isTrusted, !progressPollInFlight else {
            if !settings.layoutMode.isTaskbar || isHiddenInDock { windowProgress.update([:]) }
            return
        }
        var seen = Set<String>()
        let candidates = windows.compactMap { window -> WindowProgressCandidate? in
            guard seen.insert(window.nativeWindowID).inserted else { return nil }
            return WindowProgressCandidate(
                id: window.nativeWindowID, pid: window.pid,
                bundleIdentifier: window.bundleIdentifier,
                isFocused: window.isFocused, window: window.axWindow
            )
        }
        progressPollInFlight = true
        let generation = progressPollGeneration
        let scanner = progressScanner
        progressPollQueue.async { [weak self] in
            let downloads = BrowserProgressStore().tasks()
            let progress = scanner.scan(candidates)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.progressPollGeneration == generation else { return }
                self.progressPollInFlight = false
                guard self.settings.layoutMode.isTaskbar, !self.isHiddenInDock else { return }
                let currentIDs = Set(self.windows.map(\.nativeWindowID))
                self.windowProgress.update(progress.filter { currentIDs.contains($0.key) })
                self.browserDownloads = downloads
                self.updateDownloads()
            }
        }
    }

    private func pollSafariDownloads() {
        guard settings.layoutMode.isTaskbar, !isHiddenInDock,
              permissionService.isTrusted, !safariPollInFlight else { return }
        if safariDownloads.isEmpty,
           NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty {
            return
        }
        safariPollInFlight = true
        let generation = progressPollGeneration
        safariPollQueue.async { [weak self] in
            let downloads = SafariDownloadStore().tasks()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.progressPollGeneration == generation else { return }
                self.safariPollInFlight = false
                guard self.settings.layoutMode.isTaskbar, !self.isHiddenInDock else { return }
                self.safariDownloads = downloads
                self.updateDownloads()
            }
        }
    }

    private func updateDownloads() {
        let oldWidth = settings.layoutMode == .minimal ? minimalTaskbarWidth() : nil
        windowProgress.updateDownloads(browserDownloads + safariDownloads)
        if let oldWidth, abs(minimalTaskbarWidth() - oldWidth) >= 0.5 {
            reposition()
            redrawPanels()
        }
    }

    private func quitRecentApp(_ recent: FavoriteApp) {
        let running = NSWorkspace.shared.runningApplications.filter {
            appKey(for: $0) == recent.id && !$0.isTerminated
        }
        guard !running.isEmpty else { return }
        var requested: Set<pid_t> = []
        for application in running {
            if application.terminate() { requested.insert(application.processIdentifier) }
        }
        recentQuitRequests[recent.id] = requested.isEmpty ? nil : requested
    }

    private func finishRecentQuit(for application: NSRunningApplication) {
        let pid = application.processIdentifier
        guard let (id, pending) = recentQuitRequests.first(where: { $0.value.contains(pid) }) else { return }
        let remaining = pending.subtracting([pid])
        recentQuitRequests[id] = remaining.isEmpty ? nil : remaining
        guard !NSWorkspace.shared.runningApplications.contains(where: {
            !$0.isTerminated && $0.processIdentifier != pid && appKey(for: $0) == id
        }) else { return }
        settings.removeRecentApp(id: id)
    }

    private func checkOverlappingWindowsOnDemand() {
        guard settings.removesOverlapOnOptionHold(in: settings.layoutMode), hasLicenseAccess, permissionService.isTrusted,
              !isHiddenInDock, !isSuppressedForFullscreen else { return }
        let latestWindows = windowService.enumerateWindows(
            excludingPID: ProcessInfo.processInfo.processIdentifier,
            showHiddenApps: settings.showHiddenApps,
            taskbarHiddenPIDs: taskbarHiddenPIDs,
            blacklistedAppKeys: settings.blacklistedAppKeys,
            blockedWindowRules: settings.blockedWindowRules,
            finderTabsAsWindows: settings.finderTabsAsWindows
        )
        checkWindowAvoidance(scannedWindows: latestWindows, manual: true)
        lastWindowAvoidanceCheckCompletedAt = Date()
    }

    private func checkWindowAvoidance(scannedWindows: [WindowModel]? = nil,
                                      manual: Bool = false) {
        let appearance = TaskbarOverlapAppearance.shared
        guard settings.layoutMode.isTaskbar, hasLicenseAccess, permissionService.isTrusted,
              !isHiddenInDock, !isSuppressedForFullscreen, let panel, panel.isVisible,
              let screen = panel.screen ?? NSScreen.screens.first,
              let desktopTop = NSScreen.screens.first?.frame.maxY else {
            appearance.update(overlaps: false, delay: 0)
            return
        }
        let inset: CGFloat = settings.layoutMode == .minimal
            ? MinimalTaskbarSizing.edgeInset + max(0, (panel.frame.width - minimalTaskbarWidth()) / 2)
            : settings.taskbarSideInset
        let bar = CGRect(x: panel.frame.minX + inset, y: panel.frame.minY + 4,
            width: max(0, panel.frame.width - 2 * inset), height: settings.taskbarHeight)
        let candidates = scannedWindows ?? windows
        appearance.update(overlaps: windowService.hasVisibleOverlap(candidates, panelFrame: bar,
            desktopTop: desktopTop), delay: StandardLayoutAvoidanceSettings.itemDarkeningDelay)
        guard (manual || (!usesNativeDockReservation && StandardLayoutAvoidanceSettings.isEnabled)),
              !windowService.isAnimatingWindowAvoidance else { return }
        guard manual || ((reorderRefreshPauseUntil.map({ $0 <= Date() }) ?? true)
            && (settingsRefreshPauseUntil.map({ $0 <= Date() }) ?? true)) else { return }
        windowService.adjustStandardLayoutsOnce(candidates, panelFrame: bar,
            screenFrame: screen.frame, visibleFrame: screen.visibleFrame,
            desktopTop: desktopTop, manual: manual)
    }

    private func updateWindowSpaceReservations(force: Bool) {
        guard let panel,
              let screen = panel.screen ?? NSScreen.screens.first else { return }
        let reservationPanelFrame: CGRect
        if settings.layoutMode == .dockCompanion,
           let finderPanel = dockFinderPanel,
           finderPanel.isVisible {
            let minX = min(panel.frame.minX, finderPanel.frame.minX)
            let maxX = max(panel.frame.maxX, finderPanel.frame.maxX)
            reservationPanelFrame = CGRect(
                x: minX,
                y: min(panel.frame.minY, finderPanel.frame.minY),
                width: maxX - minX,
                height: settings.dockCompanionHeight
            )
        } else {
            reservationPanelFrame = CGRect(
                x: panel.frame.minX,
                y: panel.frame.minY,
                width: panel.frame.width,
                height: settings.layoutMode == .dockCompanion ? settings.dockCompanionHeight : settings.taskbarHeight + 4
            )
        }
        let context = ReservationContext(
            panelFrame: reservationPanelFrame,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            enabled: !isHiddenInDock && !isSuppressedForFullscreen && hasLicenseAccess && panel.isVisible,
            layoutMode: settings.layoutMode
        )
        let now = Date()
        guard force || context != lastReservationContext
                || now.timeIntervalSince(lastReservationUpdateAt) >= 1.5 else { return }
        lastReservationContext = context
        lastReservationUpdateAt = now
        guard context.enabled else {
            windowService.clearWindowSpaceReservations(restore: true, windows: [])
            return
        }
        // The taskbar uses the settled-layout manager. This reservation path
        // remains active only for the native Dock companion layout.
        guard !settings.layoutMode.isTaskbar else { return }
        let reservationWindows = windowService.enumerateWindows(
            excludingPID: ProcessInfo.processInfo.processIdentifier,
            showHiddenApps: true,
            blacklistedAppKeys: [],
            blockedWindowRules: []
        )
        windowService.updateWindowSpaceReservations(
            for: reservationWindows,
            panelFrame: reservationPanelFrame,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            clearance: settings.layoutMode.isTaskbar ? 6 : 2,
            enabled: true
        )
    }

    private func syncAppFocusObservers(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastFocusObserverSyncAt) >= 5 else { return }
        lastFocusObserverSyncAt = now
        guard permissionService.isTrusted else {
            removeAllAppFocusObservers()
            nextFocusObserverAttemptAt.removeAll()
            return
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let currentPIDs = Set(NSWorkspace.shared.runningApplications
            .filter { $0.processIdentifier != ownPID && $0.activationPolicy == .regular }
            .map(\.processIdentifier))

        for pid in appFocusObservers.keys where !currentPIDs.contains(pid) {
            removeAppFocusObserver(for: pid)
        }
        nextFocusObserverAttemptAt = nextFocusObserverAttemptAt.filter { currentPIDs.contains($0.key) }

        for pid in currentPIDs where appFocusObservers[pid] == nil {
            guard nextFocusObserverAttemptAt[pid].map({ $0 <= now }) ?? true else { continue }
            // An app can briefly reject AXObserver registration while launching.
            // Retry later without blocking every 0.7-second taskbar refresh.
            nextFocusObserverAttemptAt[pid] = now.addingTimeInterval(10)
            var observer: AXObserver?
            guard AXObserverCreate(pid, Self.focusObserverCallback, &observer) == .success,
                  let observer else { continue }
            let application = AXUIElementCreateApplication(pid)
            let context = Unmanaged.passUnretained(self).toOpaque()
            let notifications = [
                kAXFocusedWindowChangedNotification,
                kAXMainWindowChangedNotification,
                kAXWindowMiniaturizedNotification,
                kAXWindowDeminiaturizedNotification
            ]
            var registered = false
            for notification in notifications {
                if AXObserverAddNotification(observer, application, notification as CFString, context) == .success {
                    registered = true
                }
            }
            guard registered else { continue }
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            appFocusObservers[pid] = AppFocusObserver(observer: observer, application: application)
            nextFocusObserverAttemptAt.removeValue(forKey: pid)
        }
    }

    private func observeWindowLifecycles(_ windows: [WindowModel]) {
        let context = Unmanaged.passUnretained(self).toOpaque()
        for window in windows {
            guard var entry = appFocusObservers[window.pid],
                  !entry.observedWindowIDs.contains(window.nativeWindowID) else { continue }
            let notifications = [kAXWindowMiniaturizedNotification,
                                 kAXWindowDeminiaturizedNotification,
                                 kAXUIElementDestroyedNotification]
            for notification in notifications {
                _ = AXObserverAddNotification(entry.observer, window.axWindow,
                    notification as CFString, context)
            }
            // Destruction is supported by normal window elements; do not repeatedly
            // retry unsupported notifications on every refresh.
            entry.observedWindowIDs.insert(window.nativeWindowID)
            appFocusObservers[window.pid] = entry
        }
    }

    private func removeAppFocusObserver(for pid: pid_t) {
        guard let entry = appFocusObservers.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(entry.observer), .commonModes)
    }

    private func removeAllAppFocusObservers() {
        for pid in Array(appFocusObservers.keys) {
            removeAppFocusObserver(for: pid)
        }
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        if notification.name == NSWorkspace.activeSpaceDidChangeNotification {
            synchronizeFullscreenVisibility(force: true)
            refresh()
            return
        }
        if notification.name == NSWorkspace.didLaunchApplicationNotification
            || notification.name == NSWorkspace.didTerminateApplicationNotification {
            syncAppFocusObservers(force: true)
        }
        if notification.name == NSWorkspace.didTerminateApplicationNotification,
           let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            if let recent = recentApp(for: application),
               !NSWorkspace.shared.runningApplications.contains(where: {
                   !$0.isTerminated && $0.processIdentifier != application.processIdentifier && appKey(for: $0) == recent.id
               }) {
                settings.recordRecentAppClosure(recent)
            }
            finishRecentQuit(for: application)
        }
        if notification.name == NSWorkspace.didLaunchApplicationNotification,
           let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
           let recent = recentApp(for: application) {
            settings.recordRecentApp(recent, openedAt: application.launchDate ?? Date())
        }
        if recentAppPopoverState.isPresented { refreshRecentApplications() }
        refresh()
        guard notification.name == NSWorkspace.didActivateApplicationNotification else { return }
        // Alt-Tab helpers can publish app activation just before Accessibility updates
        // AXMainWindow. Refresh once more after that short hand-off settles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.refresh()
        }
    }
}
