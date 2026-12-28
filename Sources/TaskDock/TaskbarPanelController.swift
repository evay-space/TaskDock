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
    private var savedMenuFrames: [String: WindowMenuPlacement] = [:] {
        didSet {
            if oldValue.isEmpty != savedMenuFrames.isEmpty { updateMenuDragMonitor() }
        }
    }
    private var menuDragMonitor: Any?
    private var menuDragStart: CGPoint?
    private let settings = SettingsStore()
    private let dockFavoritesSync = DockFavoritesSyncService()
    private var lastDockFavoritesPollAt = Date.distantPast
    private var lastDockFavoritesSnapshot: DockFavoritesSyncService.Snapshot?
    private var lastDockPlistModified: Date?
    private var lastDockRunningSignature: Int?
    private var lastSafariPlistModified: Date?
    private var lastSafariPlistSize: Int?
    private var lastSafariFullParseAt = Date.distantPast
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
    private let sms = SMSCodeStore()
    private var smsObservation: AnyCancellable?
    private var smsAccessObservation: AnyCancellable?
    private let musicPlayback = MusicPlaybackStore()
    private let progressScanner = WindowProgressScanner()
    private let license: LicenseService
    private let onOpenLicense: () -> Void
    private var licenseObservation: AnyCancellable?
    private var syncthingSettingObservation: AnyCancellable?
    private var musicPlaybackSettingObservation: AnyCancellable?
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
    private var hostingView: NSHostingView<TaskbarView>?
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
    private var systemDockSwitchHotKeyMonitor: GlobalMinimizeHotKeyMonitor?
    private var registeredSystemDockSwitchShortcut: String?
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
        PunkProgress.shared.visibilityChanged = { [weak self] in
            self?.refreshActivityLayout()
        }
        syncthingSettingObservation = settings.$syncthingCapsuleEnabled
            .removeDuplicates()
            .sink { enabled in PunkProgress.shared.setEnabled(enabled) }
        sms.onVisibilityChange = { [weak self] in self?.refreshActivityLayout() }
        smsAccessObservation = sms.$unavailable.removeDuplicates().sink { [weak self] denied in
            self?.settings.smsUnavailable = denied
        }
        smsObservation = settings.$smsCodeEnabled.removeDuplicates().sink { [weak self] in self?.sms.setEnabled($0) }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--preview-capsules") {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.windowProgress.previewDownload = .capsulePreview(percent: 36)
                self?.sms.preview()
                for second in 1...90 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self else { return }
                    self.windowProgress.previewDownload = second == 90 ? nil
                        : .capsulePreview(percent: 36 + Int64(second * 7 / 10))
                }
                self?.refreshActivityLayout()
            }
        } else if ProcessInfo.processInfo.arguments.contains("--preview-sms") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.sms.preview() }
        }
        #endif
        musicPlayback.onVisibilityChange = { [weak self] in
            self?.refreshActivityLayout()
        }
        musicPlayback.setEnabled(settings.musicPlaybackEnabled)
        musicPlaybackSettingObservation = settings.$musicPlaybackEnabled
            .removeDuplicates()
            .sink { [weak self] enabled in self?.musicPlayback.setEnabled(enabled) }
        pollDockFavorites(force: true)
        synchronizeSystemDockVisibility()
        seedRecentApplications()
        let view = makeTaskbarView(windows: taskbarWindows, showsFavorites: true, showsControls: true, showsEmptyState: true)
        let hosting = NSHostingView(rootView: view)
        hostingView = hosting
        let panel = makePanel(contentView: hosting)
        self.panel = panel
        optionHotKeyMonitor = OptionWindowHotKeyMonitor { [weak self] target in
            self?.shortcutMonitor?.cancelLongOptionHold()
            switch target {
            case .window(let index): self?.openShortcutWindow(index)
            case .favorite(let index): self?.openShortcutFavorite(index)
            }
        }
        minimizeHotKeyMonitor = GlobalMinimizeHotKeyMonitor { [weak self] in
            self?.shortcutMonitor?.cancelLongOptionHold()
            guard MinimizeShortcutSettings.isEnabled() else { return }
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
        systemDockSwitchHotKeyMonitor = GlobalMinimizeHotKeyMonitor(id: 3) { [weak self] in
            guard let self, SystemDockSwitchShortcutSettings.isEnabled() else { return }
            self.shortcutMonitor?.cancelLongOptionHold()
            self.toggleTaskbarVisibility()
        }
        synchronizeSystemDockSwitchShortcut()
        shortcutMonitor = ModifierDoubleTapMonitor(
            settings: settings,
            onDoubleTap: {},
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
        syncthingSettingObservation = nil
        PunkProgress.shared.visibilityChanged = nil
        PunkProgress.shared.setEnabled(false)
        smsObservation = nil
        smsAccessObservation = nil
        sms.onVisibilityChange = nil
        sms.setEnabled(false)
        musicPlayback.onVisibilityChange = nil
        musicPlayback.stop()
        musicPlaybackSettingObservation?.cancel()
        musicPlaybackSettingObservation = nil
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
        systemDockSwitchHotKeyMonitor?.stop()
        systemDockSwitchHotKeyMonitor = nil
        registeredSystemDockSwitchShortcut = nil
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
        savedMenuFrames.removeAll()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        removeAllAppFocusObservers()
        nextFocusObserverAttemptAt.removeAll()
        lastFocusObserverSyncAt = .distantPast
        windowService.clearWindowSpaceReservations(restore: true, windows: windows)
        minimalPanelResize?.cancel()
        minimalPanelResize = nil
        minimalCanvasWidth = nil
        panel?.orderOut(nil)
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
            sms: sms,
            musicPlayback: musicPlayback,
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
            restorableWindowIDs: Set(savedMenuFrames.keys),
            onWindowMenu: { [weak self] command in
                self?.performTrialAction { self?.runWindowCommand(command) }
            },
            onClose: { [weak self] window in self?.performTrialAction { self?.close(window) } },
            onCloseGroup: { [weak self] windows in self?.performTrialAction { self?.closeGroup(windows) } },
            onOpenFavorite: { [weak self] favorite in self?.performTrialAction { self?.openFavorite(favorite) } },
            onOpenFromApplications: { [weak self] favorite in
                self?.performTrialAction { self?.openFavorite(favorite, activateOnly: true) }
            },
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
        }

        panel.level = taskbarPanelLevel

        let scale = settings.taskbarHeight / SettingsStore.layoutReferenceTaskbarHeight
        // Keep the transparent side margins inside the window so magnified
        // icons can draw and receive pointer events beyond the idle bar.
        let peakScale = FavoriteMagnificationLayout.configuredScale(settings.favoriteMagnificationScale,
            enabled: settings.favoriteMagnificationEnabled,
            reducesMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let sharedHeadroom = FavoriteMagnificationLayout.headroom(for: scale, peakScale: peakScale)
        let headroom = settings.layoutMode == .minimal
            ? max(sharedHeadroom, SmallBubbleMetrics.height + SmallBubbleMetrics.iconGap + SmallBubbleMetrics.shadowOutset)
            : FavoriteMagnificationLayout.headroom(for: scale, peakScale: settings.favoriteMagnificationScale)
        let height = settings.taskbarHeight + headroom
        let transparentSideSpace = permissionService.isTrusted
            ? 2 * MinimalTaskbarSizing.hoverSideClearance(for: scale) : 0
        let compactWidth = settings.layoutMode == .minimal
            ? min(screenFrame.width, max(64, minimalTaskbarWidth()) + transparentSideSpace)
            : screenFrame.width
        // Keep the transparent borderless panel at full screen width so opening or
        // closing windows never triggers synchronous WindowServer backing-store
        // reallocations or NSWindow resize storms mid-animation.
        let panelWidth = screenFrame.width
        let origin = NSPoint(x: screenFrame.minX, y: screenFrame.minY)
        let frame = NSRect(origin: origin, size: NSSize(width: panelWidth, height: height))
        let previousCanvasWidth = minimalCanvasWidth
        minimalCanvasWidth = settings.layoutMode == .minimal ? compactWidth : nil
        if let previousCanvasWidth, settings.layoutMode == .minimal,
           abs(previousCanvasWidth - compactWidth) >= 0.5 {
            // Keep the main thread clear of periodic AX polling during the 120Hz glass transition.
            let enabled = UserDefaults.standard.object(forKey: DeveloperDebugSettings.capsuleToIconAnimationKey) as? Bool ?? true
            let duration = enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                ? MinimalTaskbarSizing.capsuleToIconDuration : 0
            (panel.contentView as? TaskbarNativeContentView)?.transitionWidth(
                from: previousCanvasWidth - transparentSideSpace, to: compactWidth - transparentSideSpace,
                duration: duration)
            let settleUntil = Date().addingTimeInterval(duration + 0.06)
            if settleUntil > minimalHoverMotionUntil {
                minimalHoverMotionUntil = settleUntil
            }
        }
        minimalPanelResize?.cancel()
        minimalPanelResize = nil
        setPanelFrameIfNeeded(frame)
    }

    private func minimalTaskbarWidth() -> CGFloat {
        let scale = settings.taskbarHeight / SettingsStore.layoutReferenceTaskbarHeight
        let grouped = Dictionary(grouping: taskbarWindows, by: \.minimalGroupKey)
        let idleCount = settings.minimalFavorites(for: taskbarWindows).filter { grouped[$0.id] == nil }.count
            + grouped.filter { settings.needsGroupLauncher($0.key, windows: $0.value) }.count
        let widths = grouped.flatMap { appID, group -> [CGFloat] in
            let requiresCapsule = appID == WindowModel.weChatAuxiliaryKey || group.contains(where: \.isUURemoteSession)
            let showsAsCapsules = requiresCapsule || group.count > 1 || group.contains {
                $0.isSettingsWindow ||
                $0.bundleIdentifier == "com.apple.finder" && !$0.isTrashWindow
            }
            if !showsAsCapsules || (!requiresCapsule && settings.singleIconAppIDs.contains(appID)) {
                return [MinimalTaskbarSizing.iconSlotWidth * scale]
            }
            if !requiresCapsule && settings.taskbarCollapseSameAppWindows && group.count >= 3 {
                return [minimalItemWidth("\(group[0].applicationName) (\(group.count))", scale: scale)]
            }
            let bare = !requiresCapsule && (UserDefaults.standard.object(forKey:
                DeveloperDebugSettings.minimalTaskCapsuleEnabledKey) as? Bool == false)
            return group.map { window in
                settings.taskbarWidths(for: window, scale: scale, bare: bare,
                    hasProgress: windowProgress.values[window.nativeWindowID] != nil).preferred
            }
        }
        let count = idleCount + widths.count + settings.favoriteFolders.count
        let insets = 2 * MinimalTaskbarSizing.edgeInset + 3 * MinimalTaskbarSizing.contentInset * scale
        let foldersWidth = CGFloat(settings.favoriteFolders.count) * MinimalTaskbarSizing.iconSlotWidth
        let itemsWidth = (CGFloat(idleCount) * MinimalTaskbarSizing.iconSlotWidth + foldersWidth) * scale + widths.reduce(0, +)
        let downloadsWidth = MinimalTaskbarSizing.downloadLaneWidth(
            taskWidths: windowProgress.visibleDownloads.map { task in
                TaskbarItemSizing.downloadWidth(title: task.download.filename, isComplete: task.download.isComplete,
                    mode: settings.taskbarItemWidthMode, fontSize: settings.taskbarItemFontSize, scale: scale)
            }, fontSize: settings.taskbarItemFontSize, scale: scale)
        let hasApps = idleCount + widths.count > 0
        // Separators: before folder+applications section (if any apps) + before Trash.
        let separatorCount = (hasApps ? 1 : 0) + 1
        let separatorWidth = CGFloat(separatorCount) * MinimalTaskbarSizing.separatorExtraSpacing * scale
        let musicWidth = windowProgress.visibleMusic(musicPlayback.playback) == nil ? 0 : (MusicPlayback.width + MinimalTaskbarSizing.itemSpacing) * scale
        let syncWidth = PunkProgress.shared.badge == nil ? 0 : (PunkProgress.width + MinimalTaskbarSizing.itemSpacing) * scale
        let replacesIcon = grouped[SMSCodeStore.appID] != nil ||
            settings.displayedFavoriteApps.contains { $0.id == SMSCodeStore.appID }
        let bareSMS = UserDefaults.standard.object(forKey: DeveloperDebugSettings.minimalTaskCapsuleEnabledKey) as? Bool == false
        let smsIconSize = bareSMS ? FavoriteMagnificationLayout.iconSize : TaskbarItemSizing.capsuleIconSize
        let smsWidth = sms.code == nil ? 0 : (sms.width(fontSize: settings.taskbarItemFontSize, iconSize: smsIconSize) +
            (replacesIcon ? -MinimalTaskbarSizing.iconSlotWidth : MinimalTaskbarSizing.itemSpacing)) * scale
        return smsWidth + syncWidth + insets + itemsWidth + downloadsWidth + musicWidth + separatorWidth
            + (CGFloat(max(0, count - 1)) * MinimalTaskbarSizing.itemSpacing
                + MinimalTaskbarSizing.utilitiesWidth) * scale
    }

    private func minimalItemWidth(_ title: String, scale: CGFloat) -> CGFloat {
        settings.taskbarWindowWidth(title: title, scale: scale)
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

    private func synchronizeMinimizeShortcut() {
        let enabled = MinimizeShortcutSettings.isEnabled()
        let shortcut = MinimizeShortcutSettings.current()
        let identifier = enabled ? "\(shortcut.keyCode):\(shortcut.modifiers)" : "disabled"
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

    private func synchronizeSystemDockSwitchShortcut() {
        let enabled = SystemDockSwitchShortcutSettings.isEnabled()
        let shortcut = SystemDockSwitchShortcutSettings.current()
        let identifier = enabled ? "\(shortcut.keyCode):\(shortcut.modifiers)" : nil
        guard identifier != registeredSystemDockSwitchShortcut else { return }
        registeredSystemDockSwitchShortcut = identifier
        if enabled {
            _ = systemDockSwitchHotKeyMonitor?.start(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers)
        } else {
            systemDockSwitchHotKeyMonitor?.stop()
        }
    }

    private func refresh() {
        synchronizeFullscreenVisibility()
        synchronizeMinimizeShortcut()
        synchronizeLayoutSwitchShortcut()
        synchronizeSystemDockSwitchShortcut()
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
            blacklistedAppKeys: [],
            blockedWindowRules: [],
            finderTabsAsWindows: settings.finderTabsAsWindows
        )
        // Some apps omit a minimized or Cmd+H-hidden window from AXWindows.
        // A closed WeChat window must not be kept as a minimized task merely
        // because the app process remains running (when not hidden via Cmd+H).
        let refreshedIDs = Set(refreshedWindows.map(\.id))
        let refreshedRealPIDs = Set(refreshedWindows.filter { !$0.id.hasSuffix("-hidden-app") }.map(\.pid))
        let retainedWindows = windows.filter {
            guard !$0.id.hasSuffix("-hidden-app"),
                  !refreshedIDs.contains($0.id),
                  let app = NSRunningApplication(processIdentifier: $0.pid) else { return false }
            let keepWhileAppHidden = (settings.showHiddenApps || taskbarHiddenPIDs.contains($0.pid))
                && app.isHidden
                && !refreshedRealPIDs.contains($0.pid)
            // Finder publishes its minimized windows in AXWindows, but may stop
            // publishing their old tab elements. Only retain Finder windows if
            // Finder itself is hidden and stopped exposing real AXWindows.
            if $0.bundleIdentifier == "com.apple.finder" {
                return keepWhileAppHidden
            }
            if $0.bundleIdentifier == "com.tencent.xinWeChat" {
                return keepWhileAppHidden || (!refreshedRealPIDs.contains($0.pid) && windowService.isMinimized($0))
            }
            return keepWhileAppHidden || windowService.isMinimized($0)
        }.map { window in
            let minimized = taskbarHiddenPIDs.contains(window.pid) || windowService.isMinimized(window)
            return WindowModel(
                id: window.id, nativeWindowID: window.nativeWindowID, pid: window.pid,
                bundleIdentifier: window.bundleIdentifier, applicationName: window.applicationName,
                applicationIcon: window.applicationIcon, rawTitle: window.rawTitle, title: window.title,
                accessibilityRole: window.accessibilityRole, accessibilitySubrole: window.accessibilitySubrole,
                isMinimized: minimized, isFocused: false,
                isMain: window.isMain,
                axWindow: window.axWindow, finderTab: window.finderTab,
                isSettingsWindow: window.isSettingsWindow,
                isAppHidden: NSRunningApplication(processIdentifier: window.pid)?.isHidden == true,
                isWeChatMiniProgram: window.isWeChatMiniProgram, isTrashWindow: window.isTrashWindow
            )
        }
        let retainedPIDs = Set(retainedWindows.map(\.pid))
        let filteredRefreshedWindows = refreshedWindows.filter {
            !($0.id.hasSuffix("-hidden-app") && retainedPIDs.contains($0.pid))
        }
        let updatedWindows = filteredRefreshedWindows + retainedWindows
        if !savedMenuFrames.isEmpty {
            let active = Set(updatedWindows.map(\.nativeWindowID))
            savedMenuFrames = savedMenuFrames.filter { active.contains($0.key) }
        }
        updateDelayedTaskItems(updatedWindows)
        windows = updatedWindows
        observeWindowLifecycles(windows)
        synchronizeBulkVisibilityState()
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
            return
        }
        if panel?.isVisible != true { panel?.orderFrontRegardless() }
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
                taskbarWindows.count,
                OptionWindowHotKeyMonitor.windowShortcutLabels.count
            )
            favoriteCount = min(
                settings.displayedFavoriteApps.count,
                OptionWindowHotKeyMonitor.favoriteShortcutLabels.count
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
        let ordered = settings.orderedWindows(taskbarWindows)
        guard ordered.indices.contains(index - 1) else { return }
        performTrialAction { select(ordered[index - 1]) }
    }

    private func openShortcutFavorite(_ index: Int) {
        guard !isHiddenInDock,
              registeredOptionShortcuts.favorites.contains(index),
              index > 0 else { return }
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
                    window.minimalGroupKey != WindowModel.weChatAuxiliaryKey && windowService.isCurrentlyFocused(window) && (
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
        func isViewer(_ window: WindowModel) -> Bool {
            window.bundleIdentifier == "com.tencent.xinWeChat" &&
                DelayedTaskItemPolicy.matchesWeChatViewer(title: window.rawTitle)
        }
        let qualifyingIDs = Set(scannedWindows.filter(isViewer).map(\.id))
        delayedTaskFirstSeen = DelayedTaskItemPolicy.pendingWindows(qualifyingIDs,
            previouslySeen: Set(windows.filter(isViewer).map(\.id)), pending: delayedTaskFirstSeen, now: now)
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
    private func runWindowCommand(_ command: WindowMenuCommand) {
        func distinctWindows(_ models: [WindowModel]) -> [WindowModel] {
            var seen = Set<String>()
            return models.filter { seen.insert($0.nativeWindowID).inserted }
        }
        func raise(_ window: WindowModel) {
            taskbarHiddenPIDs.remove(window.pid)
            _ = windowService.activate(window)
        }
        switch command {
        case .activate(let window):
            raise(window)
        case .minimize(let targets):
            _ = windowService.minimizeAll(distinctWindows(targets))
        case .show(let targets):
            let unique = distinctWindows(targets)
            for window in unique.reversed() { raise(window) }
        case .arrange(let window, let layout):
            arrangeWindow(window, layout: layout)
        case .restoreFrame(let window):
            arrangeWindow(window, layout: nil)
        }
        refreshAfterWindowAction()
    }

    private func arrangeWindow(_ window: WindowModel, layout: WindowMenuLayout?) {
        taskbarHiddenPIDs.remove(window.pid)
        _ = windowService.activate(window)
        // AppKit restores minimized windows asynchronously.
        DispatchQueue.main.asyncAfter(deadline: .now() + (window.isMinimized || window.isAppHidden ? 0.30 : 0.03)) { [weak self] in
            guard let self, let original = self.windowService.frame(of: window),
                  let desktopTop = NSScreen.screens.first?.frame.maxY else { return }
            let cocoa = CGRect(x: original.minX, y: desktopTop - original.maxY,
                               width: original.width, height: original.height)
            func coverage(_ screen: NSScreen) -> CGFloat {
                let overlap = cocoa.intersection(screen.frame)
                return overlap.isNull ? 0 : overlap.width * overlap.height
            }
            guard let screen = NSScreen.screens.max(by: { coverage($0) < coverage($1) }) else { return }
            let area = self.menuWorkArea(screen, desktopTop: desktopTop)
            let key = window.nativeWindowID
            let saved = self.savedMenuFrames[key]?.original
            guard let target = layout?.target(window: original, available: area) ?? saved,
                  !area.isEmpty else { return }
            if let applied = self.windowService.applyMenuFrame(target, to: window) {
                self.savedMenuFrames[key] = layout.map {
                    WindowMenuPlacement(original: saved ?? original, arranged: applied, layout: $0)
                }
            }
            self.lastRenderedWindowSignature = ""
            self.refreshAfterWindowAction()
        }
    }

    private func menuWorkArea(_ screen: NSScreen, desktopTop: CGFloat) -> CGRect {
        var barTop: CGFloat?
        if let panel, panel.isVisible, panel.screen == screen {
            barTop = panel.frame.minY + 4 + settings.taskbarHeight + WindowSpaceReservationGeometry.panelClearance
        }
        return WindowMenuLayout.workArea(visible: screen.visibleFrame, desktopTop: desktopTop, barTop: barTop)
    }

    private func updateMenuDragMonitor() {
        if let menuDragMonitor { NSEvent.removeMonitor(menuDragMonitor) }
        menuDragMonitor = nil
        menuDragStart = nil
        guard !savedMenuFrames.isEmpty else { return }
        // Let the owning app finish the native drag before changing the frame.
        menuDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self, let point = event.cgEvent?.location else { return }
            if event.type == .leftMouseDown {
                self.menuDragStart = self.savedMenuFrames.values.contains { $0.canStart(at: point) } ? point : nil
            } else if let start = self.menuDragStart {
                self.menuDragStart = nil
                guard max(abs(point.x - start.x), abs(point.y - start.y)) >= 6 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                    self?.restoreMovedWindow(from: start, to: point)
                }
            }
        }
    }

    private func restoreMovedWindow(from start: CGPoint, to end: CGPoint) {
        guard !isHiddenInDock, hasLicenseAccess, NSEvent.pressedMouseButtons == 0,
              let desktopTop = NSScreen.screens.first?.frame.maxY,
              let screen = NSScreen.screens.first(where: {
                  $0.frame.contains(CGPoint(x: end.x, y: desktopTop - end.y))
              }) else { return }
        let area = menuWorkArea(screen, desktopTop: desktopTop)
        for (key, placement) in savedMenuFrames where placement.canStart(at: start) {
            guard let window = windows.first(where: { $0.nativeWindowID == key }),
                  !window.isMinimized, !window.isAppHidden,
                  let frame = windowService.frame(of: window),
                  let target = placement.draggedFrame(from: start, to: end, current: frame, available: area),
                  let applied = windowService.applyMenuFrame(target, to: window) else { continue }
            savedMenuFrames.removeValue(forKey: key)
            // AppKit may finish a screen-edge animation after accepting the AX resize.
            // Recheck the origin once, without overriding a new drag or resize.
            let restoredAt = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) { [weak self] in
                guard let self, self.savedMenuFrames[key] == nil, NSEvent.pressedMouseButtons == 0,
                      CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
                          > ProcessInfo.processInfo.systemUptime - restoredAt,
                      let settled = self.windowService.frame(of: window),
                      settled.size == applied.size, settled.size == target.size,
                      !WindowSpaceReservationGeometry.approximatelyEqual(settled, target) else { return }
                _ = self.windowService.applyMenuFrame(target, to: window)
            }
            lastRenderedWindowSignature = ""
            refreshAfterWindowAction()
            return
        }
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
    private func openFavorite(_ favorite: FavoriteApp, activateOnly: Bool = false) {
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
        if settings.layoutMode == .minimal, favorite.id == WindowModel.weChatKey, let runningApp {
            if let main = taskbarWindows.first(where: {
                $0.minimalGroupKey == WindowModel.weChatKey && !$0.id.hasSuffix("-hidden-app")
            }) {
                if activateOnly { _ = windowService.activate(main) } else { select(main) }
            } else {
                taskbarHiddenPIDs.remove(runningApp.processIdentifier)
                if let url = runningApp.bundleURL {
                    NSWorkspace.shared.openApplication(at: url, configuration: .init())
                } else {
                    _ = windowService.reopenApplication(runningApp)
                }
                refreshAfterWindowAction()
            }
            return
        }
        let appWindows = taskbarWindows.filter { $0.appKey == favorite.id }
        let mainWindow = appWindows.first(where: \.isMain)
        if mainWindow == nil, !appWindows.isEmpty, let runningApp {
            // A running app can retain auxiliary windows (for example, a voice call)
            // after its main window has been closed. Clicking the app icon should ask
            // the app to reopen its main interface instead of selecting that window.
            if windowService.reopenApplication(runningApp) {
                if let recent = recentApp(for: runningApp) {
                    settings.recordRecentApp(recent)
                }
                refreshAfterWindowAction()
                return
            }
        }
        if let target = mainWindow
            ?? appWindows.first(where: \.isFocused)
            ?? appWindows.first(where: { !$0.isMinimized })
            ?? appWindows.first,
           (activateOnly ? windowService.activate(target) : windowService.toggle(target)) {
            if let runningApp, let recent = recentApp(for: runningApp) {
                settings.recordRecentApp(recent)
            }
            refreshAfterWindowAction()
            return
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
            lastDockPlistModified = nil
            lastDockRunningSignature = nil
            settings.replaceDockTransientApps([])
            return
        }
        if pendingDockFavoritesPush != nil && !force { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastDockFavoritesPollAt) >= 2 else { return }
        let dockPlistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.dock.plist")
        let plistMTime = (try? dockPlistURL.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        var hasher = Hasher()
        for app in NSWorkspace.shared.runningApplications
            where app.activationPolicy == .regular && !app.isTerminated {
            hasher.combine(app.processIdentifier)
        }
        let runningSig = hasher.finalize()
        if !force,
           lastDockFavoritesSnapshot != nil,
           plistMTime != nil,
           plistMTime == lastDockPlistModified,
           runningSig == lastDockRunningSignature,
           now.timeIntervalSince(lastDockFavoritesPollAt) < 12 {
            return
        }
        lastDockFavoritesPollAt = now
        lastDockPlistModified = plistMTime
        lastDockRunningSignature = runningSig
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
        hostingView?.rootView = makeTaskbarView(
            windows: taskbarWindows,
            showsFavorites: true,
            showsControls: true,
            showsEmptyState: true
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
    }

    private func synchronizeSystemDockVisibility() {
        let reserve = usesNativeDockReservation
        panel?.level = taskbarPanelLevel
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
            let remote = $0.uuRemoteMetrics.map { "\($0.latencyMS ?? -1)|\($0.packetLossPercent ?? -1)" } ?? ""
            return "\($0.id)|\($0.appKey)|\($0.title)|\($0.isSettingsWindow)|\($0.isMinimized)|\($0.isAppHidden)|\($0.isFocused)|\($0.isMain)|\(remote)"
        }.joined(separator: "\u{1F}")
        let pendingState = delayedTaskFirstSeen.keys.sorted().joined(separator: ",")
        let recentState = recentApplications.map(\.id).joined(separator: "\u{1F}")
        let runningState = runningApplicationIDs.sorted().joined(separator: "\u{1F}")
        let minimalWidth = settings.layoutMode == .minimal ? minimalTaskbarWidth() : 0
        return "\(isTrusted)|\(settings.layoutMode.rawValue)|\(bulkVisibility.canRestore)|\(windowState)|\(recentState)|\(runningState)|\(minimalWidth)|\(minimalCanvasWidth ?? 0)|\(pendingState)"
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
        let hasActiveSafariDownload = safariDownloads.contains { !$0.download.isComplete }
        let prevModified = lastSafariPlistModified
        let prevSize = lastSafariPlistSize
        let prevParseAt = lastSafariFullParseAt
        let now = Date()
        safariPollInFlight = true
        let generation = progressPollGeneration
        safariPollQueue.async { [weak self] in
            let store = SafariDownloadStore()
            let values = try? store.plistURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let modDate = values?.contentModificationDate
            let fileSize = values?.fileSize
            if !hasActiveSafariDownload,
               modDate == prevModified,
               fileSize == prevSize,
               now.timeIntervalSince(prevParseAt) < 30 {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.progressPollGeneration == generation else { return }
                    self.safariPollInFlight = false
                }
                return
            }
            let downloads = store.tasks(now: now)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                guard self.progressPollGeneration == generation else { return }
                self.safariPollInFlight = false
                self.lastSafariPlistModified = modDate
                self.lastSafariPlistSize = fileSize
                self.lastSafariFullParseAt = now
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
            refreshActivityLayout()
        }
    }

    private func refreshActivityLayout() {
        guard settings.layoutMode == .minimal else { return }
        reposition()
        redrawPanels()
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
            blacklistedAppKeys: [],
            blockedWindowRules: [],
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
        let now = Date()
        let shouldAdjust = (manual || (!usesNativeDockReservation && StandardLayoutAvoidanceSettings.isEnabled))
            && !windowService.isAnimatingWindowAvoidance
            && (manual || ((reorderRefreshPauseUntil.map({ $0 <= now }) ?? true)
                && (settingsRefreshPauseUntil.map({ $0 <= now }) ?? true)))
        let overlaps = windowService.evaluateOverlapAndAdjust(
            candidates,
            panelFrame: bar,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            desktopTop: desktopTop,
            shouldAdjust: shouldAdjust,
            manual: manual
        )
        appearance.update(overlaps: overlaps, delay: StandardLayoutAvoidanceSettings.itemDarkeningDelay)
    }

    private func updateWindowSpaceReservations(force: Bool) {
        guard let panel,
              let screen = panel.screen ?? NSScreen.screens.first else { return }
        let reservationPanelFrame = CGRect(
            x: panel.frame.minX,
            y: panel.frame.minY,
            width: panel.frame.width,
            height: settings.taskbarHeight + 4
        )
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
