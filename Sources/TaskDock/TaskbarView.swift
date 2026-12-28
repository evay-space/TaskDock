import AppKit
import CoreServices
import SwiftUI
import TaskDockBrowserProtocol

@MainActor
final class RecentAppPopoverState: ObservableObject {
    @Published var isPresented = false
    @Published var runningApplicationIDs: Set<String> = []
    @Published var clickRequest = 0
    @Published var externalHovered = false
    @Published var searchFocusRequest: UUID?
    var anchorOffset: CGSize = .zero
    var anchorSize: CGSize = .zero
}

let favoriteShelfSeparatorColor = NSColor(calibratedWhite: 0.82, alpha: 0.55)

let favoriteShelfBadgeColor = NSColor.systemRed

private func favoritePressTint(_ pressed: Bool) -> Color {
    Color(white: pressed ? 1 - Double(FavoriteShelfInteractionMetrics.pressedOpacity) : 1)
}

enum MinimalTaskbarSizing {
    static var capsuleToIconDuration: TimeInterval {
        let value = UserDefaults.standard.object(forKey: DeveloperDebugSettings.collapseMillisecondsKey) as? Double
            ?? DeveloperDebugSettings.defaultCollapseMilliseconds
        let range = DeveloperDebugSettings.collapseRange
        return min(range.upperBound, max(range.lowerBound, value)) / 1000
    }
    static let widthPhase = 0.8
    static let iconPhase = 0.2
    static func iconScaleDuration(total: TimeInterval) -> TimeInterval {
        let milliseconds = UserDefaults.standard.object(forKey: DeveloperDebugSettings.iconScaleMillisecondsKey) as? Double
            ?? DeveloperDebugSettings.defaultIconScaleMilliseconds
        return min(total, max(10, milliseconds) / 1000)
    }
    static let contentInset: CGFloat = 6
    static let edgeInset: CGFloat = 8
    static let itemSpacing: CGFloat = 2
    static let separatorExtraSpacing: CGFloat = 6
    static var utilitiesWidth: CGFloat { 2 * iconSlotWidth + 2 * itemSpacing }
    static func downloadLaneWidth(taskWidths: [CGFloat], fontSize: CGFloat, scale: CGFloat) -> CGFloat {
        if taskWidths.count > 3 {
            return TaskbarItemSizing.downloadGroupWidth(count: taskWidths.count, fontSize: fontSize, scale: scale)
                + itemSpacing * scale
        }
        return taskWidths.reduce(0, +) + CGFloat(taskWidths.count) * itemSpacing * scale
    }
    static var iconSlotWidth: CGFloat { FavoriteMagnificationLayout.itemStep - itemSpacing }
    static let applicationIconSize = FavoriteMagnificationLayout.iconSize
    static let folderIconSize = FavoriteMagnificationLayout.iconSize
    static let distinctItemsKey = "taskdock.minimalDistinctItems"

    static func hoverSideClearance(for contentScale: CGFloat) -> CGFloat {
        FavoriteMagnificationLayout.sideClearance(for: contentScale)
    }

}

private struct MinimalFavoriteDropDelegate: DropDelegate {
    let preview: (CGFloat?) -> Void
    let accept: ([NSItemProvider], CGFloat) -> Bool

    func dropEntered(info: DropInfo) { preview(info.location.x) }
    func dropExited(info: DropInfo) { preview(nil) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        preview(info.location.x)
        return DropProposal(operation: .copy)
    }
    func performDrop(info: DropInfo) -> Bool {
        preview(nil)
        return accept(info.itemProviders(for: ["public.file-url"]), info.location.x)
    }
}

private struct MinimalIconLaneOrigin: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
}

private struct MinimalIconHint: PreferenceKey {
    struct Target {
        let title: String
        let bounds: Anchor<CGRect>
    }

    static let defaultValue: Target? = nil

    static func reduce(value: inout Target?, nextValue: () -> Target?) {
        if value == nil { value = nextValue() }
    }
}

private extension View {
    func minimalIconHint(_ title: String, shown: Bool) -> some View {
        anchorPreference(key: MinimalIconHint.self, value: .bounds) { bounds in
            shown ? MinimalIconHint.Target(title: title, bounds: bounds) : nil
        }
    }
}

private struct MinimalInlineHint: NSViewRepresentable {
    let title: String
    let width: CGFloat
    let fontSize: CGFloat
    let arrowX: CGFloat

    func makeNSView(context: Context) -> FloatingBubbleHintView {
        FloatingBubbleHintView(title: title, width: width, fontSize: fontSize, arrowX: arrowX)
    }

    func updateNSView(_ view: FloatingBubbleHintView, context: Context) {
        view.update(title: title, width: width, fontSize: fontSize, arrowX: arrowX)
    }
}

struct MinimalIconHover: Equatable {
    let slot: Int
    let pointerX: CGFloat
    var virtualFalloff: CGFloat = 2.0
}

struct MinimalIconWaveFrame: Equatable {
    var hover: MinimalIconHover?
    var pointer: MinimalIconHover?
    var progress: CGFloat = 0
    var eased: CGFloat = 1
    var transitionID: Int = 0
}

private struct MinimalIconWaveView<Content: View>: View {
    let onMotion: (TimeInterval) -> Void
    let content: (MinimalWaveTransformController) -> Content
    @StateObject private var controller = MinimalWaveTransformController()

    var body: some View {
        controller.onMotion = onMotion
        return content(controller)
    }
}

struct MinimalIconMotion: Equatable {
    var horizontalOffset: CGFloat = 0
    var lift: CGFloat = 0
    var scale: CGFloat = 1

}

private struct MinimalIconButtonStyle: ButtonStyle {
    // AppKit handles short and long clicks for these icons.
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

private struct TaskFillDeferredKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var taskFillDeferred: Bool {
        get { self[TaskFillDeferredKey.self] }
        set { self[TaskFillDeferredKey.self] = newValue }
    }
}

private struct TaskRepresentationTransition: ViewModifier {
    let capsule: Bool
    let enabled: Bool
    let profileIcon: Bool
    @State private var previousCapsule: Bool?
    @State private var compact = false
    @State private var smallIcon = false
    @State private var transitioning = false
    @State private var generation = 0

    func body(content: Content) -> some View {
        let entering = enabled && capsule && previousCapsule == false
        let leaving = enabled && !capsule && previousCapsule == true && profileIcon
        let ratio = TaskbarItemSizing.capsuleIconSize / FavoriteMagnificationLayout.iconSize
        let initialIcon = entering || leaving || (previousCapsule == capsule && smallIcon)
        return content
            .environment(\.taskFillDeferred, enabled && capsule && (entering || transitioning))
            // The shared native parent already animates width. Keep glyphs and icons intact.
            .opacity(capsule && (entering || compact) ? 0 : 1)
            .scaleEffect(!capsule && initialIcon ? ratio : 1, anchor: .center)
            .onAppear { previousCapsule = capsule }
            .onChange(of: capsule) { expanding in
                previousCapsule = expanding
                generation += 1
                let token = generation
                transitioning = false
                compact = false
                smallIcon = false
                guard enabled, expanding || profileIcon else { return }
                let duration = MinimalTaskbarSizing.capsuleToIconDuration
                transitioning = true
                compact = expanding
                smallIcon = true
                DispatchQueue.main.async {
                    guard token == generation else { return }
                    withAnimation(.linear(duration: duration * MinimalTaskbarSizing.widthPhase).delay(expanding ? duration * MinimalTaskbarSizing.iconPhase : 0)) {
                        compact = !expanding
                    }
                    let iconDuration = MinimalTaskbarSizing.iconScaleDuration(total: duration)
                    withAnimation(.linear(duration: iconDuration).delay(expanding ? 0 : duration - iconDuration)) {
                        smallIcon = false
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
                        if token == generation { transitioning = false }
                    }
                }
            }
    }
}

struct TaskbarView: View {
    @StateObject private var browserProfileAvatars = BrowserProfileAvatarStore()
    @State private var minimalContextMenuID: String?
    @AppStorage(MinimalTaskbarSizing.distinctItemsKey) private var minimalDistinctItems = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TaskbarBlackBackgroundSettings.transparencyKey) private var blackBackgroundTransparency = 1.0
    private let magnificationPushesTasks = true
    private let recentAppHoverBehavior = RecentAppHoverBehavior.nameBubble.rawValue
    @AppStorage(DeveloperDebugSettings.virtualIconEnabledKey) private var virtualIconEnabled = true
    @AppStorage(DeveloperDebugSettings.virtualIconExitWidthKey) private var virtualIconExitWidth = 40.0
    @AppStorage(DeveloperDebugSettings.virtualIconExitFalloffKey) private var virtualIconExitFalloff = 2.0
    @AppStorage(DeveloperDebugSettings.virtualIconEnterWidthKey) private var virtualIconEnterWidth = 0.0
    @AppStorage(DeveloperDebugSettings.virtualIconEnterFalloffKey) private var virtualIconEnterFalloff = 2.0
    @AppStorage(DeveloperDebugSettings.focusIndicatorEffectKey) private var focusIndicatorEffectRaw = FocusIndicatorEffect.mutedBlue.rawValue
    @AppStorage(DeveloperDebugSettings.capsuleToIconAnimationKey) private var capsuleToIconAnimation = true
    @AppStorage(DeveloperDebugSettings.taskCapsuleHeightKey) private var taskCapsuleHeightPercent = DeveloperDebugSettings.defaultTaskCapsuleHeightPercent
    @AppStorage(DeveloperDebugSettings.minimalTaskCapsuleEnabledKey) private var minimalTaskCapsuleEnabled = true
    @AppStorage(FavoriteMagnificationLayout.iconGapKey) private var developerIconGap = Double(FavoriteMagnificationLayout.defaultIconGap)
    let windows: [WindowModel]
    let trashWindow: WindowModel?
    @ObservedObject var recentAppPopoverState: RecentAppPopoverState
    @ObservedObject var favoriteFolderPopoverState: FavoriteFolderPopoverState
    let runningApplicationIDs: Set<String>
    @ObservedObject var favoriteBadges: FavoriteBadgeStore
    @ObservedObject var windowProgress: WindowProgressStore
    @ObservedObject private var punk = PunkProgress.shared
    @ObservedObject var sms: SMSCodeStore
    @ObservedObject var musicPlayback: MusicPlaybackStore
    let isAccessibilityTrusted: Bool
    let minimalIdleWidth: CGFloat
    let minimalCanvasWidth: CGFloat?
    let canRestoreHiddenApplications: Bool
    let onRequestPermission: () -> Void
    let onSelect: (WindowModel) -> Void
    let onToggleAllApplications: () -> Void
    let onOpenTrash: () -> Void
    let onEmptyTrash: () -> Void
    let onRestoreLatestTrashItem: () -> Void
    let onOpenFolder: (FavoriteFolder) -> Void
    let restorableWindowIDs: Set<String>
    let onWindowMenu: (WindowMenuCommand) -> Void
    let onClose: (WindowModel) -> Void
    let onCloseGroup: ([WindowModel]) -> Void
    let onOpenFavorite: (FavoriteApp) -> Void
    let onOpenFromApplications: (FavoriteApp) -> Void
    let onPerformWindowAction: (@escaping () -> Void) -> Void
    let onQuitRecentApp: (FavoriteApp) -> Void
    let showsFavorites: Bool
    let showsControls: Bool
    let showsEmptyState: Bool
    @ObservedObject var settings: SettingsStore
    @ObservedObject var trashStatus: TrashStatusService
    let onSettingsChanged: () -> Void
    let onRecentPopoverVisibilityChanged: (Bool) -> Void
    let onAppDragChanged: (Bool) -> Void
    let onFavoriteHoverActivity: (Bool) -> Void
    let onMinimalHoverMotion: (TimeInterval) -> Void
    var onResizeTaskbarHeight: (CGFloat) -> Void = { _ in }
    @State private var draggedAppKey: String?
    @State private var draggedIconMotion: MinimalIconMotion?
    @State private var minimalRemoval = FavoriteDragRemovalState()
    @State private var minimalRemovalTimer: DispatchWorkItem?
    @State private var minimalDragPreview: NSPanel?
    @State private var minimalDropGaps: [CGFloat: Int] = [:]
    @State private var minimalDropCounts: (apps: Int, folders: Int)?
    @State private var dragTranslation: CGFloat = 0
    @State private var dragStartAppKeys: [String]?
    @State private var dragStartGroupLayout: AppGroupLayout?
    @State private var hoverTargetAppKey: String?
    @State private var dragDirection: AppDragDirection?
    @State private var pendingDropCandidate: PendingDropCandidate?
    @State private var pendingDropToken: UUID?
    @State private var isSettlingAppDrag = false
    @State private var settlingAppOffsets: [String: CGFloat] = [:]
    @State private var favoriteMagnificationActive = false
    @State private var minimalIconLaneOrigin: CGFloat?
    @Namespace private var minimalIconLaneSpace
    @State private var hoveredWindowID: String?
    @State private var downloadsExpanded = false
    @State private var pendingFocus: PendingTaskFocus?
    @State private var favoriteLeadingExtension: CGFloat = 0
    @State private var favoriteHoverTrailingSpace: CGFloat = 0

    private struct PendingTaskFocus {
        let token = UUID()
        let windowID: String
        let nativeWindowID: String
        let title: String
        let finderPID: pid_t?
        let selectsWindow: Bool
    }

    private var pendingFocusWindowID: String? {
        guard let pendingFocus else { return nil }
        guard pendingFocus.selectsWindow else { return "" }
        if windows.contains(where: { $0.id == pendingFocus.windowID }) { return pendingFocus.windowID }

        // Finder can replace a tab's row with a window row during restoration.
        let matches = windows.filter {
            $0.nativeWindowID == pendingFocus.nativeWindowID && $0.rawTitle == pendingFocus.title
        }
        if matches.count == 1 { return matches[0].id }
        if let finderPID = pendingFocus.finderPID {
            let finderMatches = windows.filter {
                $0.pid == finderPID && $0.rawTitle == pendingFocus.title
            }
            if finderMatches.count == 1 { return finderMatches[0].id }
        }
        return pendingFocus.windowID
    }

    private var confirmedPendingFocusToken: UUID? {
        guard let pendingFocus, let target = pendingFocusWindowID else { return nil }
        let focused = windows.first(where: \.isFocused)
        if pendingFocus.selectsWindow { return focused?.id == target ? pendingFocus.token : nil }
        return focused?.nativeWindowID == pendingFocus.nativeWindowID ? nil : pendingFocus.token
    }

    private func selectImmediately(_ window: WindowModel) {
        pendingFocus = PendingTaskFocus(windowID: window.id, nativeWindowID: window.nativeWindowID,
            title: window.rawTitle,
            finderPID: window.bundleIdentifier == "com.apple.finder" ? window.pid : nil,
            selectsWindow: !window.isFocused)
        onSelect(window)
    }

    private var reducesTaskbarMotion: Bool {
        settings.layoutMode.isTaskbar && systemReduceMotion
    }

    private var taskbarVisualLift: CGFloat {
        settings.layoutMode.isTaskbar ? 4 : 0
    }

    private func isCollapsed(_ group: AppWindowGroup, autoCollapsed: Set<String> = []) -> Bool {
        autoCollapsed.contains(group.id) || baseTaskbarCollapse(group)
    }

    private func baseTaskbarCollapse(_ group: AppWindowGroup) -> Bool {
        group.id != WindowModel.weChatAuxiliaryKey && !group.windows.contains(where: \.isUURemoteSession) && (usesSingleIcon(group)
            || (settings.taskbarCollapseSameAppWindows && group.windows.count >= 3))
    }

    private func usesSingleIcon(_ group: AppWindowGroup) -> Bool {
        settings.singleIconAppIDs.contains(group.id) && group.id != WindowModel.weChatAuxiliaryKey && !group.windows.contains(where: \.isUURemoteSession)
    }

    private func showsAsTaskCapsulesInMinimalMode(_ group: AppWindowGroup) -> Bool {
        if group.id == WindowModel.weChatAuxiliaryKey || group.windows.count > 1 { return true }
        return group.windows.contains {
            $0.isSettingsWindow || ($0.bundleIdentifier == "com.apple.finder" && !$0.isTrashWindow)
                || $0.isUURemoteSession
        }
    }

    private var visibleProfileBrowsers: Set<BrowserProfileKind> {
        Set(windows.compactMap { $0.bundleIdentifier.flatMap(BrowserProfileKind.init(rawValue:)) })
    }

    private var activeWeChatVoiceChatAppIDs: Set<String> {
        Set(windows.filter(WeChatVoiceChatPolicy.matches).map(\.appKey))
    }

    var body: some View {
        let browsers = visibleProfileBrowsers
        taskbarView
            .dockMenuFocusAppearance()
            .task(id: browsers) {
                await browserProfileAvatars.refreshWhileVisible(browsers)
            }
            .task(id: draggedAppKey) {
                // A cancelled SwiftUI drag can miss onEnded (e.g. the source view disappears).
                // Only check during reordering. Never commit a drop or removal on cancellation.
                guard let key = draggedAppKey else { return }
                while !Task.isCancelled, draggedAppKey == key, !isSettlingAppDrag {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard !Task.isCancelled, draggedAppKey == key, !isSettlingAppDrag else { return }
                    if NSEvent.pressedMouseButtons & 1 == 0 {
                        try? await Task.sleep(nanoseconds: 50_000_000)
                        guard !Task.isCancelled, draggedAppKey == key, !isSettlingAppDrag,
                              NSEvent.pressedMouseButtons & 1 == 0 else { return }
                        clearMinimalRemoval()
                        resetAppDrag()
                        return
                    }
                }
            }
            .task(id: confirmedPendingFocusToken) {
                guard let token = confirmedPendingFocusToken else { return }
                // Wait for a stable focus report through the activation hand-off.
                try? await Task.sleep(nanoseconds: 160_000_000)
                guard !Task.isCancelled, pendingFocus?.token == token else { return }
                pendingFocus = nil
            }
            .task(id: pendingFocus?.token) {
                guard let token = pendingFocus?.token else { return }
                // If activation fails, fall back to the system's actual selection.
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard !Task.isCancelled, pendingFocus?.token == token else { return }
                pendingFocus = nil
            }
    }

    @ViewBuilder
    private func windowGroup(_ group: AppWindowGroup, itemWidths: [String: CGFloat], autoCollapsed: Set<String>,
                             hoverMotion: @escaping (String) -> MinimalIconMotion = { _ in MinimalIconMotion() },
                             shortcutLabels: [String: String]? = nil) -> some View {
                                let itemWidth = itemWidths[group.windows[0].id] ?? 0
                                let hidesTaskCapsule = minimalMode && !minimalTaskCapsuleEnabled
                                    && group.id != WindowModel.weChatAuxiliaryKey && !group.windows.contains(where: \.isUURemoteSession)
                                let expandedRowHeight = (settings.layoutMode.isTaskbar || hidesTaskCapsule)
                                    ? taskbarBaseHeight : taskbarItemHeight
                                HStack(spacing: taskbarItemSpacing) {
                                    if !minimalMode, settings.needsGroupLauncher(group.id, windows: group.windows),
                                       let first = group.windows.first {
                                        let app = FavoriteApp(id: group.id, bundleIdentifier: first.bundleIdentifier,
                                            applicationName: first.applicationName, bundlePath: nil)
                                        Button { onOpenFromApplications(app) } label: {
                                            FavoriteApplicationIcon(favorite: app, size: MinimalTaskbarSizing.applicationIconSize * taskbarContentScale)
                                                .frame(width: MinimalTaskbarSizing.iconSlotWidth * taskbarContentScale, height: taskbarBaseHeight)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain).help(first.applicationName)
                                    }
                                    if isCollapsed(group, autoCollapsed: autoCollapsed) {
                                        let motion = hoverMotion(group.windows[0].id)
                                        let collapsedTargetID = (group.windows.first(where: \.isFocused) ?? group.windows[0]).id
                                        let collapsedShortcut = shortcutLabels?["win:\(collapsedTargetID)"]
                                        TaskbarCollapsedAppView(
                                            windows: group.windows,
                                            badgeBeforeTitle: settings.weChatBadgeBeforeTitle,
                                            profileAvatars: Dictionary(uniqueKeysWithValues: group.windows.compactMap { window in
                                                browserProfileAvatars.avatar(for: window).map { (window.id, $0) }
                                            }),
                                            availableWidth: itemWidth,
                                            itemHeight: windowCapsuleHeight,
                                            hitHeight: taskbarBaseHeight,
                                            motion: motion,
                                            visualLift: taskbarVisualLift,
                                            contentScale: taskbarContentScale,
                                            taskbarFontSize: settings.taskbarItemFontSize,
                                            iconOnly: usesSingleIcon(group) && settings.layoutMode.isTaskbar,
                                            hidesCapsule: hidesTaskCapsule,
                                            distinctStates: minimalDistinctItems,
                                            nonSelectedItemTransparency: settings.transparency(in: .taskbar),
                                            progress: group.windows.compactMap { windowProgress.values[$0.nativeWindowID] }.max(),
                                            onSelect: selectImmediately,
                                            onClose: onClose,
                                            contextMenuActions: { collapsedGroupMenuActions(group) },
                                            onContextMenuVisibilityChanged: onRecentPopoverVisibilityChanged,
                                            focusOverride: pendingFocusWindowID.map { id in group.windows.contains { $0.id == id } }
                                        )
                                        .overlay(alignment: .topTrailing) {
                                            if let collapsedShortcut {
                                                FavoriteShortcutBadge(label: collapsedShortcut, sizeScale: taskbarContentScale)
                                            }
                                        }
                                        .frame(width: itemWidth, height: taskbarBaseHeight)
                                        .scaleEffect(x: motion.scale, y: 1)
                                        .offset(x: motion.horizontalOffset)
                                        .simultaneousGesture(taskbarReorderGesture(for: group.windows[0], itemWidths: itemWidths,
                                            autoCollapsed: autoCollapsed))
                                    } else {
                                    ForEach(group.windows) { window in
                                        let itemWidth = itemWidths[window.id] ?? 0
                                        let motion = hoverMotion(window.id)
                                        let resolvedShortcut = shortcutLabels != nil
                                            ? shortcutLabels?["win:\(window.id)"]
                                            : shortcutLabel(for: window)
                                        Button {
                                            selectImmediately(window)
                                        } label: {
                                            WindowTaskItemView(
                                                window: window,
                                                badgeBeforeTitle: settings.weChatBadgeBeforeTitle,
                                                profileAvatar: browserProfileAvatars.avatar(for: window),
                                                availableWidth: itemWidth,
                                                nonSelectedItemTransparency: settings.transparency(in: .taskbar),
                                                shortcutLabel: resolvedShortcut,
                                                itemHeight: windowCapsuleHeight,
                                                contentScale: taskbarContentScale,
                                                taskbarFontSize: settings.taskbarItemFontSize,
                                                distinctStates: minimalDistinctItems,
                                                hidesCapsule: hidesTaskCapsule,
                                                progress: windowProgress.values[window.nativeWindowID],
                                                visualLift: taskbarVisualLift,
                                                taskbarBaseHeight: taskbarBaseHeight,
                                                magnifiedPeakScale: favoritePeakScale,
                                                isHovered: hoveredWindowID == window.id,
                                                focusOverride: pendingFocusWindowID.map { $0 == window.id }
                                            )
                                            .scaleEffect(x: 1, y: motion.scale)
                                            .offset(y: -motion.lift)
                                            .frame(height: expandedRowHeight)
                                            .background(Color.black.opacity(settings.layoutMode.isTaskbar ? 0.001 : 0))
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .frame(width: itemWidth, height: expandedRowHeight)
                                        .background(Color.black.opacity(settings.layoutMode.isTaskbar ? 0.001 : 0))
                                        .contentShape(Rectangle())
                                        .scaleEffect(x: motion.scale, y: 1)
                                        .offset(x: motion.horizontalOffset)
                                        .simultaneousGesture(taskbarReorderGesture(for: window, itemWidths: itemWidths,
                                            autoCollapsed: autoCollapsed))
                                        .floatingBubbleContextMenu(
                                            actions: taskWindowMenuActions(for: window, groupWindows: group.windows, isCollapsedGroup: false),
                                            iconCenterX: itemWidth < 72 * taskbarContentScale
                                                ? itemWidth / 2
                                                : (hidesTaskCapsule ? 16 : 17) * taskbarContentScale,
                                            onVisibilityChange: onRecentPopoverVisibilityChanged)
                                        .background(TaskbarPointerHoverTracker { inside in
                                            if inside {
                                                hoveredWindowID = window.id
                                            } else if hoveredWindowID == window.id {
                                                hoveredWindowID = nil
                                            }
                                        })
                                        .onHover { inside in
                                            if inside {
                                                hoveredWindowID = window.id
                                            } else if hoveredWindowID == window.id {
                                                hoveredWindowID = nil
                                            }
                                        }
                                        .accessibilityElement(children: .combine)
                                        .accessibilityValue(window.isFocused ? "当前焦点窗口"
                                            : hoveredWindowID == window.id ? "鼠标悬停" : "非焦点窗口")
                                    }
                                    }
                                }
                                .offset(x: taskbarItemOffset(for: group.id))
                                .animation(draggedAppKey == group.id ? nil : appReorderAnimation, value: hoverTargetAppKey)
                                .animation(draggedAppKey == group.id ? nil : appReorderAnimation, value: dragDirection)
                                .opacity(draggedAppKey == group.id ? 0.88 : 1)
                                .scaleEffect(isDropTarget(group.id) ? 0.98 : 1)
                                .zIndex(draggedAppKey == group.id ? 20 : 0)
                                .transaction { transaction in
                                    if draggedAppKey == group.id && !isSettlingAppDrag {
                                        transaction.animation = nil
                                        transaction.disablesAnimations = true
                                    }
                                }
    }

    private var minimalMode: Bool { settings.layoutMode == .minimal }
    private var effectiveSideInset: CGFloat { minimalMode ? MinimalTaskbarSizing.edgeInset : settings.taskbarSideInset }

    private func minimalAnchorMetrics(slot: Int?, iconSize: CGFloat, waveController: MinimalWaveTransformController) -> (offset: CGSize, size: CGSize) {
        let m = waveController.currentMotion(at: slot)
        let shown = iconSize * m.scale
        let lift = taskbarVisualLift - favoriteIconRestOffset + m.lift
        return (CGSize(width: m.horizontalOffset, height: lift), CGSize(width: shown, height: shown))
    }

    private func minimalAppButton(_ favorite: FavoriteApp, window: WindowModel?,
                                  itemWidths: [String: CGFloat], autoCollapsed: Set<String>,
                                  slot: Int?, shortcut: String?, waveController: MinimalWaveTransformController) -> some View {
        let open: () -> Void = {
            guard draggedAppKey == nil else { return }
            if let window, !settings.isFavorite(favorite.id) { selectImmediately(window) }
            else { onOpenFavorite(favorite) }
        }
        let usesCanvas = slot != nil && window.flatMap { browserProfileAvatars.avatar(for: $0) } == nil
        let iconVisual = FavoriteApplicationIcon(favorite: favorite, size: MinimalTaskbarSizing.applicationIconSize * taskbarContentScale)
            .equatable()
            .browserProfileAvatar(window.flatMap { browserProfileAvatars.avatar(for: $0) },
                iconSize: MinimalTaskbarSizing.applicationIconSize * taskbarContentScale)
            .weChatCornerBadge(!minimalMode && activeWeChatVoiceChatAppIDs.contains(favorite.id) ? .voice : nil,
                iconSize: MinimalTaskbarSizing.applicationIconSize * taskbarContentScale)
            .colorMultiply(favoritePressTint(minimalContextMenuID == favorite.id))
            .overlay {
                if let label = favoriteBadges.badges[favorite.id] {
                    let scale = taskbarContentScale
                    let iconSize = FavoriteMagnificationLayout.iconSize * scale
                    Text(label)
                        .font(.system(size: FavoriteShelfBadgeMetrics.fontSize * scale, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(width: FavoriteShelfBadgeMetrics.width(for: label) * scale,
                            height: FavoriteShelfBadgeMetrics.height * scale)
                        .background(Color(nsColor: favoriteShelfBadgeColor), in: Capsule())
                        .offset(x: iconSize * 0.38, y: -iconSize * 0.40)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .offset(y: favoriteIconRestOffset)
            .frame(width: MinimalTaskbarSizing.iconSlotWidth * taskbarContentScale, height: taskbarItemHeight)
            .offset(y: -taskbarVisualLift)
            .frame(height: taskbarBaseHeight)
        return Button(action: open) {
            Group {
                if usesCanvas {
                    Color.black.opacity(0.001)
                        .frame(width: MinimalTaskbarSizing.iconSlotWidth * taskbarContentScale, height: taskbarBaseHeight)
                } else if let slot {
                    MinimalWaveLayerBox(controller: waveController, role: .icon(slot: slot)) {
                        iconVisual
                    }
                    .frame(width: MinimalTaskbarSizing.iconSlotWidth * taskbarContentScale, height: taskbarBaseHeight)
                } else {
                    iconVisual
                }
            }
            .overlay(alignment: .bottom) {
                if slot == nil {
                    favoriteRunningIndicator(state: iconIndicatorState(for: favorite.id),
                        slot: slot, waveController: waveController)
                }
            }
            .overlay(alignment: .topTrailing) {
                if !usesCanvas, let shortcut { FavoriteShortcutBadge(label: shortcut, sizeScale: taskbarContentScale) }
            }
            .background(Color.black.opacity(0.001))
            .contentShape(Rectangle())
        }
        .buttonStyle(MinimalIconButtonStyle())
        .accessibilityLabel(favorite.applicationName)
        .floatingBubbleContextMenu(actions: appContextMenuActions(for: favorite), onIconClick: open,
            anchorMetrics: { minimalAnchorMetrics(slot: slot, iconSize: MinimalTaskbarSizing.applicationIconSize * taskbarContentScale, waveController: waveController) },
            onVisibilityChange: { setMinimalContextMenu(favorite.id, visible: $0) })
        .offset(x: taskbarItemOffset(for: favorite.id))
        .opacity(draggedAppKey == favorite.id && minimalRemoval.outsideSince != nil ? 0 : 1)
        .animation(draggedAppKey == favorite.id || isSettlingAppDrag ? nil : appReorderAnimation,
            value: hoverTargetAppKey)
        .transaction { transaction in
            if draggedAppKey == favorite.id && !isSettlingAppDrag {
                transaction.disablesAnimations = true
                transaction.animation = nil
            }
        }
        .zIndex(draggedAppKey == favorite.id ? 20 : 0)
        .simultaneousGesture(appReorderGesture(appKey: favorite.id, itemWidths: itemWidths,
            autoCollapsed: autoCollapsed, pickedUpIconMotion: waveController.currentMotion(at: slot)))
    }

    private func setMinimalContextMenu(_ id: String, visible: Bool) {
        if visible {
            recentAppPopoverState.isPresented = false
            favoriteFolderPopoverState.dismiss()
            minimalContextMenuID = id
        } else if minimalContextMenuID == id {
            minimalContextMenuID = nil
        }
        onRecentPopoverVisibilityChanged(visible)
    }

    private var favoriteIconRestOffset: CGFloat {
        (taskbarItemHeight - FavoriteMagnificationLayout.iconSize * taskbarContentScale) / 2
            - FavoriteMagnificationLayout.iconBottomInset * taskbarContentScale
            + (taskbarBaseHeight - taskbarItemHeight) / 2
    }

    private func isWindowEffectivelyFocused(_ window: WindowModel) -> Bool {
        if let pendingID = pendingFocusWindowID {
            return pendingID == window.id
        }
        return window.isFocused
    }

    private func iconIndicatorState(for appID: String) -> DockIconIndicatorState {
        if appID == WindowModel.trashAppKey {
            guard let trashWindow else { return .none }
            return .resolve([trashWindow], focused: isWindowEffectivelyFocused)
        }
        // WeChat calls and mini programs have their own task items.
        let useGroupKey = minimalMode || appID == WindowModel.weChatKey
        let appWindows = orderedWindows.filter { (useGroupKey ? $0.minimalGroupKey : $0.appKey) == appID }
        return .resolve(appWindows, running: runningApplicationIDs.contains(appID),
                        focused: isWindowEffectivelyFocused)
    }

    private func favoriteRunningIndicator(state: DockIconIndicatorState, slot: Int?,
                                          waveController: MinimalWaveTransformController) -> some View {
        let scale = taskbarContentScale
        let isDark = colorScheme == .dark
        let indicatorSize = state.size(scale: scale)
        let center = FavoriteMagnificationLayout.runningIndicatorCenter * scale
        let effect = FocusIndicatorEffect(rawValue: focusIndicatorEffectRaw) ?? .dropShadow
        let bottomInset = max(0, center + taskbarVisualLift - indicatorSize.height / 2)
        let baseAccent = NSColor.systemBlue
        let focusTop = Color(nsColor: baseAccent.blended(withFraction: isDark ? 0.34 : 0.24, of: .white) ?? baseAccent)
        let focusBottom = Color(nsColor: baseAccent.blended(withFraction: isDark ? 0.14 : 0.18, of: .black) ?? baseAccent)
        let shadowColor: Color = {
            guard state == .focused else { return .clear }
            switch effect {
            case .plain, .mutedBlue: return .clear
            case .dropShadow: return .black.opacity(isDark ? 0.65 : 0.35)
            case .ambientGlow:
                let glow = isDark ? (baseAccent.blended(withFraction: 0.18, of: .white) ?? baseAccent) : baseAccent
                return Color(nsColor: glow).opacity(isDark ? 0.80 : 0.45)
            case .liquidGlass, .softGradient: return .black.opacity(isDark ? 0.55 : 0.28)
            }
        }()
        let shadowRadius: CGFloat = {
            guard state == .focused else { return 0 }
            switch effect {
            case .plain, .mutedBlue: return 0
            case .dropShadow: return 2.6 * scale
            case .ambientGlow: return (isDark ? 4.5 : 3.0) * scale
            case .liquidGlass: return 2.2 * scale
            case .softGradient: return 2.4 * scale
            }
        }()
        let shadowY: CGFloat = (state == .focused && (effect == .dropShadow || effect == .liquidGlass || effect == .softGradient))
            ? 0.55 * scale : 0
        let pill = Capsule()
            .fill(state == .focused && effect == .softGradient
                  ? AnyShapeStyle(LinearGradient(colors: [focusTop, focusBottom], startPoint: .top, endPoint: .bottom))
                  : AnyShapeStyle(Color(nsColor: state.color(isDark: isDark))))
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(isDark ? 0.42 : 0.48),
                                  lineWidth: state == .focused && effect == .liquidGlass ? 0.55 * scale : 0)
            )
            .frame(width: indicatorSize.width, height: indicatorSize.height)
            .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowY)
            .padding(.bottom, bottomInset)
            .opacity(state == .none ? 0 : 1)
            .animation(reducesTaskbarMotion ? nil : .spring(response: 0.36, dampingFraction: 0.78), value: state)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        return Group {
            if let slot {
                MinimalWaveLayerBox(controller: waveController, role: .indicator(slot: slot)) {
                    Color.clear
                        .overlay(alignment: .bottom) { pill }
                }
                .frame(width: max(indicatorSize.width, 4) + 12,
                       height: center + taskbarVisualLift + max(indicatorSize.height, 4) + 8)
            } else {
                pill
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func appContextMenuActions(for favorite: FavoriteApp) -> [FavoriteShelfMenuAction] {
        let appWindows = orderedWindows.filter { $0.appKey == favorite.id }
        let pinned = settings.isFavorite(favorite.id)
        return TaskDockMenuBuilder.windowMenu(
            app: favorite, windows: appWindows, target: nil, appIcon: true,
            isRunning: runningApplicationIDs.contains(favorite.id) || !appWindows.isEmpty,
            isPinned: pinned, isSingleIcon: settings.singleIconAppIDs.contains(favorite.id),
            restorable: restorableWindowIDs, onCommand: onWindowMenu,
            onOpen: { onOpenFromApplications(favorite) },
            onTogglePinned: {
                if pinned { settings.removeFavorite(favorite) }
                else { _ = settings.addFavorite(favorite) }
                onSettingsChanged()
            },
            onToggleSingleIcon: { settings.toggleSingleIcon(for: favorite.id); onSettingsChanged() },
            onClose: {
                if let window = appWindows.first(where: { !$0.id.hasSuffix("-hidden-app") }) { onClose(window) }
            },
            onQuit: { onQuitRecentApp(favorite) }, onPerform: onPerformWindowAction)
    }

    private func applicationsContextMenuActions() -> [FavoriteShelfMenuAction] {
        TaskDockMenuBuilder.applicationsMenu(
            onOpenApplicationsFolder: {
                onPerformWindowAction {
                    NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
                }
            }
        )
    }

    private func trashContextMenuActions() -> [FavoriteShelfMenuAction] {
        TaskDockMenuBuilder.trashMenu(
            isFull: trashStatus.isFull,
            trashWindow: trashWindow,
            onSelectWindow: selectImmediately,
            onOpen: onOpenTrash,
            onRestoreLatest: onRestoreLatestTrashItem,
            onEmpty: onEmptyTrash
        )
    }

    private func taskWindowMenuActions(
        for window: WindowModel,
        groupWindows: [WindowModel],
        isCollapsedGroup: Bool
    ) -> [FavoriteShelfMenuAction] {
        let favorite = FavoriteApp(
            id: window.appKey,
            bundleIdentifier: window.bundleIdentifier,
            applicationName: window.applicationName,
            bundlePath: nil
        )
        return TaskDockMenuBuilder.windowMenu(
            app: favorite, windows: groupWindows, target: isCollapsedGroup ? nil : window, appIcon: false,
            isRunning: true, isPinned: settings.isFavorite(window.appKey),
            isSingleIcon: settings.singleIconAppIDs.contains(window.appKey),
            restorable: restorableWindowIDs, onCommand: onWindowMenu,
            onOpen: { onOpenFromApplications(favorite) },
            onTogglePinned: { toggleFavorite(window) },
            onToggleSingleIcon: { settings.toggleSingleIcon(for: window.appKey); onSettingsChanged() },
            onClose: {
                if isCollapsedGroup { onCloseGroup(groupWindows) }
                else { onClose(window) }
            },
            onQuit: { onQuitRecentApp(favorite) }, onPerform: onPerformWindowAction)
    }

    private var minimalSlotWidth: CGFloat { MinimalTaskbarSizing.iconSlotWidth * taskbarContentScale + taskbarItemSpacing }

    private var favoritePeakScale: CGFloat {
        FavoriteMagnificationLayout.configuredScale(settings.favoriteMagnificationScale,
            enabled: settings.favoriteMagnificationEnabled, reducesMotion: reducesTaskbarMotion)
    }

    private func minimalHintOverlay(_ hint: MinimalIconHint.Target, in geometry: GeometryProxy) -> some View {
        let icon = geometry[hint.bounds]
        let fontSize = SmallBubbleMetrics.fontSize
        let width = SmallBubbleMetrics.width(for: hint.title, sizeScale: taskbarPanelScale)
        let placement = SmallBubbleMetrics.placement(width: width, iconCenter: icon.midX,
            horizontalBounds: 8...max(8, geometry.size.width - 8))
        let height = SmallBubbleMetrics.height
        let top = icon.minY - SmallBubbleMetrics.iconGap - height
        return MinimalInlineHint(title: hint.title, width: width, fontSize: fontSize, arrowX: placement.arrow)
            .frame(width: width, height: height)
            .position(x: placement.left + width / 2, y: top + height / 2)
    }

    private func minimalContent(availableWidth: CGFloat) -> some View {
        let folders = settings.favoriteFolders
        let hasApps = !appGroups.isEmpty || !settings.displayedFavoriteApps.isEmpty
        let hasFolderSection = !folders.isEmpty || showsControls
        let separatorSpacing = MinimalTaskbarSizing.separatorExtraSpacing * taskbarPanelScale
        let folderSeparatorSpacing = hasApps && hasFolderSection ? separatorSpacing : 0
        let trashSeparatorSpacing = showsControls && (hasApps || hasFolderSection || !downloadTasks.isEmpty) ? separatorSpacing : 0
        let controlsSeparatorSpacing = trashSeparatorSpacing
        // The panel grows over a short animation after a new window appears.
        // Lay out against its target width so that temporary clipping cannot
        // be mistaken for a real task-item overflow and collapse an app group.
        let horizontalClearance = MinimalTaskbarSizing.hoverSideClearance(for: taskbarPanelScale)
        let screenWidth = NSScreen.screens.first?.frame.width ?? availableWidth
        let targetWidth = min(screenWidth, minimalIdleWidth + 2 * horizontalClearance)
        let layoutWidth = max(availableWidth, targetWidth)
        let clearance = max(0, min(horizontalClearance,
            (layoutWidth - minimalIdleWidth) / 2))
        let downloadsWidth = MinimalTaskbarSizing.downloadLaneWidth(
            taskWidths: downloadTasks.map(downloadItemWidth), fontSize: settings.taskbarItemFontSize, scale: taskbarPanelScale)
            + (syncBadge == nil ? 0 : syncWidth + taskbarItemSpacing)
            + (currentMusic == nil ? 0 : musicCapsuleWidth + taskbarItemSpacing)
        let fixedWidth = (MinimalTaskbarSizing.utilitiesWidth + MinimalTaskbarSizing.contentInset)
            * taskbarPanelScale + downloadsWidth + controlsSeparatorSpacing
        let laneWidth = max(0, layoutWidth - 2 * clearance - fixedWidth - 2 * effectiveSideInset
            - 2 * MinimalTaskbarSizing.contentInset * taskbarPanelScale)
        let (autoCollapsed, widths) = fittedTaskLayout(for: max(0, laneWidth - folderSeparatorSpacing))
        let layout = taskbarAppGroupLayout(itemWidths: widths, autoCollapsed: autoCollapsed)
        let groupsByID = Dictionary(uniqueKeysWithValues: appGroups.map { ($0.id, $0) })
        let launcherKeys = Set(groupsByID.values.filter { settings.needsGroupLauncher($0.id, windows: $0.windows) }.map(\.id))
        let appsButtonWidth = MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale
        let appsButtonStep: CGFloat = showsControls ? appsButtonWidth + taskbarItemSpacing : 0
        let locksFinderAtZero = layout.keys.first == "com.apple.finder" ? 1 : 0
        var smsSlot: Int?
        var appSlots: [String: Int] = [:]
        var taskSlots: [String: Int] = [:]
        var yieldingTaskSlots = Set<Int>()
        var fixedScaleSlots = Set<Int>()
        var outerVirtualSlots = Set<Int>()
        var appCenters: [CGFloat?] = []
        var appWidths: [CGFloat] = []
        var appSlotWidths: [CGFloat] = []
        var stationaryTaskBounds: [Int: ClosedRange<CGFloat>] = [:]
        var taskHoverRanges: [String: Range<CGFloat>] = [:]
        let exitWidthScaled = CGFloat(min(max(virtualIconExitWidth, 0), 120)) * taskbarContentScale
        let enterWidthScaled = CGFloat(min(max(virtualIconEnterWidth, 0), 120)) * taskbarContentScale
        let maxEdgeWidth = max(exitWidthScaled, enterWidthScaled)
        let outerEdgeWidth = virtualIconEnabled ? min(maxEdgeWidth, max(0, clearance - 2)) : 0
        let firstItemMinX: CGFloat? = layout.minXs.first ?? (hasFolderSection ? 0 : nil)
        if outerEdgeWidth >= 0.5, let firstAppMinX = firstItemMinX {
            let outerCount = max(1, Int(ceil(outerEdgeWidth / (minimalSlotWidth * 1.4))))
            let outerStep = outerEdgeWidth / CGFloat(outerCount)
            for v in 0..<outerCount {
                let slot = appCenters.count
                fixedScaleSlots.insert(slot)
                outerVirtualSlots.insert(slot)
                let offsetFromEdge = CGFloat(outerCount - v) - 0.5
                appCenters.append(firstAppMinX - offsetFromEdge * outerStep)
                appWidths.append(outerStep)
                appSlotWidths.append(outerStep)
            }
        }
        for index in layout.keys.indices {
            let key = layout.keys[index]
            let showsCode = currentCode != nil && key == SMSCodeStore.appID
            if showsCode {
                let slot = appCenters.count
                smsSlot = slot
                if magnificationPushesTasks { yieldingTaskSlots.insert(slot) }
                stationaryTaskBounds[slot] = layout.minXs[index]...(layout.minXs[index] + smsWidth)
                appCenters.append(nil)
                appWidths.append(0)
                appSlotWidths.append(0)
                if !launcherKeys.contains(key) { continue }
            }
            if let group = groupsByID[key], showsAsTaskCapsulesInMinimalMode(group) {
                if launcherKeys.contains(key) && !showsCode {
                    appSlots[key] = appCenters.count
                    appCenters.append(layout.minXs[index] + (minimalSlotWidth - taskbarItemSpacing) / 2)
                    appWidths.append(MinimalTaskbarSizing.applicationIconSize * taskbarContentScale)
                    appSlotWidths.append(minimalSlotWidth)
                }
                if usesSingleIcon(group) {
                    let displayed = isCollapsed(group, autoCollapsed: autoCollapsed)
                        ? Array(group.windows.prefix(1)) : group.windows
                    var start = layout.minXs[index]
                    for window in displayed {
                        let width = widths[window.id] ?? 0
                        taskSlots[window.id] = appCenters.count
                        appCenters.append(start + width / 2)
                        appWidths.append(width)
                        appSlotWidths.append(width + taskbarItemSpacing)
                        start += width + taskbarItemSpacing
                    }
                } else {
                    // Place 1 one-way invisible virtual slot (40pt) at each edge of the task
                    // group, with a yielding middle barrier so leaving the edge lets the wave settle.
                    let groupMinX = layout.minXs[index] + (showsCode ? smsWidth + taskbarItemSpacing : (launcherKeys.contains(key) ? minimalSlotWidth : 0))
                    let groupMaxX = layout.maxXs[index]
                    if isCollapsed(group, autoCollapsed: autoCollapsed) {
                        taskHoverRanges[key] = groupMinX..<max(groupMinX, groupMaxX)
                    } else {
                        var x = groupMinX
                        for window in group.windows {
                            let end = x + max(0, widths[window.id] ?? 0)
                            taskHoverRanges[window.id] = x..<end
                            x = end + taskbarItemSpacing
                        }
                    }
                    let groupWidth = max(0, groupMaxX - groupMinX)
                    let clampedEdgeWidth = min(maxEdgeWidth, groupWidth * 0.48)
                    if !virtualIconEnabled || clampedEdgeWidth < 0.5 {
                        let slot = appCenters.count
                        if magnificationPushesTasks { yieldingTaskSlots.insert(slot) }
                        stationaryTaskBounds[slot] = groupMinX...groupMaxX
                        for window in group.windows { taskSlots[window.id] = slot }
                        appCenters.append(nil)
                        appWidths.append(0)
                        appSlotWidths.append(0)
                    } else {
                        let slotCount = max(1, Int(ceil(clampedEdgeWidth / (minimalSlotWidth * 1.4))))
                        let step = clampedEdgeWidth / CGFloat(slotCount)
                        for v in 0..<slotCount {
                            let slot = appCenters.count
                            fixedScaleSlots.insert(slot)
                            appCenters.append(groupMinX + (CGFloat(v) + 0.5) * step)
                            appWidths.append(step)
                            appSlotWidths.append(step)
                        }

                        let middleSlot = appCenters.count
                        if magnificationPushesTasks { yieldingTaskSlots.insert(middleSlot) }
                        stationaryTaskBounds[middleSlot] = groupMinX...groupMaxX
                        for window in group.windows { taskSlots[window.id] = middleSlot }
                        appCenters.append(nil)
                        appWidths.append(0)
                        appSlotWidths.append(0)

                        for v in 0..<slotCount {
                            let slot = appCenters.count
                            fixedScaleSlots.insert(slot)
                            let offsetFromRight = CGFloat(slotCount - v) - 0.5
                            appCenters.append(groupMaxX - offsetFromRight * step)
                            appWidths.append(step)
                            appSlotWidths.append(step)
                        }
                    }
                }
            } else {
                appSlots[key] = appCenters.count
                appCenters.append((layout.minXs[index] + layout.maxXs[index]) / 2)
                appWidths.append(MinimalTaskbarSizing.applicationIconSize * taskbarContentScale)
                appSlotWidths.append(minimalSlotWidth)
            }
        }
        let appsMaxX: CGFloat = layout.maxXs.last ?? -taskbarItemSpacing
        let folderStart = appsMaxX + taskbarItemSpacing + folderSeparatorSpacing
        let folderStep = MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale + taskbarItemSpacing
        let folderCenters = folders.indices.map { index in
            folderStart + CGFloat(index) * folderStep + MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale / 2
        }
        let recentCenterX: CGFloat? = showsControls
            ? folderStart + CGFloat(folders.count) * folderStep + appsButtonWidth / 2
            : nil
        let inset = MinimalTaskbarSizing.contentInset * taskbarPanelScale
        let origin = minimalIconLaneOrigin ?? clearance + inset
        let scrollWidth = clearance + 2 * inset + laneWidth + appsButtonStep
        let canvasWidth = max(0, availableWidth - 2 * effectiveSideInset)
        let contentEnd: CGFloat = recentCenterX.map { $0 + appsButtonWidth / 2 }
            ?? folderCenters.last.map { $0 + MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale / 2 }
            ?? max(0, appsMaxX)
        let showsInlineControls = showsControls && contentEnd <= laneWidth + appsButtonStep + 0.5
        let separatesControls = hasActivityItems || (showsControls && !showsInlineControls)
        var slotCenters = (appCenters + folderCenters.map(Optional.some)).map { $0.map { $0 + origin } }
        var iconWidths = appWidths + Array(repeating: MinimalTaskbarSizing.folderIconSize * taskbarContentScale, count: folderCenters.count)
        var slotWidths = appSlotWidths + Array(repeating: minimalSlotWidth, count: folderCenters.count)
        let recentSlot: Int
        if let recentCenterX {
            recentSlot = slotCenters.count
            slotCenters.append(recentCenterX + origin)
            iconWidths.append(FavoriteMagnificationLayout.iconSize * taskbarContentScale)
            slotWidths.append(minimalSlotWidth)
        } else {
            recentSlot = -1
        }
        var hitRanges: [Range<CGFloat>?] = zip(slotCenters, slotWidths).map { center, width in
            guard let center else { return nil }
            let lower = max(0, center - width / 2)
            let upper = min(scrollWidth, center + width / 2)
            return lower < upper ? lower..<upper : nil
        }
        if separatesControls {
            if magnificationPushesTasks, showsControls { yieldingTaskSlots.insert(slotCenters.count) }
            slotCenters.append(nil)
            iconWidths.append(0)
            slotWidths.append(0)
            hitRanges.append(nil)
        }
        let trashSlot = slotCenters.count
        if showsControls {
            let controlsStart = showsInlineControls ? origin + contentEnd : scrollWidth
            let trashStart = controlsStart + taskbarItemSpacing + downloadsWidth + trashSeparatorSpacing
            let trashSlotWidth = MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale
            slotCenters.append(trashStart + trashSlotWidth / 2)
            iconWidths.append(FavoriteMagnificationLayout.iconSize * taskbarContentScale)
            slotWidths.append(trashSlotWidth)
            hitRanges.append(trashStart..<(trashStart + trashSlotWidth))
            if outerEdgeWidth >= 0.5 {
                let rightBoundary = trashStart + trashSlotWidth
                let availableRight = max(0, canvasWidth - rightBoundary)
                let clampedRightWidth = min(outerEdgeWidth, availableRight)
                if clampedRightWidth >= 0.5 {
                    let outerCount = max(1, Int(ceil(clampedRightWidth / (minimalSlotWidth * 1.4))))
                    let outerStep = clampedRightWidth / CGFloat(outerCount)
                    for v in 0..<outerCount {
                        let slot = slotCenters.count
                        fixedScaleSlots.insert(slot)
                        outerVirtualSlots.insert(slot)
                        let lower = rightBoundary + CGFloat(v) * outerStep
                        let upper = lower + outerStep
                        slotCenters.append((lower + upper) / 2)
                        iconWidths.append(outerStep)
                        slotWidths.append(outerStep)
                        hitRanges.append(lower..<upper)
                    }
                }
            }
        }
        let dividerHalfGap = (taskbarItemSpacing + separatorSpacing) / 2
        var separatorDistances: [Int: CGFloat] = [:]
        if folderSeparatorSpacing > 0 {
            separatorDistances[appCenters.count] = MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale / 2 + dividerHalfGap
        }
        if showsControls && trashSeparatorSpacing > 0 {
            separatorDistances[trashSlot] = MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale / 2 + dividerHalfGap
        }
        // Hand the hint straight to the next icon when crossing the spacing.
        for index in hitRanges.indices.dropFirst() {
            guard let previous = hitRanges[index - 1], let next = hitRanges[index],
                  next.lowerBound > previous.upperBound,
                  next.lowerBound - previous.upperBound <= taskbarItemSpacing + separatorSpacing + 0.001 else { continue }
            let boundary = (previous.upperBound + next.lowerBound) / 2
            hitRanges[index - 1] = previous.lowerBound..<boundary
            hitRanges[index] = boundary..<next.upperBound
        }
        let peakScale = favoritePeakScale
        // Follow the live wave overflow frame-by-frame rather than reserving a
        // worst-case trailing gap, so task items stay snug beside the rightmost icon.
        let trailingReservations: [Int: CGFloat] = [:]
        let displayedFavorites = settings.minimalFavorites(for: windows)
        let favoritesByID = Dictionary(uniqueKeysWithValues: displayedFavorites.map { ($0.id, $0) })
        let groupStarts = Dictionary(uniqueKeysWithValues: zip(layout.keys, layout.minXs))
        let groupEnds = Dictionary(uniqueKeysWithValues: zip(layout.keys, layout.maxXs))
        let folderIconWidth = MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale
        func insertion(at x: CGFloat) -> (app: Int, folder: Int) {
            let app = max(locksFinderAtZero, layout.keys.indices.filter {
                x >= (layout.minXs[$0] + layout.maxXs[$0]) / 2
            }.count)
            let folder = folderCenters.filter { x >= $0 }.count
            return (app, folder)
        }
        func updateInsertionPreview(at x: CGFloat?) {
            guard let x else {
                minimalDropCounts = nil
                minimalDropGaps = [:]
                return
            }
            let position = insertion(at: x)
            if minimalDropCounts == nil {
                let urls = NSPasteboard(name: .drag)
                    .readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
                let supported = FavoriteShelfDrop.supportedURLs(urls)
                let apps = supported.filter { $0.pathExtension.lowercased() == "app" }.count
                minimalDropCounts = (apps, supported.count - apps)
            }
            let counts = minimalDropCounts ?? (0, 0)
            let unknown = counts.apps + counts.folders == 0
            var gaps: [CGFloat: Int] = [:]
            if counts.apps > 0 || (unknown && x < folderStart) {
                let appX: CGFloat
                if position.app < layout.keys.count {
                    appX = layout.minXs[position.app]
                } else {
                    appX = appsMaxX + taskbarItemSpacing
                }
                gaps[appX, default: 0] += max(1, counts.apps)
            }
            if counts.folders > 0 || (unknown && x >= folderStart) {
                let folderX = folderStart + CGFloat(position.folder) * folderStep
                gaps[folderX, default: 0] += max(1, counts.folders)
            }
            if gaps != minimalDropGaps { minimalDropGaps = gaps }
        }
        func gapOffset(for x: CGFloat) -> CGFloat {
            CGFloat(minimalDropGaps.reduce(0) { $0 + ($1.key <= x + 0.001 ? $1.value : 0) })
                * minimalSlotWidth
        }
        let headroom = FavoriteMagnificationLayout.headroom(for: taskbarPanelScale, peakScale: peakScale)
        var slotTitles: [Int: String] = [:]
        for key in layout.keys {
            if let slot = appSlots[key] {
                if let fav = favoritesByID[key] { slotTitles[slot] = fav.applicationName }
                else if let win = groupsByID[key]?.windows.first { slotTitles[slot] = win.applicationName }
            }
        }
        for (index, folder) in folders.enumerated() {
            if favoriteFolderPopoverState.activeFolder?.id != folder.id {
                slotTitles[appCenters.count + index] = folder.name
            }
        }
        if showsControls {
            slotTitles[recentSlot] = "应用程序"
            slotTitles[trashSlot] = "废纸篓"
        }
        let draggedSlot: Int? = draggedAppKey.flatMap { key in
            if let s = appSlots[key] { return s }
            if let folderIdx = folders.firstIndex(where: { folderDragKey($0) == key }) {
                return appCenters.count + folderIdx
            }
            return nil
        }
        var minimalShortcutMap: [String: String] = [:]
        if !settings.activeFavoriteShortcutIndices.isEmpty {
            let targets = settings.minimalShortcutTargets(windows: windows, autoCollapsed: autoCollapsed)
            let labels = OptionWindowHotKeyMonitor.favoriteShortcutLabels
            for (idx, target) in targets.prefix(labels.count).enumerated() {
                if settings.activeFavoriteShortcutIndices.contains(idx + 1) {
                    minimalShortcutMap[target.itemKey] = labels[idx]
                }
            }
        }
        var canvasSlots: [MinimalCanvasSlotDescriptor] = []
        for key in layout.keys {
            guard let slot = appSlots[key] else { continue }
            let group = groupsByID[key]
            let window = group?.windows.first
            guard let favorite = favoritesByID[key] ?? window.map({
                FavoriteApp(id: key, bundleIdentifier: $0.bundleIdentifier,
                    applicationName: $0.applicationName, bundlePath: nil)
            }) else { continue }
            let start = groupStarts[key] ?? 0
            let hasAvatar = !launcherKeys.contains(key) && window.flatMap { browserProfileAvatars.avatar(for: $0) } != nil
            let isDraggedOutside = draggedAppKey == key && minimalRemoval.outsideSince != nil
            let slotShortcut = minimalShortcutMap["app:\(favorite.id)"]
                ?? window.flatMap { minimalShortcutMap["win:\($0.id)"] }
            canvasSlots.append(MinimalCanvasSlotDescriptor(
                slot: slot,
                item: .app(favorite),
                isControl: false,
                indicatorState: iconIndicatorState(for: favorite.id),
                badgeLabel: favoriteBadges.badges[favorite.id],
                shortcutLabel: slotShortcut,
                isDimmed: minimalContextMenuID == favorite.id,
                isHidden: isDraggedOutside || hasAvatar,
                showsIndicatorWhenHidden: hasAvatar && !isDraggedOutside,
                showsVoiceBadge: group?.windows.contains(where: WeChatVoiceChatPolicy.matches) == true,
                extraOffsetX: taskbarItemOffset(for: favorite.id) + gapOffset(for: start)
            ))
        }
        for (index, folder) in folders.enumerated() {
            let slot = appCenters.count + index
            let key = folderDragKey(folder)
            canvasSlots.append(MinimalCanvasSlotDescriptor(
                slot: slot,
                item: .folder(folder),
                isControl: false,
                indicatorState: .none,
                badgeLabel: nil,
                shortcutLabel: minimalShortcutMap["folder:\(folder.id)"],
                isDimmed: minimalContextMenuID == folder.id || favoriteFolderPopoverState.activeFolder?.id == folder.id,
                isHidden: draggedAppKey == key && minimalRemoval.outsideSince != nil,
                extraOffsetX: taskbarItemOffset(for: key) + gapOffset(for: folderCenters[index] - folderIconWidth / 2)
            ))
        }
        if showsControls {
            if recentSlot >= 0 {
                canvasSlots.append(MinimalCanvasSlotDescriptor(
                    slot: recentSlot,
                    item: .applications,
                    isControl: false,
                    indicatorState: .none,
                    badgeLabel: nil,
                    isDimmed: recentAppPopoverState.isPresented,
                    isHidden: false,
                    extraOffsetX: 0
                ))
            }
            canvasSlots.append(MinimalCanvasSlotDescriptor(
                slot: trashSlot,
                item: .trash(isFull: trashStatus.isFull),
                isControl: true,
                indicatorState: iconIndicatorState(for: WindowModel.trashAppKey),
                badgeLabel: nil,
                isDimmed: minimalContextMenuID == WindowModel.trashAppKey,
                isHidden: false,
                extraOffsetX: 0
            ))
        }
        var canvasSeparators: [MinimalCanvasSeparatorDescriptor] = []
        if folderSeparatorSpacing > 0,
           slotCenters.indices.contains(appCenters.count),
           let folderCenter = slotCenters[appCenters.count],
           let distance = separatorDistances[appCenters.count] {
            canvasSeparators.append(MinimalCanvasSeparatorDescriptor(
                id: "minimal:sep:folders",
                isControl: false,
                restingCenterX: folderCenter - distance,
                rightSlot: appCenters.count,
                leftSlot: appCenters.count - 1,
                usesDownloadOffset: false
            ))
        }
        if showsControls && trashSeparatorSpacing > 0,
           slotCenters.indices.contains(trashSlot),
           let trashCenter = slotCenters[trashSlot] {
            let lastLaneSlot = recentSlot >= 0 ? recentSlot : (appCenters.count + folders.count - 1)
            canvasSeparators.append(MinimalCanvasSeparatorDescriptor(
                id: "minimal:sep:trash",
                isControl: true,
                restingCenterX: trashCenter - (MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale / 2 + dividerHalfGap),
                rightSlot: trashSlot,
                leftSlot: showsInlineControls && !hasActivityItems && lastLaneSlot >= 0 ? lastLaneSlot : nil,
                usesDownloadOffset: hasActivityItems
            ))
        }
        let waveSpec = MinimalWaveLayoutSpec(
            slotCenters: slotCenters,
            iconWidths: iconWidths,
            slotWidths: slotWidths,
            slotTitles: slotTitles,
            stationaryTaskBounds: stationaryTaskBounds,
            separatorDistances: separatorDistances,
            trailingReservations: trailingReservations,
            yieldingTaskSlots: yieldingTaskSlots,
            fixedScaleSlots: fixedScaleSlots,
            outerVirtualSlots: outerVirtualSlots,
            minimalSlotWidth: minimalSlotWidth,
            taskbarContentScale: taskbarContentScale,
            taskbarPanelScale: taskbarPanelScale,
            peakScale: peakScale,
            clearance: clearance,
            inset: inset,
            origin: origin,
            scrollWidth: scrollWidth,
            canvasWidth: canvasWidth,
            showsControls: showsControls,
            showsInlineControls: showsInlineControls,
            recentSlot: recentSlot,
            trashSlot: trashSlot,
            lastFolderSlot: recentSlot >= 0 ? recentSlot : (folders.isEmpty ? nil : appCenters.count + folders.count - 1),
            lastFolderCenter: recentCenterX ?? folderCenters.last,
            downloadsWidth: downloadsWidth,
            downloadTasksEmpty: !hasActivityItems,
            recentSeparatorSpacing: trashSeparatorSpacing,
            taskbarItemSpacing: taskbarItemSpacing,
            draggedSlot: draggedSlot,
            draggedIconMotion: draggedIconMotion,
            isReordering: draggedAppKey != nil,
            isSettlingReorder: isSettlingAppDrag,
            contextMenuOpen: minimalContextMenuID != nil || recentAppPopoverState.isPresented || favoriteFolderPopoverState.isPresented,
            suppressRecentHint: recentAppPopoverState.isPresented
                || recentAppHoverBehavior == RecentAppHoverBehavior.programList.rawValue,
            taskbarBaseHeight: taskbarBaseHeight,
            taskbarVisualLift: taskbarVisualLift,
            favoriteIconRestOffset: favoriteIconRestOffset,
            calendarIconDate: Date(),
            capsuleIDs: Set(layout.keys.filter { appSlots[$0] == nil }),
            animateCollapse: capsuleToIconAnimation && !systemReduceMotion && draggedAppKey == nil,
            canvasSlots: canvasSlots,
            canvasSeparators: canvasSeparators
        )
        let idleGlassInsets = CGSize(width: clearance, height: clearance)
        return MinimalIconWaveView(onMotion: onMinimalHoverMotion) { waveController in
            waveController.onResizeTaskbarHeight = onResizeTaskbarHeight
            waveController.updateSpec(waveSpec)
            let controls = AnyView(HStack(spacing: taskbarItemSpacing) {
                if showsControls {
                    if hasActivityItems {
                        MinimalWaveLayerBox(controller: waveController, role: .downloads, passesThroughHitTest: false) {
                            HStack(spacing: taskbarItemSpacing) {
                                syncCapsule
                                musicCapsule
                                if downloadTasks.count > 3 {
                                    downloadGroupButton
                                } else {
                                    ForEach(downloadTasks) { downloadTaskTile($0) }
                                }
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    minimalTrashButton(slot: trashSlot, waveController: waveController)
                        .padding(.leading, trashSeparatorSpacing)
                }
                }
                .fixedSize(horizontal: true, vertical: false))
            let appLane = AnyView(HStack(spacing: taskbarItemSpacing) {
                ForEach(layout.keys, id: \.self) { key in
                    let group = groupsByID[key]
                    let window = group?.windows.first
                    let favorite = favoritesByID[key] ?? window.map {
                        FavoriteApp(id: key, bundleIdentifier: $0.bundleIdentifier,
                            applicationName: $0.applicationName, bundlePath: nil)
                    }
                    let start = groupStarts[key] ?? 0
                    let hasLauncher = launcherKeys.contains(key)
                    let showsCode = key == SMSCodeStore.appID && smsSlot != nil
                    let launcherWidth = showsCode ? smsWidth + taskbarItemSpacing : minimalSlotWidth
                    let groupWidth = max(0, (groupEnds[key] ?? start) - start - (hasLauncher ? launcherWidth : 0))
                    HStack(spacing: 0) {
                        if showsCode, let smsSlot {
                            MinimalWaveLayerBox(controller: waveController, role: .task(slot: smsSlot), passesThroughHitTest: false) {
                                smsCapsule
                            }
                            .frame(width: smsWidth, height: taskbarBaseHeight)
                            .padding(.trailing, hasLauncher ? taskbarItemSpacing : 0)
                        }
                        if let group, showsAsTaskCapsulesInMinimalMode(group), !showsCode || hasLauncher {
                            if hasLauncher, !showsCode, let favorite {
                                minimalAppButton(favorite, window: nil, itemWidths: widths,
                                    autoCollapsed: autoCollapsed, slot: appSlots[key], shortcut: minimalShortcutMap["app:\(key)"],
                                    waveController: waveController)
                                    .padding(.trailing, taskbarItemSpacing)
                            }
                            let groupTaskSlot = group.windows.first.flatMap { taskSlots[$0.id] }
                            if let groupTaskSlot {
                                MinimalWaveLayerBox(controller: waveController, role: .task(slot: groupTaskSlot), passesThroughHitTest: false) {
                                    windowGroup(group, itemWidths: widths, autoCollapsed: autoCollapsed,
                                        shortcutLabels: minimalShortcutMap)
                                }
                                .frame(width: groupWidth, height: taskbarBaseHeight)
                            } else {
                                windowGroup(group, itemWidths: widths, autoCollapsed: autoCollapsed,
                                    shortcutLabels: minimalShortcutMap)
                            }
                        } else if !showsCode, let favorite {
                            let slot = appSlots[key]
                            let slotShortcut = minimalShortcutMap["app:\(favorite.id)"]
                                ?? window.flatMap { minimalShortcutMap["win:\($0.id)"] }
                            minimalAppButton(favorite, window: window, itemWidths: widths,
                                autoCollapsed: autoCollapsed, slot: slot, shortcut: slotShortcut, waveController: waveController)
                        }
                    }
                    .modifier(TaskRepresentationTransition(capsule: appSlots[key] == nil,
                        enabled: waveSpec.animateCollapse,
                        profileIcon: window.flatMap { browserProfileAvatars.avatar(for: $0) } != nil))
                    .offset(x: gapOffset(for: start))
                }
                ForEach(Array(folders.enumerated()), id: \.element.id) { index, folder in
                    let slot = appCenters.count + index
                    let key = folderDragKey(folder)
                    let followsDrag = draggedAppKey == key
                    minimalFolderButton(folder, slot: slot, waveController: waveController)
                        .offset(x: taskbarItemOffset(for: key)
                            + gapOffset(for: folderCenters[index] - folderIconWidth / 2))
                        .opacity(followsDrag && minimalRemoval.outsideSince != nil ? 0 : 1)
                        .zIndex(followsDrag ? 20 : 0)
                        .animation(followsDrag ? nil : appReorderAnimation, value: hoverTargetAppKey)
                        .simultaneousGesture(appReorderGesture(appKey: key, itemWidths: widths,
                            autoCollapsed: autoCollapsed, pickedUpIconMotion: waveController.currentMotion(at: slot), folder: folder))
                        .padding(.leading, index == 0 ? folderSeparatorSpacing : 0)
                }
                if showsControls && recentSlot >= 0 {
                    recentApplicationsButton(
                        showsInlineNameHint: false,
                        isFavoriteMagnifying: false,
                        waveController: waveController,
                        waveSlot: recentSlot)
                        .padding(.leading, folders.isEmpty ? folderSeparatorSpacing : 0)
                }
            }
            .frame(minWidth: showsInlineControls ? nil : laneWidth + appsButtonStep, alignment: .leading)
            .frame(height: taskbarBaseHeight)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: MinimalIconLaneOrigin.self,
                        value: geometry.frame(in: .named(minimalIconLaneSpace)).minX)
                }
            }
            .overlay(alignment: .leading) {
                ForEach(minimalDropGaps.keys.sorted(), id: \.self) { x in
                    let count = minimalDropGaps[x] ?? 0
                    let width = CGFloat(count) * minimalSlotWidth
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.accentColor.opacity(0.75), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .frame(width: max(0, width - taskbarItemSpacing), height: taskbarItemHeight)
                        .offset(x: x + gapOffset(for: x) - width)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: ["public.file-url"], delegate: MinimalFavoriteDropDelegate(
                preview: updateInsertionPreview(at:),
                accept: { providers, x in
                    let position = insertion(at: x)
                    return acceptFileDrop(providers) { urls in
                        addFavoriteURLs(urls, appIndex: settings.favoriteApps.count, folderIndex: position.folder,
                            minimalOrder: layout.keys, at: position.app)
                    }
                })))
            return HStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: taskbarItemSpacing) {
                        appLane
                        if showsInlineControls { controls }
                    }
                    .padding(.horizontal, MinimalTaskbarSizing.contentInset * taskbarPanelScale)
                    .padding(.leading, clearance)
                    .padding(.trailing, showsInlineControls ? clearance : 0)
                    .padding(.top, headroom)
                }
                .frame(height: taskbarBaseHeight + headroom)
                .frame(width: showsInlineControls ? canvasWidth : scrollWidth)
                .frame(height: taskbarBaseHeight, alignment: .bottom)
                if showsControls && !showsInlineControls {
                    MinimalWaveLayerBox(controller: waveController, role: .controlsContainer, passesThroughHitTest: false) {
                        controls
                            .padding(.leading, taskbarItemSpacing)
                            .padding(.trailing, inset + clearance)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(height: taskbarBaseHeight)
            .onDisappear {
                clearMinimalRemoval()
                updateInsertionPreview(at: nil)
            }
            .background(alignment: .bottom) {
                MinimalIconRowTracker(slotCenters: slotCenters, hitRanges: hitRanges,
                    taskRanges: taskHoverRanges, taskOrigin: origin,
                    virtualSlots: fixedScaleSlots,
                    virtualExitWidth: CGFloat(min(max(virtualIconExitWidth, 0), 120)) * taskbarContentScale,
                    virtualExitFalloff: CGFloat(min(max(virtualIconExitFalloff, 0.5), 4.0)),
                    virtualEnterWidth: CGFloat(min(max(virtualIconEnterWidth, 0), 120)) * taskbarContentScale,
                    virtualEnterFalloff: CGFloat(min(max(virtualIconEnterFalloff, 0.5), 4.0)),
                    baseHeight: taskbarBaseHeight,
                    waveController: waveController,
                    tracksPosition: peakScale > 1,
                    isFrozen: minimalContextMenuID != nil || recentAppPopoverState.isPresented || favoriteFolderPopoverState.isPresented,
                    followsDrag: peakScale > 1 && draggedAppKey != nil && !isSettlingAppDrag,
                    onFrame: { waveController.apply(frame: $0) })
                .frame(width: canvasWidth, height: taskbarBaseHeight + headroom)
            }
            .coordinateSpace(name: minimalIconLaneSpace)
            .onPreferenceChange(MinimalIconLaneOrigin.self) { minimalIconLaneOrigin = $0 }
            .overlay(alignment: .bottom) {
                MinimalDockCanvasOverlay(controller: waveController)
                    .frame(width: canvasWidth, height: taskbarBaseHeight + headroom)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay {
                MinimalWaveHintOverlay(controller: waveController)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .background {
                taskbarSurface(glassInsets: idleGlassInsets, waveController: waveController)
            }
        }
    }

    private func minimalSeparator(gap: CGFloat, role: MinimalWaveTargetRole,
                                  waveController: MinimalWaveTransformController) -> some View {
        let width = FavoriteShelfSeparator.width * taskbarPanelScale
        let height = FavoriteShelfSeparator.height * taskbarPanelScale
        let bottom = FavoriteShelfSeparator.bottomInset * taskbarPanelScale + taskbarVisualLift
        return MinimalWaveLayerBox(controller: waveController, role: role) {
            Capsule().fill(Color(nsColor: favoriteShelfSeparatorColor))
                .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .offset(x: -(gap + width) / 2, y: taskbarBaseHeight / 2 - bottom - height / 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func minimalFolderButton(_ folder: FavoriteFolder, slot: Int,
                                     waveController: MinimalWaveTransformController) -> some View {
        let iconSize = MinimalTaskbarSizing.folderIconSize * taskbarContentScale
        let presentPopover = {
            recentAppPopoverState.isPresented = false
            let anchor = minimalAnchorMetrics(slot: slot, iconSize: iconSize, waveController: waveController)
            favoriteFolderPopoverState.present(folder, anchorOffset: anchor.offset, anchorSize: anchor.size)
        }
        let handleLeftClick = {
            if FavoriteFolderClickBehavior.effective(for: folder) == .openInFinder {
                favoriteFolderPopoverState.dismiss()
                onOpenFolder(folder)
            } else {
                recentAppPopoverState.isPresented = false
                let anchor = minimalAnchorMetrics(slot: slot, iconSize: iconSize, waveController: waveController)
                favoriteFolderPopoverState.toggle(folder, anchorOffset: anchor.offset, anchorSize: anchor.size)
            }
        }
        let isPopoverOpen = Binding<Bool>(
            get: { favoriteFolderPopoverState.activeFolder?.id == folder.id },
            set: { newValue in
                if !newValue && favoriteFolderPopoverState.activeFolder?.id == folder.id {
                    favoriteFolderPopoverState.dismiss()
                    onRecentPopoverVisibilityChanged(false)
                }
            }
        )
        return Button(action: handleLeftClick) {
            Color.black.opacity(0.001)
                .frame(width: MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale, height: taskbarBaseHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(MinimalIconButtonStyle())
        .accessibilityLabel(folder.name)
        .floatingBubbleWindow(
            isPresented: isPopoverOpen,
            anchorOffset: favoriteFolderPopoverState.anchorOffset,
            anchorSize: favoriteFolderPopoverState.anchorSize,
            locksPositionWhileVisible: true
        ) {
            FavoriteFolderPopoverContent(
                rootFolder: folder,
                onDismiss: {
                    favoriteFolderPopoverState.dismiss()
                    onRecentPopoverVisibilityChanged(false)
                },
                onPerformAction: onPerformWindowAction
            )
        }
        .floatingBubbleContextMenu(
            actions: FavoriteFolderClickBehavior.contextMenuActions(
                for: folder,
                onOpenInFinder: { onOpenFolder(folder) },
                onOpenPopover: { DispatchQueue.main.async { presentPopover() } },
                onRemove: {
                    settings.removeFavoriteFolder(folder)
                    onSettingsChanged()
                }
            ),
            onIconClick: handleLeftClick,
            anchorMetrics: { minimalAnchorMetrics(slot: slot, iconSize: iconSize, waveController: waveController) },
            onVisibilityChange: { setMinimalContextMenu(folder.id, visible: $0) }
        )
    }

    private func minimalTrashButton(slot: Int, waveController: MinimalWaveTransformController) -> some View {
        Button(action: onOpenTrash) {
            Color.black.opacity(0.001)
                .frame(width: MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale, height: taskbarBaseHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(MinimalIconButtonStyle())
        .accessibilityLabel("废纸篓")
        .floatingBubbleContextMenu(actions: trashContextMenuActions(), onIconClick: onOpenTrash,
            anchorMetrics: { minimalAnchorMetrics(slot: slot, iconSize: FavoriteMagnificationLayout.iconSize * taskbarContentScale, waveController: waveController) },
            onVisibilityChange: { setMinimalContextMenu(WindowModel.trashAppKey, visible: $0) })
        .onDrop(of: ["public.file-url"], isTargeted: nil) { providers in
            acceptFileDrop(providers) { urls in
                do {
                    _ = try TrashActions.moveToTrash(urls.filter(\.isFileURL))
                    trashStatus.refresh(force: true)
                } catch { NSAlert(error: error).runModal() }
            }
        }
    }

    private var hidesActivityCapsule: Bool { minimalMode && !minimalTaskCapsuleEnabled }
    private var activityIconSize: CGFloat {
        (hidesActivityCapsule ? FavoriteMagnificationLayout.iconSize : TaskbarItemSizing.capsuleIconSize) * taskbarContentScale
    }
    private func activityStyle(progress: Double? = nil, expanded: Bool = false) -> TaskActivityStyle {
        TaskActivityStyle(scale: taskbarContentScale, height: windowCapsuleHeight,
            hiddenBackground: hidesActivityCapsule, distinct: minimalDistinctItems,
            transparency: settings.transparency(in: .taskbar), progress: progress, expanded: expanded)
    }

    private func downloadTaskTile(_ task: BrowserDownloadTask) -> some View {
        DownloadTaskItemView(task: task, width: downloadItemWidth(task),
            height: windowCapsuleHeight, scale: taskbarContentScale,
            fontSize: settings.taskbarItemFontSize,
            iconSize: activityIconSize,
            onOpenDownloads: {
                #if DEBUG
                if task.profile == "taskdock-preview" { return }
                #endif
                onPerformWindowAction { BrowserDownloadNavigation.open(task.browser) }
            },
            onOpenFile: { finished in onPerformWindowAction {
                BrowserDownloadNavigation.openFile(task, reveal: false) { success in
                    if success { windowProgress.dismissDownload(task) }
                    finished(success)
                }
            } },
            onRevealFile: { finished in onPerformWindowAction {
                BrowserDownloadNavigation.openFile(task, reveal: true) { success in
                    if success { windowProgress.dismissDownload(task) }
                    finished(success)
                }
            } },
            onClose: { windowProgress.dismissDownload(task) })
        .modifier(activityStyle(progress: task.progress))
        .floatingBubbleContextMenu(actions: task.download.isComplete ? [
            FavoriteShelfMenuAction(title: "移除此下载任务", perform: { windowProgress.dismissDownload(task) })
        ] : [], iconCenterX: 17 * taskbarContentScale,
            onVisibilityChange: onRecentPopoverVisibilityChanged)
        .frame(width: downloadItemWidth(task), height: taskbarBaseHeight)
        .offset(y: -taskbarVisualLift)
        .help("\(task.download.filename) · \(task.browser.label) · \(task.status)")
    }

    private var downloadGroupButton: some View {
        let allDownloadsComplete = downloadTasks.allSatisfy { $0.download.isComplete }
        return Button { downloadsExpanded.toggle() } label: {
            HStack(spacing: 5 * taskbarContentScale) {
                if allDownloadsComplete {
                    CompletedDownloadIcon(size: activityIconSize)
                        .frame(width: activityIconSize,
                            height: activityIconSize)
                } else {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 16 * taskbarContentScale, weight: .semibold))
                        .frame(width: activityIconSize,
                            height: activityIconSize)
                }
                Text(TaskbarItemSizing.downloadGroupTitle(downloadTasks.count))
                    .font(.system(size: settings.taskbarItemFontSize * taskbarContentScale,
                        weight: .medium))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.up")
                    .font(.system(size: 9 * taskbarContentScale, weight: .semibold))
                    .frame(width: 14 * taskbarContentScale)
                    .foregroundStyle(Color.secondary)
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 9 * taskbarContentScale)
            .frame(maxWidth: .infinity)
            .frame(height: windowCapsuleHeight)
            .contentShape(RoundedRectangle(cornerRadius: 7 * taskbarContentScale))
        }
        .buttonStyle(.plain)
        .frame(width: TaskbarItemSizing.downloadGroupWidth(count: downloadTasks.count,
            fontSize: settings.taskbarItemFontSize, scale: taskbarContentScale))
        .modifier(activityStyle(expanded: downloadsExpanded))
        .accessibilityLabel("\(downloadsExpanded ? "收起" : "展开") \(downloadTasks.count) 个下载任务")
        .floatingBubbleWindow(isPresented: $downloadsExpanded) {
            downloadListPopover
        }
        .onChange(of: downloadsExpanded) { onRecentPopoverVisibilityChanged($0) }
        .onChange(of: downloadTasks.count) { if $0 <= 3 { downloadsExpanded = false } }
        .onDisappear {
            downloadsExpanded = false
            onRecentPopoverVisibilityChanged(false)
        }
        .frame(height: taskbarBaseHeight)
        .offset(y: -taskbarVisualLift)
    }

    private func acceptFileDrop(_ providers: [NSItemProvider], perform: @escaping ([URL]) -> Void) -> Bool {
        guard !providers.isEmpty else { return false }
        // Start every file request before the drop session is released by Finder.
        let group = DispatchGroup()
        var urls = Array<URL?>(repeating: nil, count: providers.count)
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    urls[index] = url
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            let incoming = urls.compactMap { $0 }
            if !incoming.isEmpty { perform(incoming) }
        }
        return true
    }

    @discardableResult
    private func addFavoriteURLs(_ urls: [URL], appIndex: Int, folderIndex: Int,
                                 minimalOrder: [String] = [], at minimalIndex: Int? = nil) -> Bool {
        var visibleOrder = minimalOrder
        var nextPosition = minimalIndex
        var nextApp = appIndex
        var nextFolder = folderIndex
        for url in FavoriteShelfDrop.supportedURLs(urls) {
            if url.pathExtension.lowercased() == "app" {
                if settings.addFavorite(applicationURL: url, at: nextApp) {
                    if let position = nextPosition {
                        let key = settings.favoriteApps[min(nextApp, settings.favoriteApps.count - 1)].id
                        let oldIndex = visibleOrder.firstIndex(of: key)
                        if let oldIndex { visibleOrder.remove(at: oldIndex) }
                        let insertion = min(visibleOrder.count, position - (oldIndex.map { $0 < position } == true ? 1 : 0))
                        visibleOrder.insert(key, at: insertion)
                        nextPosition = insertion + 1
                    }
                    nextApp += 1
                }
            } else if settings.addFavoriteFolder(url, at: nextFolder) {
                nextFolder += 1
            }
        }
        let added = nextApp != appIndex || nextFolder != folderIndex
        if added {
            if minimalIndex != nil { settings.applyMinimalVisibleAppOrder(visibleOrder) }
            onSettingsChanged()
        }
        return added
    }

    private var smsShelfSlots: Int {
        guard !minimalMode, currentCode != nil, showsFavorites,
              shelfApps.contains(where: { $0.id == SMSCodeStore.appID }) else { return 0 }
        return Int(ceil(smsWidth / taskbarContentScale / FavoriteMagnificationLayout.itemStep))
    }
    private var smsInTaskLane: Bool { !minimalMode && currentCode != nil && smsShelfSlots == 0 }
    private var currentCode: String? { showsControls ? sms.code : nil }
    private var smsWidth: CGFloat {
        sms.width(fontSize: settings.taskbarItemFontSize, iconSize: activityIconSize / taskbarContentScale) * taskbarContentScale
    }
    @ViewBuilder private var smsCapsule: some View {
        if let code = currentCode {
            let scale = taskbarContentScale
            HStack(spacing: 5 * scale) {
                TaskbarApplicationIcon(bundleIdentifier: SMSCodeStore.appID, fallbackIcon: SMSCodeStore.appIcon,
                    size: activityIconSize)
                Text(verbatim: code).font(.system(size: settings.taskbarItemFontSize * scale, weight: .medium)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8).privacySensitive()
                Button(action: sms.copy) { Image(systemName: "doc.on.doc").frame(width: 22 * scale, height: 26 * scale).contentShape(Rectangle()) }
                    .help("拷贝验证码").accessibilityLabel("拷贝验证码")
                Button(action: sms.dismiss) { Image(systemName: "xmark.circle.fill").frame(width: 20 * scale, height: 26 * scale).contentShape(Rectangle()) }
                    .help("关闭验证码").accessibilityLabel("关闭验证码")
            }
            .buttonStyle(.plain).font(.system(size: 11 * scale))
            .padding(.horizontal, 7 * scale)
            .frame(width: smsWidth, height: windowCapsuleHeight)
            .modifier(activityStyle())
            .frame(height: taskbarBaseHeight)
            .offset(y: -taskbarVisualLift)
        }
    }

    private var syncBadge: PunkBadge? { showsControls ? punk.badge : nil }
    private var syncWidth: CGFloat { PunkProgress.width * taskbarContentScale }
    @ViewBuilder private var syncCapsule: some View {
        if let badge = syncBadge {
            SyncProgressCapsule(badge: badge, width: syncWidth, height: taskbarItemHeight,
                scale: taskbarContentScale, fontSize: settings.taskbarItemFontSize,
                transparency: settings.nonSelectedItemTransparency)
                .frame(height: taskbarBaseHeight)
                .offset(y: -taskbarVisualLift)
        }
    }
    private var currentMusic: MusicPlayback? { showsControls ? windowProgress.visibleMusic(musicPlayback.playback) : nil }
    private var musicCapsuleWidth: CGFloat { MusicPlayback.width * taskbarContentScale }
    private var hasActivityItems: Bool { smsInTaskLane || syncBadge != nil || currentMusic != nil || !downloadTasks.isEmpty }

    @ViewBuilder
    private var musicCapsule: some View {
        if let music = currentMusic {
            MusicPlaybackCapsule(playback: music, width: musicCapsuleWidth,
                height: windowCapsuleHeight, scale: taskbarContentScale, fontSize: settings.taskbarItemFontSize,
                iconSize: activityIconSize,
                onTransport: {
                    #if DEBUG
                    if windowProgress.previewDownload != nil { return }
                    #endif
                    musicPlayback.perform($0, for: music.player)
                })
                .modifier(activityStyle())
                .frame(height: taskbarBaseHeight)
                .offset(y: -taskbarVisualLift)
        }
    }

    private var downloadTasks: [BrowserDownloadTask] {
        settings.layoutMode.isTaskbar && showsControls ? windowProgress.visibleDownloads : []
    }

    private func downloadItemWidth(_ task: BrowserDownloadTask) -> CGFloat {
        TaskbarItemSizing.downloadWidth(title: task.download.filename, isComplete: task.download.isComplete,
            mode: settings.taskbarItemWidthMode, fontSize: settings.taskbarItemFontSize, scale: taskbarPanelScale)
    }

    private var extraSingleIconApps: [FavoriteApp] {
        guard settings.layoutMode == .taskbar, showsFavorites, !settings.singleIconAppIDs.isEmpty else { return [] }
        var seen = Set(settings.displayedFavoriteApps.map(\.id))
        seen.formUnion(orderedWindows.filter(\.isUURemoteSession).map(\.appKey))
        return orderedWindows.compactMap { window in
            guard settings.singleIconAppIDs.contains(window.appKey), seen.insert(window.appKey).inserted else { return nil }
            return FavoriteApp(id: window.appKey, bundleIdentifier: window.bundleIdentifier,
                applicationName: window.applicationName,
                bundlePath: NSRunningApplication(processIdentifier: window.pid)?.bundleURL?.path)
        }
    }

    private var shelfApps: [FavoriteApp] {
        settings.layoutMode.isTaskbar ? settings.displayedFavoriteApps + extraSingleIconApps : settings.favoriteApps
    }

    private var showsRecentApps: Bool {
        settings.layoutMode == .taskbar && showsControls
    }

    private func recentApplicationsButton(motion: MinimalIconMotion = MinimalIconMotion(),
                                          showsInlineNameHint: Bool = false,
                                          isFavoriteMagnifying: Bool? = nil,
                                          embedsIcon: Bool = true,
                                          waveController: MinimalWaveTransformController? = nil,
                                          waveSlot: Int? = nil) -> some View {
        RecentApplicationDockView(
            settings: settings,
            popoverState: recentAppPopoverState,
            sizeScale: taskbarPanelScale,
            isDark: colorScheme == .dark,
            visualLift: taskbarVisualLift,
            motion: motion,
            extendsHitToBottom: minimalMode,
            showsInlineNameHint: showsInlineNameHint,
            blurredByFavorites: (isFavoriteMagnifying ?? favoriteMagnificationActive) && !magnificationPushesTasks,
            embedsIcon: embedsIcon,
            waveController: waveController,
            waveSlot: waveSlot,
            onOpen: onOpenFromApplications,
            onQuit: onQuitRecentApp,
            onFavorite: { app in
                let added = settings.addFavorite(app)
                if added { onSettingsChanged() }
                return added
            },
            onUnfavorite: { app in
                settings.removeFavorite(app)
                onSettingsChanged()
            },
            onPopoverVisibilityChanged: { isOpen in
                if isOpen { favoriteFolderPopoverState.dismiss() }
                onRecentPopoverVisibilityChanged(isOpen)
            },
            contextMenuActions: applicationsContextMenuActions,
            onContextMenuVisibilityChanged: { visible in
                if minimalMode {
                    setMinimalContextMenu("utility:applications", visible: visible)
                } else {
                    onRecentPopoverVisibilityChanged(visible)
                }
            }
        )
    }

    private var taskbarView: some View {
        GeometryReader { geometry in
            HStack(spacing: settings.layoutMode.isTaskbar ? 0 : 8) {
                if !isAccessibilityTrusted {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.shield")
                        Text("需要“辅助功能”权限才能读取和切换窗口")
                        Button("打开设置", action: onRequestPermission)
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.leading, 14)
                    Spacer(minLength: 0)
                } else if minimalMode {
                    let width = minimalCanvasWidth ?? geometry.size.width
                    Color.clear
                        .frame(width: max(0, geometry.size.width - 2 * effectiveSideInset), height: taskbarBaseHeight)
                        .overlay(alignment: .bottom) {
                            minimalContent(availableWidth: width)
                                .frame(width: max(0, width - 2 * effectiveSideInset))
                        }
                } else {
                    if showsFavorites {
                        FavoriteDockView(
                            favorites: shelfApps,
                            smsSlots: smsShelfSlots,
                            smsTask: smsShelfSlots > 0 ? AnyView(smsCapsule) : nil,
                            transientAppIDs: Set((settings.dockTransientApps + extraSingleIconApps).map(\.id)),
                            folders: settings.layoutMode.isTaskbar && showsControls
                                ? settings.favoriteFolders : [],
                            voiceChatAppIDs: activeWeChatVoiceChatAppIDs,
                            showsTrash: settings.layoutMode.isTaskbar && showsControls,
                            showsApplications: showsRecentApps,
                            isApplicationsPopoverPresented: recentAppPopoverState.isPresented,
                            folderPopoverState: favoriteFolderPopoverState,
                            suppressApplicationsHoverLabel: recentAppPopoverState.isPresented
                                || recentAppHoverBehavior == RecentAppHoverBehavior.programList.rawValue,
                            isTrashFull: trashStatus.isFull,
                            indicatorStates: Dictionary(uniqueKeysWithValues: (shelfApps.map(\.id) + [WindowModel.trashAppKey]).map {
                                ($0, iconIndicatorState(for: $0))
                            }),
                            badgeLabels: favoriteBadges.badges,
                            shortcutIndices: settings.layoutMode.isTaskbar
                                ? settings.activeFavoriteShortcutIndices : [],
                            hoverFeedbackEnabled: settings.favoriteMagnificationEnabled,
                            configuredPeakScale: settings.favoriteMagnificationScale,
                            reducesMotion: reducesTaskbarMotion,
                            hitRegionWidth: settings.layoutMode.isTaskbar
                                ? TaskbarFavoriteLaneLayout.contentWidth(
                                    appCount: shelfApps.count + max(0, smsShelfSlots - 1),
                                    folderCount: showsControls ? settings.favoriteFolders.count : 0,
                                    showsTrash: showsControls,
                                    showsApplications: showsRecentApps) * taskbarPanelScale
                                : nil,
                            showsHoverLabel: settings.layoutMode.isTaskbar,
                            sizeScale: taskbarPanelScale,
                            visualLift: taskbarVisualLift,
                            onOpen: onOpenFavorite,
                            onPerformWindowAction: onPerformWindowAction,
                            onOpenTrash: onOpenTrash,
                            onOpenFolder: onOpenFolder,
                            onRemove: { favorite in
                                settings.removeFavorite(favorite)
                                onSettingsChanged()
                            },
                            onAppContextMenu: appContextMenuActions(for:),
                            onApplicationsContextMenu: applicationsContextMenuActions,
                            onTrashContextMenu: trashContextMenuActions,
                            onReorder: { orderedIDs in
                                settings.reorderFavorites(orderedIDs.filter { settings.isFavorite($0) })
                            },
                            onRemoveFolder: { folder in
                                settings.removeFavoriteFolder(folder)
                                onSettingsChanged()
                            },
                            onReorderFolders: { settings.reorderFavoriteFolders($0) },
                            onDropURLs: { urls, insertion in
                                addFavoriteURLs(urls, appIndex: insertion.appIndex, folderIndex: insertion.folderIndex)
                            },
                            onDragChanged: onAppDragChanged,
                            onHoverActivity: onFavoriteHoverActivity,
                            onResizeTaskbarHeight: onResizeTaskbarHeight,
                            onMagnificationChange: { active in
                                if favoriteMagnificationActive != active {
                                    favoriteMagnificationActive = active
                                }
                            },
                            onMagnificationBoundsChange: { leading, trailing in
                                var transaction = Transaction(animation: nil)
                                transaction.disablesAnimations = true
                                withTransaction(transaction) {
                                    favoriteLeadingExtension = leading
                                    favoriteHoverTrailingSpace = magnificationPushesTasks ? trailing : 0
                                }
                            },
                            onClickApplications: { anchorOffset, anchorSize in
                                favoriteFolderPopoverState.dismiss()
                                recentAppPopoverState.anchorOffset = anchorOffset
                                recentAppPopoverState.anchorSize = anchorSize
                                recentAppPopoverState.clickRequest += 1
                            },
                            onDismissApplicationsPopover: {
                                recentAppPopoverState.isPresented = false
                            },
                            onFolderPopoverDismissed: {
                                onRecentPopoverVisibilityChanged(false)
                            },
                            onHoverApplications: { hovered, anchorOffset, anchorSize in
                                if hovered {
                                    recentAppPopoverState.anchorOffset = anchorOffset
                                    recentAppPopoverState.anchorSize = anchorSize
                                }
                                if recentAppPopoverState.externalHovered != hovered {
                                    recentAppPopoverState.externalHovered = hovered
                                }
                            },
                            applicationsAnchorView: showsRecentApps
                                ? AnyView(recentApplicationsButton(isFavoriteMagnifying: false, embedsIcon: false))
                                : nil
                        )
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(width: settings.layoutMode.isTaskbar
                            ? TaskbarFavoriteLaneLayout.contentWidth(
                                appCount: shelfApps.count + max(0, smsShelfSlots - 1),
                                folderCount: showsControls ? settings.favoriteFolders.count : 0,
                                showsTrash: showsControls,
                                showsApplications: showsRecentApps) * taskbarPanelScale
                            : nil, alignment: .leading)
                        .padding(.leading, settings.layoutMode.isTaskbar
                            ? 5 * taskbarPanelScale : 0)
                        .zIndex(settings.layoutMode.isTaskbar ? 2 : 0)

                        if !windows.isEmpty || hasActivityItems {
                            Divider()
                                .frame(height: FavoriteShelfSeparator.height * taskbarPanelScale)
                                .offset(x: settings.layoutMode.isTaskbar ? favoriteHoverTrailingSpace : 0,
                                        y: -taskbarVisualLift)
                        }
                    }

                    if showsRecentApps && !showsFavorites {
                        recentApplicationsButton()
                        if !windows.isEmpty || hasActivityItems {
                            Divider()
                                .frame(height: FavoriteShelfSeparator.height * taskbarPanelScale)
                                .offset(y: -taskbarVisualLift)
                        }
                    }

                    if windows.isEmpty && !hasActivityItems && showsEmptyState {
                        Spacer(minLength: 0)
                    } else if !windows.isEmpty || hasActivityItems {
                        taskItemLane { availableWidth in
                        let (autoCollapsed, itemWidths) = fittedTaskLayout(for: availableWidth)
                        HStack(spacing: taskbarItemSpacing) {
                            if smsInTaskLane { smsCapsule }
                            syncCapsule
                            musicCapsule
                            if downloadTasks.count > 3 { downloadGroupButton }
                            ForEach(downloadTasks.count > 3 ? [] : downloadTasks) { task in
                                downloadTaskTile(task)
                            }
                            ForEach(appGroups) { group in
                                windowGroup(group, itemWidths: itemWidths, autoCollapsed: autoCollapsed)
                            }
                        }
                        .padding(
                            .leading,
                            showsFavorites || showsRecentApps
                                ? 0
                                : 8 * taskbarPanelScale
                        )
                        }
                        .offset(x: settings.layoutMode.isTaskbar && showsFavorites ? favoriteHoverTrailingSpace : 0)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(height: taskbarBaseHeight)
            .padding(.leading, settings.layoutMode.isTaskbar
                ? effectiveSideInset : 0)
            .padding(.trailing, settings.layoutMode.isTaskbar
                ? effectiveSideInset : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .background(alignment: .bottom) {
            if !minimalMode || !isAccessibilityTrusted {
                taskbarSurface()
                    .padding(.leading, settings.layoutMode.isTaskbar
                        ? max(0, effectiveSideInset - favoriteLeadingExtension) : 0)
                    .padding(.trailing, settings.layoutMode.isTaskbar ? effectiveSideInset : 0)
            }
        }
        .padding(.horizontal, settings.layoutMode.isTaskbar ? 0 : 2)
        .padding(.top, 2)
        .padding(.bottom, settings.layoutMode.isTaskbar ? 0 : 2)
    }

    private func taskbarSurface(glassInsets: CGSize = .zero,
                                waveController: MinimalWaveTransformController? = nil) -> some View {
        let cornerRadius = min(18, taskbarBaseHeight * 0.34)
        return TaskbarGlassOutline(insets: glassInsets, cornerRadius: cornerRadius,
            glassOpacity: 1 - settings.taskbarBackgroundTransparency,
            tintOpacity: 1 - blackBackgroundTransparency,
            waveController: waveController)
            .frame(height: taskbarBaseHeight)
            .offset(y: -taskbarVisualLift)
    }

    @ViewBuilder
    private func taskItemLane<Content: View>(@ViewBuilder content: @escaping (CGFloat) -> Content) -> some View {
        if settings.layoutMode.isTaskbar {
            TaskbarItemLane(content: content)
        } else {
            content(.infinity)
        }
    }

    private var downloadListPopover: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("下载任务（\(downloadTasks.count)）")
                .font(.headline)
                .padding(.bottom, 4)
            if downloadTasks.isEmpty {
                Text("暂无下载任务")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(downloadTasks) { task in downloadPopoverRow(task) }
                    }
                }
                .frame(height: min(420, CGFloat(downloadTasks.count) * 32
                    + CGFloat(max(0, downloadTasks.count - 1)) * 4))
            }
        }
        .padding(12)
        .frame(width: 355)
    }

    private func downloadPopoverRow(_ task: BrowserDownloadTask) -> some View {
        DownloadBubbleRow(task: task,
            onOpenDownloads: {
                downloadsExpanded = false
                onPerformWindowAction { BrowserDownloadNavigation.open(task.browser) }
            },
            onOpenFile: { finished in
                downloadsExpanded = false
                onPerformWindowAction {
                    BrowserDownloadNavigation.openFile(task, reveal: false) { success in
                        if success { windowProgress.dismissDownload(task) }; finished(success)
                    }
                }
            },
            onRevealFile: { finished in
                downloadsExpanded = false
                onPerformWindowAction {
                    BrowserDownloadNavigation.openFile(task, reveal: true) { success in
                        if success { windowProgress.dismissDownload(task) }; finished(success)
                    }
                }
            },
            onClose: { windowProgress.dismissDownload(task) })
            .help("\(task.download.filename) · \(task.browser.label) · \(task.status)")
    }

    private func collapsedGroupMenuActions(_ group: AppWindowGroup) -> [FavoriteShelfMenuAction] {
        let representative = group.windows.first(where: \.isFocused) ?? group.windows[0]
        return taskWindowMenuActions(for: representative, groupWindows: group.windows, isCollapsedGroup: true)
    }

    private func fittedTaskLayout(for availableWidth: CGFloat) -> (Set<String>, [String: CGFloat]) {
        let apps = appGroups
        guard !apps.isEmpty else { return ([], [:]) }
        let scale = taskbarPanelScale
        var precedingWidths: [CGFloat]
        if minimalMode {
            let running = Set(apps.map(\.id))
            let idleFavorites = settings.minimalFavorites(for: windows).filter { !running.contains($0.id) }.count
            precedingWidths = Array(repeating: MinimalTaskbarSizing.iconSlotWidth * scale,
                                    count: idleFavorites + settings.favoriteFolders.count
                                        + apps.filter { settings.needsGroupLauncher($0.id, windows: $0.windows) }.count)
        } else if downloadTasks.count > 3 {
            precedingWidths = [TaskbarItemSizing.downloadGroupWidth(count: downloadTasks.count,
                fontSize: settings.taskbarItemFontSize, scale: taskbarContentScale)]
        } else {
            precedingWidths = downloadTasks.map(downloadItemWidth)
        }
        if !minimalMode {
            precedingWidths += apps.filter { settings.needsGroupLauncher($0.id, windows: $0.windows) }
                .map { _ in MinimalTaskbarSizing.iconSlotWidth * scale }
        }
        if smsInTaskLane { precedingWidths.append(smsWidth) }
        if minimalMode, currentCode != nil {
            let replacesIcon = apps.contains { $0.id == SMSCodeStore.appID } ||
                settings.displayedFavoriteApps.contains { $0.id == SMSCodeStore.appID }
            precedingWidths.append(smsWidth - (replacesIcon ? minimalSlotWidth : 0))
        }
        if !minimalMode && syncBadge != nil { precedingWidths.append(syncWidth) }
        if !minimalMode && currentMusic != nil { precedingWidths.append(musicCapsuleWidth) }
        let spacing = taskbarItemSpacing
        let padding: CGFloat = minimalMode || showsFavorites || showsRecentApps ? 0 : 8 * scale
        let budget = availableWidth - padding - precedingWidths.reduce(0, +)
            - CGFloat(precedingWidths.count) * spacing
        let minimum = 40 * scale
        var expanded = [TaskbarOverflowLayout.Item]()
        var folded = [String: TaskbarOverflowLayout.Item]()
        var groups = [TaskbarOverflowGroup]()
        for group in apps {
            guard let first = group.windows.first else { continue }
            let iconOnly = usesSingleIcon(group) || (minimalMode && !showsAsTaskCapsulesInMinimalMode(group))
            let alreadyCollapsed = baseTaskbarCollapse(group)
            if iconOnly || alreadyCollapsed {
                let width = iconOnly ? MinimalTaskbarSizing.iconSlotWidth * scale
                    : taskbarWindowWidth(title: "\(first.applicationName) (\(group.windows.count))")
                expanded.append(.init(id: first.id, width: width, minimum: iconOnly ? width : minimum,
                                      singleWindow: group.windows.count == 1))
                continue
            }
            let bare = minimalMode && !minimalTaskCapsuleEnabled && group.id != WindowModel.weChatAuxiliaryKey && !group.windows.contains(where: \.isUURemoteSession)
            let items = group.windows.map { window in
                let widths = settings.taskbarWidths(for: window, scale: scale, bare: bare,
                    hasProgress: windowProgress.values[window.nativeWindowID] != nil)
                return TaskbarOverflowLayout.Item(id: window.id, width: widths.base,
                    minimum: minimum, singleWindow: group.windows.count == 1, preferredWidth: widths.preferred)
            }
            expanded.append(contentsOf: items)
            guard items.count > 1, group.id != WindowModel.weChatAuxiliaryKey, !group.windows.contains(where: \.isUURemoteSession) else { continue }
            let width = taskbarWindowWidth(title: "\(first.applicationName) (\(items.count))")
            folded[first.id] = .init(id: first.id, width: width, minimum: minimum, singleWindow: false)
            groups.append(TaskbarOverflowGroup(id: group.id, windowCount: items.count,
                expandedWidth: items.reduce(0) { $0 + $1.width } + CGFloat(items.count - 1) * spacing,
                collapsedWidth: width, isAlreadyCollapsed: false,
                containsFocusedWindow: group.windows.contains(where: \.isFocused)))
        }
        let required = expanded.reduce(0) { $0 + $1.width } + CGFloat(max(0, expanded.count - 1)) * spacing
        let deficit = required - budget - TaskbarOverflowLayout.singleWindowSavings(expanded)
        var visible = expanded
        let collapsed = TaskbarOverflowLayout.additionalCollapsedIDs(groups: groups, deficit: deficit)
        if !collapsed.isEmpty {
            let byID = Dictionary(uniqueKeysWithValues: expanded.map { ($0.id, $0) })
            visible = apps.flatMap { group -> [TaskbarOverflowLayout.Item] in
                if collapsed.contains(group.id), let first = group.windows.first, let item = folded[first.id] {
                    return [item]
                }
                return group.windows.compactMap { byID[$0.id] }
            }
        }
        return (collapsed, TaskbarOverflowLayout.fittedWidths(visible, availableWidth: budget, spacing: spacing))
    }

    private func taskbarWindowWidth(title: String) -> CGFloat {
        settings.taskbarWindowWidth(title: title, scale: taskbarPanelScale)
    }

    private var taskbarBaseHeight: CGFloat {
        settings.taskbarHeight
    }

    private var taskbarPanelScale: CGFloat {
        settings.taskbarHeight / SettingsStore.layoutReferenceTaskbarHeight
    }

    private var taskbarContentScale: CGFloat {
        settings.taskbarHeight / SettingsStore.layoutReferenceTaskbarHeight
    }

    private var taskbarItemHeight: CGFloat {
        taskbarBaseHeight - 7 * taskbarPanelScale
    }

    private var windowCapsuleHeight: CGFloat {
        let range = DeveloperDebugSettings.taskCapsuleHeightRange
        return taskbarItemHeight * min(range.upperBound, max(range.lowerBound, taskCapsuleHeightPercent)) / 100
    }

    private var taskbarItemSpacing: CGFloat {
        switch settings.layoutMode {
        case .minimal: return MinimalTaskbarSizing.itemSpacing * taskbarPanelScale
        case .taskbar: return 4 * taskbarPanelScale
        }
    }

    private var appReorderAnimation: Animation {
        reducesTaskbarMotion ? .easeOut(duration: 0.08) : .spring(response: 0.30, dampingFraction: 0.86)
    }

    private var orderedWindows: [WindowModel] {
        settings.orderedWindows(windows)
    }

    private func shortcutLabel(for window: WindowModel) -> String? {
        let labels = OptionWindowHotKeyMonitor.windowShortcutLabels
        let registeredIndices = settings.activeTaskbarShortcutIndices
        guard let index = orderedWindows.prefix(labels.count)
                .firstIndex(where: { $0.id == window.id }),
              registeredIndices.contains(index + 1) else { return nil }
        return labels[index]
    }

    private func toggleFavorite(_ window: WindowModel) {
        settings.toggleFavorite(for: window)
        onSettingsChanged()
    }

    private var appGroups: [AppWindowGroup] {
        let grouped = Dictionary(grouping: orderedWindows) { minimalMode ? $0.minimalGroupKey : $0.appKey }
        var seen = Set<String>()
        return orderedWindows.compactMap { window in
            let key = minimalMode ? window.minimalGroupKey : window.appKey
            guard seen.insert(key).inserted,
                  let groupedWindows = grouped[key] else { return nil }
            let group = AppWindowGroup(id: key, windows: groupedWindows)
            if settings.layoutMode == .taskbar, showsFavorites, usesSingleIcon(group) { return nil }
            return group
        }
    }

    private func taskbarReorderGesture(for window: WindowModel, itemWidths: [String: CGFloat],
                                       autoCollapsed: Set<String>) -> some Gesture {
        appReorderGesture(appKey: window.appKey, itemWidths: itemWidths, autoCollapsed: autoCollapsed)
    }

    private func appReorderGesture(appKey: String, itemWidths: [String: CGFloat],
                                   autoCollapsed: Set<String>, pickedUpIconMotion: MinimalIconMotion? = nil,
                                   folder: FavoriteFolder? = nil) -> some Gesture {
        // A slightly larger threshold keeps normal clicks with small hand motion
        // from being interpreted as app-reordering drags.
        DragGesture(minimumDistance: FavoriteShelfInteractionMetrics.dragDistance, coordinateSpace: .global)
            .onChanged { value in
                guard !isSettlingAppDrag, !NSEvent.modifierFlags.contains(.option) else { return }
                if minimalMode && folder == nil && appKey == "com.apple.finder" { return }
                if draggedAppKey == nil {
                    let groups = folder == nil
                        ? taskbarAppGroupLayout(itemWidths: itemWidths, autoCollapsed: autoCollapsed)
                        : minimalFolderDragLayout()
                    guard groups.keys.contains(appKey) else { return }
                    draggedIconMotion = pickedUpIconMotion.map { motion in
                        // A quick drag can begin before the first hover frame arrives.
                        guard motion.scale == 1, favoritePeakScale > 1 else { return motion }
                        var result = motion
                        result.scale = favoritePeakScale
                        let iconSize = folder == nil ? MinimalTaskbarSizing.applicationIconSize : MinimalTaskbarSizing.folderIconSize
                        result.lift = FavoriteMagnificationLayout.centerLift(for: result.scale,
                            iconHeight: iconSize * taskbarContentScale, sizeScale: taskbarContentScale)
                        return result
                    }
                    draggedAppKey = appKey
                    dragStartAppKeys = groups.keys
                    dragStartGroupLayout = groups
                    onAppDragChanged(true)
                }

                guard draggedAppKey == appKey else { return }
                dragTranslation = value.translation.width
                let isFixedFinder = settings.dockFavoritesSyncEnabled && appKey == "com.apple.finder"
                if minimalMode, folder != nil || (settings.isFavorite(appKey) && !isFixedFinder) {
                    updateMinimalRemoval(appKey: appKey, folder: folder)
                }
                if let dragStartGroupLayout {
                    updateDropTarget(in: dragStartGroupLayout)
                }
            }
            .onEnded { value in
                guard draggedAppKey == appKey else { return }
                let outside = minimalRemoval.outsideSince != nil && isOutsideMinimalShelf()
                let shouldRemove = minimalRemoval.shouldRemove(onReleaseOutside: outside,
                    now: ProcessInfo.processInfo.systemUptime)
                clearMinimalRemoval()
                if shouldRemove {
                    if let folder { settings.removeFavoriteFolder(folder) }
                    else if let favorite = settings.favoriteApps.first(where: { $0.id == appKey }) {
                        settings.removeFavorite(favorite)
                    }
                    resetAppDrag()
                    onSettingsChanged()
                    return
                }
                if outside {
                    pendingDropToken = nil
                    pendingDropCandidate = nil
                    hoverTargetAppKey = nil
                    dragDirection = nil
                }
                let groups = dragStartGroupLayout
                    ?? taskbarAppGroupLayout(itemWidths: itemWidths, autoCollapsed: autoCollapsed)
                if !outside {
                    dragTranslation = value.translation.width
                    updateDropTarget(in: groups)
                }
                finishAppReorder(in: groups, spacing: taskbarItemSpacing, reordersFolders: folder != nil)
            }
    }

    private func folderDragKey(_ folder: FavoriteFolder) -> String { "utility:folder:\(folder.id)" }

    private func minimalFolderDragLayout() -> AppGroupLayout {
        let keys = settings.favoriteFolders.map(folderDragKey)
        let starts = keys.indices.map { CGFloat($0) * minimalSlotWidth }
        return AppGroupLayout(keys: keys, minXs: starts,
            maxXs: starts.map { $0 + MinimalTaskbarSizing.iconSlotWidth * taskbarPanelScale })
    }

    private func isOutsideMinimalShelf() -> Bool {
        guard let panel = NSApp.windows.first(where: {
            $0.isVisible && $0.contentView is TaskbarNativeContentView
        }) else { return false }
        let frame = CGRect(x: panel.frame.minX, y: panel.frame.minY, width: panel.frame.width,
            height: taskbarBaseHeight).insetBy(dx: -10, dy: -10)
        return !frame.contains(NSEvent.mouseLocation)
    }

    private func updateMinimalRemoval(appKey: String, folder: FavoriteFolder?) {
        let outside = isOutsideMinimalShelf()
        if !outside {
            if minimalRemoval.outsideSince != nil { clearMinimalRemoval() }
            return
        }
        if minimalRemoval.outsideSince == nil {
            minimalRemoval.update(isOutside: true, now: ProcessInfo.processInfo.systemUptime)
            let icon = folder.map(FavoriteFolderIcon.image)
                ?? settings.favoriteApps.first(where: { $0.id == appKey })
                    .map { FavoriteApplicationIcon.image(for: $0, date: Date()) }
            let preview = FavoriteDragPreviewView(icon: icon,
                iconSize: FavoriteMagnificationLayout.iconSize * taskbarContentScale * (draggedIconMotion?.scale ?? 1))
            let panel = NSPanel(contentRect: preview.bounds,
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = .popUpMenu
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.contentView = preview
            minimalDragPreview = panel
            let work = DispatchWorkItem { [weak preview] in
                if isOutsideMinimalShelf() { preview?.setReady(true) }
            }
            minimalRemovalTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + FavoriteDragRemovalState.delay, execute: work)
        }
        if let panel = minimalDragPreview {
            let mouse = NSEvent.mouseLocation
            panel.setFrameOrigin(NSPoint(x: mouse.x - panel.frame.width / 2, y: mouse.y - panel.frame.height / 2))
            if !panel.isVisible { panel.orderFrontRegardless() }
        }
    }

    private func clearMinimalRemoval() {
        minimalRemovalTimer?.cancel()
        minimalRemovalTimer = nil
        minimalRemoval.cancel()
        minimalDragPreview?.orderOut(nil)
        minimalDragPreview = nil
    }

    private func resetAppDrag() {
        draggedAppKey = nil
        draggedIconMotion = nil
        dragTranslation = 0
        dragStartAppKeys = nil
        dragStartGroupLayout = nil
        hoverTargetAppKey = nil
        dragDirection = nil
        pendingDropToken = nil
        pendingDropCandidate = nil
        settlingAppOffsets = [:]
        isSettlingAppDrag = false
        onAppDragChanged(false)
    }

    private func finishAppReorder(in groups: AppGroupLayout, spacing: CGFloat, reordersFolders: Bool) {
        let priorPreviewOffsets = minimalMode ? Dictionary(uniqueKeysWithValues: groups.keys.map {
            ($0, reorderOffset(for: $0, spacing: spacing))
        }) : [:]
        isSettlingAppDrag = true
        // Dwell only delays the preview. An explicit drop uses the final target.
        if pendingDropToken != nil {
            hoverTargetAppKey = pendingDropCandidate?.appKey
            dragDirection = pendingDropCandidate?.direction
        }
        pendingDropCandidate = nil
        pendingDropToken = nil
        var positionChange: CGFloat = 0
        if let sourceKey = draggedAppKey,
           let targetKey = hoverTargetAppKey,
           let direction = dragDirection,
           var keys = dragStartAppKeys,
           let sourceIndex = keys.firstIndex(of: sourceKey) {
            keys.remove(at: sourceIndex)
            if let targetIndex = keys.firstIndex(of: targetKey) {
                let insertionIndex = direction == .left ? targetIndex : targetIndex + 1
                keys.insert(sourceKey, at: min(insertionIndex, keys.count))
                if let oldIndex = groups.keys.firstIndex(of: sourceKey),
                   let newIndex = keys.firstIndex(of: sourceKey) {
                    let widths = Dictionary(uniqueKeysWithValues: groups.keys.indices.map {
                        (groups.keys[$0], groups.maxXs[$0] - groups.minXs[$0])
                    })
                    let newMinX = keys.prefix(newIndex).reduce(groups.minXs.first ?? CGFloat.zero) {
                        $0 + (widths[$1] ?? 0) + spacing
                    }
                    positionChange = newMinX - groups.minXs[oldIndex]
                }
                let postDropOffsets: [String: CGFloat]
                if minimalMode {
                    let originalPositions = Dictionary(uniqueKeysWithValues: groups.keys.indices.map {
                        (groups.keys[$0], groups.minXs[$0])
                    })
                    let widths = Dictionary(uniqueKeysWithValues: groups.keys.indices.map {
                        (groups.keys[$0], groups.maxXs[$0] - groups.minXs[$0])
                    })
                    var nextPosition = groups.minXs.first ?? 0
                    var offsets: [String: CGFloat] = [:]
                    for key in keys {
                        if key != sourceKey, let original = originalPositions[key] {
                            offsets[key] = original + (priorPreviewOffsets[key] ?? 0) - nextPosition
                        }
                        nextPosition += (widths[key] ?? 0) + spacing
                    }
                    postDropOffsets = offsets
                } else {
                    postDropOffsets = [:]
                }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    dragTranslation -= positionChange
                    settlingAppOffsets = postDropOffsets
                    hoverTargetAppKey = nil
                    dragDirection = nil
                    if reordersFolders {
                        let folderIDs = Dictionary(uniqueKeysWithValues: settings.favoriteFolders.map { (folderDragKey($0), $0.id) })
                        settings.reorderFavoriteFolders(keys.compactMap { folderIDs[$0] })
                    } else if minimalMode {
                        settings.applyMinimalVisibleAppOrder(keys)
                    } else {
                        settings.applyVisibleAppOrder(keys)
                    }
                }
            }
        }
        let duration = FavoriteShelfInteractionMetrics.dragSettleDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) {
            withAnimation(.easeOut(duration: duration)) {
                draggedIconMotion = nil
                dragTranslation = 0
                settlingAppOffsets = [:]
                hoverTargetAppKey = nil
                dragDirection = nil
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.04) {
            resetAppDrag()
        }
    }

    private func updateDropTarget(in groups: AppGroupLayout) {
        guard let sourceKey = draggedAppKey,
              let sourceIndex = groups.keys.firstIndex(of: sourceKey),
              dragTranslation != 0 else {
            pendingDropCandidate = nil
            pendingDropToken = nil
            hoverTargetAppKey = nil
            dragDirection = nil
            return
        }

        let sourceWidth = groups.maxXs[sourceIndex] - groups.minXs[sourceIndex]
        let locksFinderAtZero = minimalMode && groups.keys.first == "com.apple.finder"
        if minimalMode && groups.keys.indices.allSatisfy({
            abs(groups.maxXs[$0] - groups.minXs[$0] - sourceWidth) < 0.001
        }) {
            pendingDropCandidate = nil
            pendingDropToken = nil
            let minIndex = locksFinderAtZero ? 1 : 0
            guard sourceIndex >= minIndex, groups.keys.count > minIndex else {
                hoverTargetAppKey = nil
                dragDirection = nil
                return
            }
            let shiftedPreview = hoverTargetAppKey
                .flatMap { groups.keys.firstIndex(of: $0) }
                .flatMap { $0 >= minIndex ? $0 - minIndex : nil }
            let shiftedTarget = FavoriteShelfReorderTarget.index(
                source: sourceIndex - minIndex,
                count: groups.keys.count - minIndex,
                translation: dragTranslation,
                itemStep: sourceWidth + taskbarItemSpacing,
                previewIndex: shiftedPreview)
            let index = shiftedTarget.map { $0 + minIndex }
            hoverTargetAppKey = index.map { groups.keys[$0] }
            dragDirection = index.map { $0 < sourceIndex ? .left : .right }
            return
        }

        let direction: AppDragDirection = dragTranslation < 0 ? .left : .right
        let targetIndex: Int?

        if direction == .left {
            let draggedLeadingEdge = groups.minXs[sourceIndex] + dragTranslation
            targetIndex = groups.keys.indices
                .filter { $0 < sourceIndex && !(locksFinderAtZero && $0 == 0) }
                .filter {
                    let width = groups.maxXs[$0] - groups.minXs[$0]
                    return draggedLeadingEdge <= groups.minXs[$0] + width * 0.50
                }
                .min()
        } else {
            let draggedTrailingEdge = groups.maxXs[sourceIndex] + dragTranslation
            targetIndex = groups.keys.indices
                .filter { $0 > sourceIndex }
                .filter {
                    let width = groups.maxXs[$0] - groups.minXs[$0]
                    return draggedTrailingEdge >= groups.maxXs[$0] - width * 0.50
                }
                .max()
        }

        let candidate = targetIndex.map { PendingDropCandidate(appKey: groups.keys[$0], direction: direction) }
        if hoverTargetAppKey == candidate?.appKey && dragDirection == candidate?.direction {
            // Returning to the confirmed slot cancels a pending change.
            pendingDropCandidate = nil
            pendingDropToken = nil
            return
        }
        if pendingDropToken != nil && pendingDropCandidate == candidate { return }

        // Keep the previous preview while crossing other items. Change it only
        // after dwelling on one target, including returning to the original slot.
        pendingDropCandidate = candidate
        let token = UUID()
        pendingDropToken = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard pendingDropToken == token,
                  pendingDropCandidate == candidate,
                  draggedAppKey == sourceKey,
                  !isSettlingAppDrag else { return }
            hoverTargetAppKey = candidate?.appKey
            dragDirection = candidate?.direction
            pendingDropCandidate = nil
            pendingDropToken = nil
        }
    }

    private func taskbarItemOffset(for appKey: String) -> CGFloat {
        reorderOffset(for: appKey, spacing: taskbarItemSpacing)
    }

    private func reorderOffset(for appKey: String, spacing: CGFloat) -> CGFloat {
        if appKey == draggedAppKey { return dragTranslation }
        if let offset = settlingAppOffsets[appKey] { return offset }
        guard let draggedAppKey,
              let hoverTargetAppKey,
              let layout = dragStartGroupLayout,
              let sourceIndex = layout.keys.firstIndex(of: draggedAppKey),
              let targetIndex = layout.keys.firstIndex(of: hoverTargetAppKey),
              let itemIndex = layout.keys.firstIndex(of: appKey) else { return 0 }

        let draggedWidth = layout.maxXs[sourceIndex] - layout.minXs[sourceIndex]
        let displacement = draggedWidth + spacing
        if sourceIndex < targetIndex, (sourceIndex + 1...targetIndex).contains(itemIndex) {
            return -displacement
        }
        if targetIndex < sourceIndex, (targetIndex..<sourceIndex).contains(itemIndex) {
            return displacement
        }
        return 0
    }

    private func isDropTarget(_ appKey: String) -> Bool {
        draggedAppKey != nil && appKey == hoverTargetAppKey && appKey != draggedAppKey
    }

    private func taskbarAppGroupLayout(itemWidths: [String: CGFloat], autoCollapsed: Set<String>) -> AppGroupLayout {
        if minimalMode {
            let groups = appGroups
            let keys = settings.orderedMinimalAppKeys(with: groups.map(\.id) + (currentCode == nil ? [] : [SMSCodeStore.appID]))
            let groupsByID = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
            let widths: [[CGFloat]] = keys.map { key in
                let showsCode = key == SMSCodeStore.appID && currentCode != nil
                if showsCode && !(groupsByID[key].map { settings.needsGroupLauncher(key, windows: $0.windows) } ?? false) {
                    return [smsWidth]
                }
                guard let group = groupsByID[key], showsAsTaskCapsulesInMinimalMode(group) else {
                    return [MinimalTaskbarSizing.iconSlotWidth * taskbarContentScale]
                }
                let displayed = isCollapsed(group, autoCollapsed: autoCollapsed)
                    ? Array(group.windows.prefix(1)) : group.windows
                let launcher = settings.needsGroupLauncher(key, windows: group.windows)
                    ? [showsCode ? smsWidth : MinimalTaskbarSizing.iconSlotWidth * taskbarContentScale] : []
                return launcher + displayed.map { itemWidths[$0.id] ?? 0 }
            }
            let frames = TaskbarItemSizing.groupFrames(widths: widths, spacing: taskbarItemSpacing)
            return AppGroupLayout(keys: keys, minXs: frames.map(\.minX), maxXs: frames.map(\.maxX))
        }
        let groups = appGroups
        let widths = groups.map { group in
            let displayed = isCollapsed(group, autoCollapsed: autoCollapsed)
                ? Array(group.windows.prefix(1)) : group.windows
            let launcher = settings.needsGroupLauncher(group.id, windows: group.windows)
                ? [MinimalTaskbarSizing.iconSlotWidth * taskbarContentScale] : []
            return launcher + displayed.map { itemWidths[$0.id] ?? 0 }
        }
        let frames = TaskbarItemSizing.groupFrames(widths: widths, spacing: taskbarItemSpacing)
        return AppGroupLayout(keys: groups.map(\.id), minXs: frames.map(\.minX), maxXs: frames.map(\.maxX))
    }

}

private struct AppWindowGroup: Identifiable {
    let id: String
    let windows: [WindowModel]
    var hasRemoteSession: Bool { windows.contains(where: \.isUURemoteSession) }
}

private enum AppDragDirection: Equatable {
    case left
    case right
}

private struct PendingDropCandidate: Equatable {
    let appKey: String
    let direction: AppDragDirection
}

private struct AppGroupLayout {
    let keys: [String]
    let minXs: [CGFloat]
    let maxXs: [CGFloat]
}

private struct TaskbarGlassOutline: View, Animatable {
    var insets: CGSize
    let cornerRadius: CGFloat
    let glassOpacity: Double
    let tintOpacity: Double
    var waveController: MinimalWaveTransformController? = nil

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(insets.width, insets.height) }
        set { insets = CGSize(width: newValue.first, height: newValue.second) }
    }

    var body: some View {
        ZStack {
            TaskbarGlassSurface(cornerRadius: cornerRadius, opacity: glassOpacity,
                tintOpacity: waveController != nil ? tintOpacity : 0,
                leadingInset: insets.width, trailingInset: insets.height,
                waveController: waveController)
            if waveController == nil {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.black.opacity(tintOpacity))
                    .padding(.leading, insets.width)
                    .padding(.trailing, insets.height)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Keep native glass outside SwiftUI's compositing hierarchy.
private struct TaskbarGlassSurface: NSViewRepresentable {
    let cornerRadius: CGFloat
    let opacity: Double
    var tintOpacity: Double = 0
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    var waveController: MinimalWaveTransformController? = nil

    func makeNSView(context: Context) -> TaskbarGlassAnchorView {
        let view = TaskbarGlassAnchorView()
        waveController?.glassAnchor = view
        return view
    }

    func updateNSView(_ view: TaskbarGlassAnchorView, context: Context) {
        waveController?.glassAnchor = view
        let resolvedLeading = waveController?.lastGlassLeading ?? leadingInset
        let resolvedTrailing = waveController?.lastGlassTrailing ?? trailingInset
        view.configure(cornerRadius: cornerRadius, opacity: opacity, tintOpacity: tintOpacity,
            leadingInset: resolvedLeading, trailingInset: resolvedTrailing)
    }

    static func dismantleNSView(_ view: TaskbarGlassAnchorView, coordinator: ()) {
        view.detachGlass()
    }
}

private struct TaskbarApplicationIcon: View {
    let bundleIdentifier: String?
    let fallbackIcon: NSImage
    let size: CGFloat

    var body: some View {
        Group {
            if bundleIdentifier == "com.apple.iCal" {
                TimelineView(.periodic(from: .now, by: 20)) { context in
                    Image(nsImage: CalendarLiveIcon.image(for: context.date))
                        .resizable()
                }
            } else {
                Image(nsImage: fallbackIcon)
                    .resizable()
            }
        }
        .frame(width: size, height: size)
    }
}

private struct TaskItemProgressBar: View {
    let value: Double
    let scale: CGFloat

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.36))
                Capsule()
                    .fill(Color(red: 0.36, green: 0.96, blue: 0.36))
                    .frame(width: geometry.size.width * CGFloat(value))
                    .shadow(color: .green.opacity(0.45), radius: 2)
            }
            .clipShape(Capsule())
        }
        .frame(height: 2.5 * scale)
        .padding(.horizontal, 1.5 * scale)
        .padding(.bottom, 0.5 * scale)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.linear(duration: 0.18), value: value)
    }
}

private struct TaskItemProgressFill: View {
    let value: Double
    let cornerRadius: CGFloat

    var body: some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(Color(red: 0.20, green: 0.65, blue: 0.28))
                .frame(width: geometry.size.width * CGFloat(min(max(value, 0), 1)))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.linear(duration: 0.18), value: value)
    }
}

private struct TaskItemProgressLabel: View {
    let value: Double
    let scale: CGFloat
    private var percent: Int { min(99, max(0, Int((value * 100).rounded()))) }

    var body: some View {
        Text("\(percent)%")
            .font(.system(size: 11 * scale, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("进度 \(percent)%")
    }
}

/// Polls the actual pointer position because nonactivating taskbar panels can miss
/// SwiftUI hover transitions when another application owns the key window.
struct TaskbarPointerHoverTracker: NSViewRepresentable {
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> HoverView {
        HoverView()
    }

    func updateNSView(_ view: HoverView, context: Context) {
        view.onHover = onHover
    }

    static func dismantleNSView(_ view: HoverView, coordinator: ()) {
        view.stopTracking()
    }

    final class HoverView: NSView {
        var onHover: ((Bool) -> Void)?
        private var timer: Timer?
        private var wasInside = false
        private var hoverTrackingArea: NSTrackingArea?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
            let area = NSTrackingArea(rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(area)
            hoverTrackingArea = area
        }
        override func mouseEntered(with event: NSEvent) { reportHover(true) }
        override func mouseExited(with event: NSEvent) { reportHover(false) }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        deinit {
            timer?.invalidate()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            timer?.invalidate()
            timer = nil
            if window != nil {
                updateHover()
            } else {
                reportHover(false)
            }
        }

        func stopTracking() {
            timer?.invalidate()
            timer = nil
            reportHover(false)
        }

        private func updateHover() {
            guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else {
                reportHover(false)
                return
            }
            let point = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
            reportHover(bounds.contains(point))
        }

        private func reportHover(_ inside: Bool) {
            if inside {
                if timer == nil, window != nil {
                    let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                        self?.updateHover()
                    }
                    t.tolerance = 0.03
                    RunLoop.main.add(t, forMode: .common)
                    timer = t
                }
            } else {
                timer?.invalidate()
                timer = nil
            }
            guard inside != wasInside else { return }
            wasInside = inside
            onHover?(inside)
        }
    }
}

/// A stable reading surface above the clear outer glass; labels retain semantic colors.
private extension View {
    func activityCapsuleSurface(scale: CGFloat, transparency: Double, progress: Double? = nil) -> some View {
        let radius = 7 * scale
        return background {
            TaskbarReadableItemSurface(cornerRadius: radius, usesOverlapBackground: false,
                                       transparency: transparency)
            if let progress {
                TaskItemProgressFill(value: progress, cornerRadius: radius)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius))
    }
}

private struct SyncProgressCapsule: View {
    let badge: PunkBadge
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    let fontSize: CGFloat
    let transparency: Double
    @State private var hovered = false

    var body: some View {
        Button {
            NSWorkspace.shared.open(URL(string: "http://127.0.0.1:8384/")!)
        } label: {
            HStack(spacing: 7 * scale) {
                Image(systemName: badge.symbol)
                    .font(.system(size: 15 * scale, weight: .semibold))
                    .foregroundStyle(badge.tint)
                    .frame(width: 18 * scale, height: 18 * scale)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: scale) {
                    Text("PUNK")
                        .font(.system(size: max(9.5, fontSize) * scale, weight: .medium))
                    Text(badge.title)
                        .font(.system(size: max(8, min(fontSize - 2, 10)) * scale))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let progress = badge.progress {
                    TaskItemProgressLabel(value: progress, scale: scale)
                }
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 8 * scale)
            .frame(width: width, height: height)
            .background(Color.white.opacity(hovered ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 5 * scale))
            .contentShape(Rectangle())
        }
        .buttonStyle(ActivityCapsuleButtonStyle(scale: scale))
        .activityCapsuleSurface(scale: scale, transparency: transparency, progress: badge.progress)
        .onHover { hovered = $0 }
        .help(badge.detail)
        .accessibilityHint("打开 Syncthing 管理页面")
    }
}

private struct MusicPlaybackCapsule: View {
    let playback: MusicPlayback
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    let fontSize: CGFloat
    let iconSize: CGFloat
    let onTransport: (MusicTransport) -> Void

    var body: some View {
        HStack(spacing: 5 * scale) {
            Group {
                if let artwork = playback.artwork, let image = NSImage(data: artwork) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 4 * scale)
                        .fill(Color.primary.opacity(0.10))
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.system(size: 12 * scale, weight: .semibold))
                        }
                }
            }
            .frame(width: iconSize, height: iconSize)
            .clipShape(RoundedRectangle(cornerRadius: 4 * scale))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1 * scale) {
                Text(playback.title)
                    .font(.system(size: fontSize * scale, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(playback.artist.isEmpty ? "未知演唱者" : playback.artist)
                    .font(.system(size: max(8, min(fontSize - 2, 10)) * scale))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help([playback.title, playback.artist, playback.player.name].filter { !$0.isEmpty }.joined(separator: " · "))
            HStack(spacing: 1 * scale) {
                ForEach(MusicTransport.allCases, id: \.self) { command in
                    Button { onTransport(command) } label: {
                        Image(systemName: command.symbol(isPlaying: playback.isPlaying))
                            .font(.system(size: 11 * scale, weight: .semibold))
                            .frame(width: 24 * scale, height: min(height, 26 * scale))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(MusicTransportButtonStyle(cornerRadius: 4 * scale))
                    .disabled(!playback.availableControls.contains(command))
                    .opacity(playback.availableControls.contains(command) ? 1 : 0.34)
                    .help(playback.availableControls.contains(command)
                        ? command.label(isPlaying: playback.isPlaying) : "播放器未提供此控件")
                    .accessibilityLabel(command.label(isPlaying: playback.isPlaying))
                }
            }
        }
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 7 * scale)
        .frame(width: width, height: height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("音乐播放")
    }
}

private struct MusicTransportButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.2 : isHovered ? 0.12 : 0))
            }
            .onHover { isHovered = $0 }
    }
}

private struct TaskItemBackground: View {
    let scale: CGFloat
    let hovered: Bool
    let focused: Bool
    let distinct: Bool
    let progress: Double?
    var hiddenBackground = false

    var body: some View {
        let radius = 7 * scale
        ZStack {
            if !hiddenBackground {
                TaskbarReadableItemSurface(cornerRadius: radius, isHovered: hovered, isFocused: focused,
                    usesSubtleHoverPill: true, distinctStates: distinct)
            }
            if let progress {
                TaskItemProgressFill(value: progress, cornerRadius: radius)
            }
        }
    }
}

private struct TaskActivityStyle: ViewModifier {
    let scale: CGFloat
    let height: CGFloat
    let hiddenBackground: Bool
    let distinct: Bool
    let transparency: Double
    let progress: Double?
    let expanded: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background {
                TaskItemBackground(scale: scale, hovered: hovered, focused: expanded, distinct: distinct,
                    progress: progress, hiddenBackground: hiddenBackground)
                    .frame(height: height)
            }
            .opacity(hovered || expanded ? 1 : 1 - transparency * 0.2)
            .animation(nil, value: hovered)
            .contentShape(Rectangle())
            .background(TaskbarPointerHoverTracker { hovered = $0 })
            .onHover { hovered = $0 }
    }
}

private struct TaskbarReadableItemSurface: View {
    @Environment(\.taskFillDeferred) private var taskFillDeferred
    @ObservedObject private var overlapAppearance = TaskbarOverlapAppearance.shared
    let cornerRadius: CGFloat
    var isHovered = false
    var isFocused = false
    var usesSubtleHoverPill = false
    var distinctStates = false
    var usesOverlapBackground = true
    var transparency: Double = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(TaskbarItemHazeSettings.strengthKey) private var hazeStrength = 1.0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let usesTemporaryBackground = usesOverlapBackground && overlapAppearance.usesTemporaryItemBackground
        ZStack {
            if usesTemporaryBackground {
                shape.fill(Color.black.opacity(isFocused ? 0.55 : isHovered ? 0.40 : 0.30))
            } else if distinctStates {
                shape.fill(isFocused ? Color.black.opacity(reduceTransparency ? 0.80 : 0.45)
                    : Color.white.opacity(isHovered ? 0.20 : 0.055))
                shape.strokeBorder(Color.white.opacity(isFocused ? 0.26 : 0.065), lineWidth: 0.7)
            } else if usesSubtleHoverPill {
                // Keep the same shape mounted when hover and focus change together.
                let fill = reduceTransparency
                    ? Color(white: isFocused ? 0.25 : 0.36)
                    : (isFocused ? Color.black.opacity(0.24 * hazeStrength)
                                 : Color.white.opacity(0.12 * hazeStrength))
                shape.fill(isFocused || isHovered ? fill : Color.clear)
            } else if isFocused {
                shape.fill(colorScheme == .dark
                    ? Color(white: 0.30).opacity((reduceTransparency ? 1 : 0.96) * hazeStrength)
                    : Color.white.opacity((reduceTransparency ? 1 : 0.96) * hazeStrength))
            } else if reduceTransparency {
                shape.fill(Color(nsColor: .controlBackgroundColor))
            } else {
                shape.fill(.thinMaterial).opacity(isHovered ? 0.72 : 0.40)
                shape.fill(Color(nsColor: .controlBackgroundColor)
                    .opacity(isHovered ? 0.18 : 0.06))
            }
            if !usesSubtleHoverPill {
                shape.strokeBorder(Color.primary.opacity(
                    isFocused ? 0.20 : isHovered ? 0.10 : 0.035), lineWidth: 0.7)
            }
        }
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .opacity(taskFillDeferred ? 0 : (usesTemporaryBackground || reduceTransparency || isFocused ? 1 : 1 - transparency * 0.4))
        .animation(nil, value: taskFillDeferred)
        .allowsHitTesting(false)
    }
}

private struct TaskbarFocusIndicator: View {
    let scale: CGFloat
    let rowHeight: CGFloat
    let capsuleHeight: CGFloat

    var body: some View {
        MinimalTaskDockStyleIndicator(state: .focused, scale: scale)
            .offset(y: (rowHeight - capsuleHeight) / 2)
    }
}

private struct MinimalTaskDockStyleIndicator: View {
    let state: DockIconIndicatorState
    let scale: CGFloat
    @AppStorage(DeveloperDebugSettings.focusIndicatorEffectKey)
    private var focusIndicatorEffectRaw = FocusIndicatorEffect.mutedBlue.rawValue
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let indicatorSize = state.size(scale: scale)
        let center = FavoriteMagnificationLayout.runningIndicatorCenter * scale
        let effect = FocusIndicatorEffect(rawValue: focusIndicatorEffectRaw) ?? .mutedBlue
        let bottomInset = max(0, center - indicatorSize.height / 2)
        let baseAccent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .controlAccentColor
        let focusTop = Color(nsColor: baseAccent.blended(withFraction: isDark ? 0.34 : 0.24, of: .white) ?? baseAccent)
        let focusBottom = Color(nsColor: baseAccent.blended(withFraction: isDark ? 0.14 : 0.18, of: .black) ?? baseAccent)
        let shadowColor: Color = {
            guard state == .focused else { return .clear }
            switch effect {
            case .plain, .mutedBlue: return .clear
            case .dropShadow: return .black.opacity(isDark ? 0.65 : 0.35)
            case .ambientGlow:
                let glow = isDark ? (baseAccent.blended(withFraction: 0.18, of: .white) ?? baseAccent) : baseAccent
                return Color(nsColor: glow).opacity(isDark ? 0.80 : 0.45)
            case .liquidGlass, .softGradient: return .black.opacity(isDark ? 0.55 : 0.28)
            }
        }()
        let shadowRadius: CGFloat = {
            guard state == .focused else { return 0 }
            switch effect {
            case .plain, .mutedBlue: return 0
            case .dropShadow: return 2.6 * scale
            case .ambientGlow: return (isDark ? 4.5 : 3.0) * scale
            case .liquidGlass: return 2.2 * scale
            case .softGradient: return 2.4 * scale
            }
        }()
        let shadowY: CGFloat = (state == .focused && (effect == .dropShadow || effect == .liquidGlass || effect == .softGradient))
            ? 0.55 * scale : 0

        Capsule()
            .fill(state == .focused && effect == .softGradient
                  ? AnyShapeStyle(LinearGradient(colors: [focusTop, focusBottom], startPoint: .top, endPoint: .bottom))
                  : AnyShapeStyle(Color(nsColor: state.color(isDark: isDark))))
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(isDark ? 0.42 : 0.48),
                                  lineWidth: state == .focused && effect == .liquidGlass ? 0.55 * scale : 0)
            )
            .frame(width: indicatorSize.width, height: indicatorSize.height)
            .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowY)
            .padding(.bottom, bottomInset)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct TaskbarCollapsedAppView: View {
    let windows: [WindowModel]
    let badgeBeforeTitle: Bool
    let profileAvatars: [String: BrowserProfileAvatar]
    let availableWidth: CGFloat
    let itemHeight: CGFloat
    let hitHeight: CGFloat
    let motion: MinimalIconMotion
    let visualLift: CGFloat
    let contentScale: CGFloat
    let taskbarFontSize: CGFloat
    var iconOnly = false
    var hidesCapsule = false
    var distinctStates = false
    let nonSelectedItemTransparency: Double
    let progress: Double?
    let onSelect: (WindowModel) -> Void
    let onClose: (WindowModel) -> Void
    let contextMenuActions: () -> [FavoriteShelfMenuAction]
    let onContextMenuVisibilityChanged: (Bool) -> Void
    var focusOverride: Bool? = nil
    private var isFocused: Bool { focusOverride ?? windows.contains(where: \.isFocused) }
    @State private var isShowingWindows = false
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var groupBadge: WeChatWindowBadge? {
        if windows.contains(where: WeChatVoiceChatPolicy.matches) { return .voice }
        guard let first = windows.first?.weChatBadge,
              windows.allSatisfy({ $0.weChatBadge == first }) else { return nil }
        return first
    }

    private var sharedProfileAvatar: BrowserProfileAvatar? {
        guard profileAvatars.count == windows.count, let avatar = profileAvatars.values.first,
              profileAvatars.values.allSatisfy({ $0 == avatar }) else { return nil }
        return avatar
    }

    var body: some View {
        let representative = windows.first(where: \.isFocused) ?? windows[0]
        let compact = iconOnly || availableWidth < 70 * contentScale
        let iconSize = (iconOnly || hidesCapsule ? FavoriteMagnificationLayout.iconSize
                        : TaskbarItemSizing.capsuleIconSize) * contentScale
        let leadingInset = iconOnly ? 0 : (hidesCapsule ? (compact ? 2 : 3) : (compact ? 2 : 7)) * contentScale
        let trailingInset = iconOnly ? 0 : (hidesCapsule ? (compact ? 2 : 6) : (compact ? 2 : 7)) * contentScale
        let containerHeight = hidesCapsule ? hitHeight : itemHeight
        let textShadowColor: Color = hidesCapsule
            ? (colorScheme == .dark ? Color.black.opacity(0.55) : .clear)
            : (isFocused ? .clear : Color.black.opacity(0.8))
        Button { isShowingWindows.toggle() } label: {
            HStack(spacing: (hidesCapsule ? 6 : 7) * contentScale) {
                TaskbarApplicationIcon(
                    bundleIdentifier: representative.bundleIdentifier,
                    fallbackIcon: representative.applicationIcon
                        ?? NSImage(named: NSImage.applicationIconName)
                        ?? NSImage(size: NSSize(width: 24, height: 24)),
                    size: iconSize
                )
                    .browserProfileAvatar(sharedProfileAvatar, iconSize: iconSize)
                    .weChatCornerBadge(compact || !badgeBeforeTitle ? groupBadge : nil, iconSize: iconSize)
                    .overlay(alignment: .topTrailing) {
                        if compact && windows.count > 1 {
                            Text("\(windows.count)")
                                .font(.system(size: 8 * contentScale, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(2 * contentScale)
                                .background(Color.accentColor, in: Circle())
                                .offset(x: 4 * contentScale, y: -4 * contentScale)
                        }
                    }
                if !compact {
                    TaskWindowTitle.taskTitle(representative.applicationName, settings: false,
                        badge: badgeBeforeTitle ? groupBadge : nil, size: taskbarFontSize * contentScale,
                        shadow: textShadowColor, radius: hidesCapsule ? 1.2 : 1.5)
                        .font(.system(size: taskbarFontSize * contentScale, weight: isFocused ? .semibold : .medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(windows.count)")
                        .font(.system(size: 10 * contentScale, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.primary.opacity(0.82))
                        .padding(.horizontal, 5 * contentScale)
                        .padding(.vertical, 2 * contentScale)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.10), in: Capsule())
                    if let progress, availableWidth >= 125 * contentScale {
                        TaskItemProgressLabel(value: progress, scale: contentScale)
                    }
                }
            }
            .padding(.leading, leadingInset)
            .padding(.trailing, trailingInset)
            .frame(maxWidth: .infinity, minHeight: containerHeight, maxHeight: containerHeight)
            .background {
                if !iconOnly && !hidesCapsule {
                    TaskItemBackground(scale: contentScale, hovered: isHovered, focused: isFocused,
                        distinct: distinctStates, progress: progress)
                        .frame(height: itemHeight)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if hidesCapsule && !iconOnly {
                    if progress == nil {
                        MinimalTaskDockStyleIndicator(state: .resolve(windows) { _ in isFocused }, scale: contentScale)
                            .frame(width: iconSize)
                            .padding(.leading, leadingInset)
                    }
                } else if !iconOnly && progress == nil && isFocused {
                    TaskbarFocusIndicator(scale: contentScale, rowHeight: hitHeight, capsuleHeight: itemHeight)
                        .frame(maxWidth: .infinity, alignment: compact ? .center : .leading)
                        .padding(.leading, compact ? 0 : leadingInset + (iconSize - DockIconIndicatorState.focused.size(scale: contentScale).width) / 2)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress, !iconOnly { TaskItemProgressBar(value: progress, scale: contentScale) }
            }
            .scaleEffect(x: 1, y: motion.scale)
            .offset(y: -visualLift - motion.lift)
            .frame(height: hitHeight)
            .overlay(alignment: .bottom) {
                if iconOnly {
                    MinimalTaskDockStyleIndicator(state: .resolve(windows) { _ in isFocused }, scale: contentScale)
                        .offset(y: -visualLift - motion.lift)
                        .allowsHitTesting(false)
                }
            }
            .background(Color.black.opacity(0.001))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isFocused || isHovered
            ? 1 : 1 - nonSelectedItemTransparency * 0.2)
        .animation(nil, value: isHovered)
        .background(TaskbarPointerHoverTracker { isHovered = $0 })
        .onHover { isHovered = $0 }
        .help("\(representative.applicationName)：\(windows.count) 个窗口，点击选择"
              + (progress.map { "；进度 \(Int($0 * 100))%" } ?? ""))
        .accessibilityLabel("\(representative.applicationName)，\(windows.count) 个窗口，点击选择")
        .accessibilityValue(isFocused ? "当前焦点窗口"
            : isHovered ? "鼠标悬停" : "非焦点窗口")
        .floatingBubbleContextMenu(actions: contextMenuActions(),
            iconCenterX: availableWidth < 72 * contentScale
                ? availableWidth / 2
                : (hidesCapsule ? 16 : 17) * contentScale,
            onVisibilityChange: { isOpen in
                if isOpen { isShowingWindows = false }
                onContextMenuVisibilityChanged(isOpen)
            })
        .floatingBubbleWindow(isPresented: $isShowingWindows) {
            VStack(alignment: .leading, spacing: 6) {
                Text(representative.applicationName).font(.headline)
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(windows) { window in
                            FloatingBubbleWindowChoiceRow(
                                title: window.taskbarDisplayTitle,
                                weChatBadge: window.weChatBadge, isSettingsWindow: window.isSettingsWindow,
                                profileAvatar: profileAvatars[window.id],
                                isMinimized: window.isMinimized,
                                isFocused: window.isFocused,
                                onSelect: {
                                    isShowingWindows = false
                                    onSelect(window)
                                },
                                onClose: { onClose(window) })
                        }
                    }
                }
                .frame(height: min(360, CGFloat(windows.count) * 32))
            }
            .padding(12)
            .frame(width: 280)
        }
    }
}

private struct DownloadBubbleRow: View {
    let task: BrowserDownloadTask
    let onOpenDownloads: () -> Void
    let onOpenFile: (@escaping (Bool) -> Void) -> Void
    let onRevealFile: (@escaping (Bool) -> Void) -> Void
    let onClose: () -> Void
    @State private var hovered = false
    @State private var isOpening = false

    private func open(reveal: Bool) {
        guard !isOpening else { return }
        isOpening = true
        (reveal ? onRevealFile : onOpenFile) { _ in isOpening = false }
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                if task.download.isComplete { open(reveal: false) }
                else { onOpenDownloads() }
            } label: {
                HStack(spacing: 9) {
                    if task.download.isComplete {
                        CompletedDownloadIcon(size: 26)
                    } else {
                        Image(nsImage: DownloadFileIcon.image(for: task.download.filename))
                            .resizable().scaledToFit()
                            .frame(width: 26, height: 26)
                    }
                    Text(isOpening ? "正在打开…" : task.download.filename)
                        .font(.system(size: 13, weight: .regular))
                        .lineLimit(1)
                        .foregroundStyle(hovered ? Color.white : Color.primary)
                    Spacer(minLength: 0)
                    if !task.download.isComplete {
                        if task.download.paused {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 11))
                        } else if let progress = task.progress {
                            Text("\(Int(progress * 100))%")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                        } else {
                            ProgressView().controlSize(.mini)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .dockMenuFocusAppearance()
            .disabled(isOpening)
            .accessibilityLabel(task.download.isComplete
                ? "打开文件：\(task.download.filename)" : "下载：\(task.download.filename)")

            if task.download.isComplete {
                Button { open(reveal: true) } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 22, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .dockMenuFocusAppearance()
                .disabled(isOpening)
                .accessibilityLabel("打开文件夹")
                .help("打开文件夹并选中文件")

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 22, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .dockMenuFocusAppearance()
                .accessibilityLabel("关闭下载任务")
                .help("关闭下载任务，不删除文件")
            }
        }
        .foregroundStyle(hovered ? Color.white : Color.secondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background {
            if hovered {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

private struct CompletedDownloadIcon: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "arrow.down.to.line")
            .font(.system(size: size * 0.68, weight: .medium))
            .foregroundStyle(Color.primary)
            .frame(width: size, height: size)
            .overlay(alignment: .topTrailing) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(Color.green)
                    .offset(x: size * 0.08, y: -size * 0.08)
            }
            .accessibilityHidden(true)
    }
}

private struct DownloadTaskItemView: View {
    private enum HoverRegion { case folder, close }
    let task: BrowserDownloadTask
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    let fontSize: CGFloat
    let iconSize: CGFloat
    let onOpenDownloads: () -> Void
    let onOpenFile: (@escaping (Bool) -> Void) -> Void
    let onRevealFile: (@escaping (Bool) -> Void) -> Void
    let onClose: () -> Void
    @State private var hoveredRegion: HoverRegion?
    @State private var isOpening = false

    private func open(reveal: Bool) {
        guard !isOpening else { return }
        isOpening = true
        let action = reveal ? onRevealFile : onOpenFile
        action { _ in isOpening = false }
    }

    var body: some View {
        HStack(spacing: 0) {
            Button {
                if task.download.isComplete { open(reveal: false) }
                else { onOpenDownloads() }
            } label: {
                HStack(spacing: 7 * scale) {
                    if task.download.isComplete {
                        CompletedDownloadIcon(size: iconSize)
                    } else {
                        Image(nsImage: DownloadFileIcon.image(for: task.download.localPath ?? task.download.filename))
                        .resizable().scaledToFit()
                        .frame(width: iconSize, height: iconSize)
                        .accessibilityHidden(true)
                    }
                    Text(isOpening ? "正在打开…" : task.download.filename)
                        .font(.system(size: fontSize * scale, weight: .medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if !task.download.isComplete {
                        if task.download.paused {
                            Image(systemName: "pause.fill").font(.system(size: 10 * scale))
                        } else if let progress = task.progress, width >= 105 * scale {
                            TaskItemProgressLabel(value: progress, scale: scale)
                        } else { ProgressView().controlSize(.mini) }
                    }
                }
                .padding(.leading, 8 * scale).padding(.trailing, 4 * scale)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(task.download.isComplete ? "打开文件：\(task.download.filename)" : "下载：\(task.download.filename)")
            .help(task.download.isComplete ? "打开文件：\(task.download.filename)"
                : task.browser == .safari ? "切换到 Safari 查看下载" : "打开浏览器下载列表")
            if task.download.isComplete {
                Button { open(reveal: true) } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 13 * scale, weight: .medium))
                        .frame(width: 28 * scale, height: height)
                        .background(Color.white.opacity(hoveredRegion == .folder ? 0.16 : 0),
                            in: RoundedRectangle(cornerRadius: 5 * scale))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("打开文件夹").help("打开文件夹并选中文件")
                .onHover { inside in updateHoverRegion(.folder, inside: inside) }
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11 * scale, weight: .semibold))
                        .frame(width: 24 * scale, height: height)
                        .background(Color.white.opacity(hoveredRegion == .close ? 0.16 : 0),
                            in: RoundedRectangle(cornerRadius: 5 * scale))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("关闭下载任务").help("关闭下载任务，不删除文件")
                .onHover { inside in updateHoverRegion(.close, inside: inside) }
            }
        }
        .buttonStyle(ActivityCapsuleButtonStyle(scale: scale))
        .disabled(isOpening)
        .foregroundStyle(Color.primary)
        .frame(width: width, height: height)
    }

    private func updateHoverRegion(_ region: HoverRegion, inside: Bool) {
        if inside { hoveredRegion = region }
        else if hoveredRegion == region { hoveredRegion = nil }
    }
}

private struct ActivityCapsuleButtonStyle: ButtonStyle {
    let scale: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(configuration.isPressed ? 0.24 : 0),
                        in: RoundedRectangle(cornerRadius: 5 * scale))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.07), value: configuration.isPressed)
    }
}

private struct UURemoteConnectionLight: View {
    let metrics: UURemoteConnectionMetrics
    let size: CGFloat

    private var color: Color {
        switch metrics.quality {
        case .good: return .green
        case .fair: return .yellow
        case .poor: return .red
        case .unknown: return Color(nsColor: .systemGray)
        }
    }

    var body: some View {
        Circle()
            .fill(color)
            .overlay(Circle().strokeBorder(.white, lineWidth: max(0.7, size * 0.085)))
            .frame(width: size, height: size)
            .help(metrics.help)
            .accessibilityLabel(metrics.help)
    }
}

struct WindowTaskItemView: View {
    let window: WindowModel
    var badgeBeforeTitle = false
    var profileAvatar: BrowserProfileAvatar? = nil
    let availableWidth: CGFloat
    var nonSelectedItemTransparency: Double = 0
    var shortcutLabel: String? = nil
    var itemHeight: CGFloat = 31
    var contentScale: CGFloat = 1
    var taskbarFontSize: CGFloat = SettingsStore.defaultTaskbarItemFontSize
    var distinctStates = false
    var hidesCapsule = false
    var progress: Double? = nil
    var visualLift: CGFloat = 0
    var taskbarBaseHeight: CGFloat = SettingsStore.layoutReferenceTaskbarHeight
    var magnifiedPeakScale: CGFloat = 1
    var isHovered = false
    var focusOverride: Bool? = nil
    @Environment(\.colorScheme) private var colorScheme
    private var isFocused: Bool { focusOverride ?? window.isFocused }

    private var taskItemTitle: String {
        let title = window.taskbarDisplayTitle
        let insets = TaskbarItemSizing.titleInsets(fontSize: taskbarFontSize, scale: contentScale,
            marked: false, bare: hidesCapsule, progress: progress != nil && availableWidth >= 105 * contentScale)
        // A separate badge occupies the same column on both lines. Only the
        // inline settings gear participates in the first line's text metrics.
        let badgeWidth = badgeBeforeTitle && window.weChatBadge != nil ? taskbarFontSize * contentScale * 1.18 : 0
        return TaskbarItemSizing.balancedTitle(title, width: availableWidth - insets - badgeWidth,
            size: taskbarFontSize * contentScale, marked: window.isSettingsWindow)
    }

    var body: some View {
        let showsTitle = availableWidth >= textVisibilityWidth
        let leadingInset = (hidesCapsule ? (showsTitle ? 3 : 2) : (showsTitle ? 8 : 3)) * contentScale
        let trailingInset = (hidesCapsule ? (showsTitle ? 6 : 2) : (showsTitle ? 8 : 3)) * contentScale
        let containerHeight = hidesCapsule ? taskbarBaseHeight : itemHeight
        let resolvedIconSize = hidesCapsule ? FavoriteMagnificationLayout.iconSize * contentScale : iconSize
        let textShadowColor: Color = hidesCapsule
            ? (colorScheme == .dark ? Color.black.opacity(0.55) : .clear)
            : (!isFocused ? Color.black.opacity(0.8) : .clear)
        return HStack(alignment: .center, spacing: availableWidth < textVisibilityWidth ? 0 : (hidesCapsule ? 6 : 7) * contentScale) {
            TaskbarApplicationIcon(
                bundleIdentifier: window.bundleIdentifier,
                fallbackIcon: window.applicationIcon ?? fallbackIcon,
                size: resolvedIconSize
            )
                .browserProfileAvatar(profileAvatar, iconSize: resolvedIconSize)
                .weChatCornerBadge(showsTitle && badgeBeforeTitle ? nil : window.weChatBadge, iconSize: resolvedIconSize)
                .overlay(alignment: .bottomTrailing) {
                    if window.isUURemoteSession {
                        UURemoteConnectionLight(metrics: window.uuRemoteMetrics ?? .init(),
                            size: resolvedIconSize * 0.30)
                            .offset(y: -resolvedIconSize * 0.14)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if let shortcutLabel {
                        Text(shortcutLabel)
                            .font(.system(size: 10 * contentScale, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(width: 14 * contentScale, height: 14 * contentScale)
                            .background(Color.accentColor, in: Circle())
                            .offset(x: 4 * contentScale, y: -4 * contentScale)
                            .accessibilityHidden(true)
                    }
                }
                .opacity(1)
            if availableWidth >= textVisibilityWidth {
                TaskWindowTitle.taskTitle(taskItemTitle, settings: window.isSettingsWindow,
                                          badge: badgeBeforeTitle ? window.weChatBadge : nil,
                                             size: taskbarFontSize * contentScale, shadow: textShadowColor, radius: hidesCapsule ? 1.2 : 1.5)
                    .font(.system(size: taskbarFontSize * contentScale, weight: isFocused ? .semibold : .medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let progress, availableWidth >= 105 * contentScale {
                TaskItemProgressLabel(value: progress, scale: contentScale)
            }
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, trailingInset)
        .frame(maxWidth: .infinity, minHeight: containerHeight, maxHeight: containerHeight, alignment: availableWidth < textVisibilityWidth ? .center : .leading)
        .background {
            if !hidesCapsule {
                TaskItemBackground(scale: contentScale, hovered: isHovered, focused: isFocused,
                    distinct: distinctStates, progress: progress)
                    .frame(height: itemHeight)
            }
        }
        .overlay(alignment: .bottomLeading) {
            if hidesCapsule {
                if progress == nil {
                    MinimalTaskDockStyleIndicator(state: .resolve([window]) { _ in isFocused }, scale: contentScale)
                        .frame(width: resolvedIconSize)
                        .padding(.leading, leadingInset)
                }
            } else if progress == nil && isFocused {
                TaskbarFocusIndicator(scale: contentScale, rowHeight: taskbarBaseHeight, capsuleHeight: itemHeight)
                    .frame(maxWidth: .infinity, alignment: showsTitle ? .leading : .center)
                    .padding(.leading, showsTitle ? leadingInset + (resolvedIconSize - DockIconIndicatorState.focused.size(scale: contentScale).width) / 2 : 0)
            }
        }
        .overlay(alignment: .bottom) {
            if let progress {
                TaskItemProgressBar(value: progress, scale: contentScale)
            }
        }
        .opacity(isFocused || isHovered ? 1 : 1 - nonSelectedItemTransparency * 0.2)
        .zIndex(isHovered ? 2 : (isFocused ? 1 : 0))
        .animation(nil, value: isHovered)
        .offset(y: -visualLift)
        .background {
            let magnifiedIconTop = (FavoriteMagnificationLayout.iconBottomInset
                - FavoriteMagnificationLayout.lift(for: magnifiedPeakScale)
                + FavoriteMagnificationLayout.iconSize * magnifiedPeakScale) * contentScale
            let taskItemTop = (taskbarBaseHeight + containerHeight) / 2
            let extraLift = max(0, magnifiedIconTop - taskItemTop)
            MinimalNameHintAnchor(
                title: window.applicationName,
                enabled: !window.applicationName.isEmpty,
                presented: isHovered,
                sizeScale: contentScale,
                topOffset: -extraLift
            )
        }
    }

    private var fallbackIcon: NSImage {
        NSImage(named: NSImage.applicationIconName) ?? NSImage(size: NSSize(width: 24, height: 24))
    }

    private var iconSize: CGFloat { TaskbarItemSizing.capsuleIconSize * contentScale }

    private var textVisibilityWidth: CGFloat {
        72 * contentScale
    }

}

private struct TaskbarControlButton: View {
    let systemImage: String
    let help: String
    var scale: CGFloat = 1
    var isTaskbarMode = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12 * scale, weight: .medium))
                .frame(width: 28 * scale, height: 28 * scale)
                .contentShape(Rectangle())
                .background(
                    Color.primary.opacity(isHovered ? 0.09 : 0),
                    in: RoundedRectangle(cornerRadius: 7 * scale)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(
            isTaskbarMode ? .easeInOut(duration: 0.24) : .easeOut(duration: 0.12),
            value: isHovered
        )
        .help(help)
    }
}

private enum InstalledApplicationCatalog {
    struct Snapshot {
        let applications: [FavoriteApp]
        let bundleStemsByID: [String: String]
        let newlyInstalled: [(app: FavoriteApp, addedDate: Date)]
    }

    private static let lock = NSLock()
    private static var cachedSignature: String?
    private static var cachedSnapshot: Snapshot?
    private static var prewarmScheduled = false

    private static var catalogRoots: [URL] {
        let manager = FileManager.default
        return [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true),
            manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true)
        ]
    }

    private static func currentRootsSignature() -> String {
        let fm = FileManager.default
        var parts: [String] = []
        parts.reserveCapacity(5)
        for root in catalogRoots {
            if let attrs = try? fm.attributesOfItem(atPath: root.path),
               let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 {
                parts.append(String(Int64(mtime * 1000)))
            } else {
                parts.append("0")
            }
        }
        return parts.joined(separator: "|")
    }

    static func cachedSnapshotIfValid() -> Snapshot? {
        let sig = currentRootsSignature()
        lock.lock()
        defer { lock.unlock() }
        guard cachedSignature == sig else { return nil }
        return cachedSnapshot
    }

    static func latestCachedSnapshot() -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return cachedSnapshot
    }

    static func loadSnapshot() -> Snapshot {
        if let valid = cachedSnapshotIfValid() {
            return valid
        }
        let sig = currentRootsSignature()
        let apps = load()
        var stems: [String: String] = [:]
        stems.reserveCapacity(apps.count)
        for app in apps {
            if let path = app.bundlePath, !path.isEmpty {
                stems[app.id] = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            }
        }
        let recent = loadNewlyInstalled()
        let snapshot = Snapshot(applications: apps, bundleStemsByID: stems, newlyInstalled: recent)
        lock.lock()
        cachedSignature = sig
        cachedSnapshot = snapshot
        lock.unlock()
        FavoriteApplicationIcon.prewarmThumbnails(for: apps, size: 30)
        return snapshot
    }

    static func prewarmIfNeeded() {
        lock.lock()
        if prewarmScheduled {
            lock.unlock()
            return
        }
        prewarmScheduled = true
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.2) {
            _ = loadSnapshot()
        }
    }

    static func load() -> [FavoriteApp] {
        let manager = FileManager.default
        let roots = catalogRoots
        var applications: [FavoriteApp] = []
        var seen = Set<String>()
        for root in roots {
            guard let entries = manager.enumerator(at: root, includingPropertiesForKeys: [.localizedNameKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in entries where url.pathExtension.lowercased() == "app" {
                guard let bundle = Bundle(url: url.resolvingSymlinksInPath()) else { continue }
                let fileName = manager.displayName(atPath: url.path)
                let id = bundle.bundleIdentifier ?? "name:\(fileName)"
                let name = chineseDisplayName(for: bundle)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? fileName
                guard seen.insert(id).inserted else { continue }
                applications.append(FavoriteApp(id: id, bundleIdentifier: bundle.bundleIdentifier,
                    applicationName: name, bundlePath: url.path))
            }
        }
        return applications.sorted { $0.applicationName.localizedStandardCompare($1.applicationName) == .orderedAscending }
    }

    private static func chineseDisplayName(for bundle: Bundle) -> String? {
        guard let resources = bundle.resourceURL else { return nil }
        let table = NSDictionary(contentsOf: resources.appendingPathComponent("InfoPlist.loctable"))
            as? [String: Any] ?? [:]
        let localizations = Set(bundle.localizations).union(table.keys).filter {
            let language = $0.lowercased().replacingOccurrences(of: "_", with: "-")
            return language == "zh" || language.hasPrefix("zh-")
        }.sorted()
        let preferred = Bundle.preferredLocalizations(from: localizations, forPreferences: ["zh-Hans", "zh-Hant"])
        for localization in preferred + localizations.filter({ !preferred.contains($0) }) {
            let stringsURL = resources.appendingPathComponent("\(localization).lproj/InfoPlist.strings")
            let strings = NSDictionary(contentsOf: stringsURL) as? [String: String] ?? [:]
            let tableStrings = table[localization] as? [String: Any]
            for key in ["CFBundleDisplayName", "CFBundleName"] {
                if let name = strings[key] ?? (tableStrings?[key] as? String), !name.isEmpty { return name }
            }
        }
        return nil
    }

    static func loadNewlyInstalled(maxAge: TimeInterval = NewlyInstalledAppStore.maxInstallAge) -> [(app: FavoriteApp, addedDate: Date)] {
        let manager = FileManager.default
        let now = Date()
        let cutoff = now.addingTimeInterval(-maxAge)
        let selfBundleID = Bundle.main.bundleIdentifier
        let roots = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey, .localizedNameKey]
        var candidates: [(app: FavoriteApp, url: URL, addedDate: Date)] = []
        var seen = Set<String>()
        for root in roots {
            guard let urls = try? manager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in urls where url.pathExtension.lowercased() == "app" {
                let values = try? url.resourceValues(forKeys: keys)
                guard let addedDate = values?.addedToDirectoryDate ?? values?.creationDate,
                      addedDate >= cutoff else { continue }
                guard let bundle = Bundle(url: url.resolvingSymlinksInPath()) else { continue }
                if let selfBundleID, bundle.bundleIdentifier == selfBundleID { continue }
                let fileName = manager.displayName(atPath: url.path)
                let id = bundle.bundleIdentifier ?? "name:\(fileName)"
                guard seen.insert(id).inserted else { continue }
                let name = chineseDisplayName(for: bundle)
                    ?? (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? fileName
                let app = FavoriteApp(
                    id: id,
                    bundleIdentifier: bundle.bundleIdentifier,
                    applicationName: name,
                    bundlePath: url.path
                )
                candidates.append((app: app, url: url, addedDate: addedDate))
            }
        }

        // 1. Exclude bulk directory-addition clusters (e.g. macOS OS upgrades, Migration
        //    Assistant, or Time Machine restores stamping >= 5 apps within 120 seconds).
        let timestamps = candidates.map { $0.addedDate.timeIntervalSince1970 }
        let nonBulkCandidates = candidates.filter { candidate in
            let ts = candidate.addedDate.timeIntervalSince1970
            let clusterSize = timestamps.reduce(into: 0) { count, other in
                if abs(other - ts) <= 120 { count += 1 }
            }
            return clusterSize < 5
        }

        // 2. Exclude apps already launched after installation according to macOS Spotlight
        //    metadata (e.g. opened from Finder, Spotlight, Xcode, or an auto-updated app).
        let results: [(app: FavoriteApp, addedDate: Date)] = nonBulkCandidates.compactMap { item in
            if let md = MDItemCreateWithURL(kCFAllocatorDefault, item.url as CFURL) {
                let useCount = (MDItemCopyAttribute(md, "kMDItemUseCount" as CFString) as? NSNumber)?.intValue ?? 0
                if useCount >= 2 { return nil }
                if let lastUsed = MDItemCopyAttribute(md, kMDItemLastUsedDate) as? Date,
                   lastUsed.timeIntervalSince(item.addedDate) > 5 {
                    return nil
                }
            }
            return (app: item.app, addedDate: item.addedDate)
        }

        return results.sorted {
            if $0.addedDate != $1.addedDate { return $0.addedDate > $1.addedDate }
            return $0.app.applicationName.localizedStandardCompare($1.app.applicationName) == .orderedAscending
        }
    }
}

enum NewlyInstalledAppStore {
    static let maxInstallAge: TimeInterval = 3 * 24 * 3600
    static let maxOpenCount = 0

    private static let dismissedKey = "taskdock.dismissedNewAppTimestampsV1"
    private static let openHistoryKey = "taskdock.newAppOpenHistoryV1"
    private static let cacheLock = NSLock()
    private static var cachedDismissed: [String: TimeInterval]?
    private static var cachedOpenHistory: [String: [TimeInterval]]?

    private static func dismissedTimestamps() -> [String: TimeInterval] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cachedDismissed { return cachedDismissed }
        let loaded = (UserDefaults.standard.dictionary(forKey: dismissedKey) as? [String: TimeInterval]) ?? [:]
        cachedDismissed = loaded
        return loaded
    }

    private static func openHistory() -> [String: [TimeInterval]] {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cachedOpenHistory { return cachedOpenHistory }
        let loaded = (UserDefaults.standard.dictionary(forKey: openHistoryKey) as? [String: [TimeInterval]]) ?? [:]
        cachedOpenHistory = loaded
        return loaded
    }

    static func dismiss(_ appID: String, at date: Date = Date()) {
        var dict = dismissedTimestamps()
        dict[appID] = date.timeIntervalSince1970
        cacheLock.lock()
        cachedDismissed = dict
        cacheLock.unlock()
        UserDefaults.standard.set(dict, forKey: dismissedKey)
    }

    static func recordOpen(_ appID: String, at date: Date = Date()) {
        let now = date.timeIntervalSince1970
        var history = openHistory()
        var timestamps = (history[appID] ?? []).filter { now - $0 <= maxInstallAge * 2 }
        // Deduplicate rapid duplicate notifications for the same single launch (within 2s).
        if let last = timestamps.last, abs(now - last) < 2.0 { return }
        timestamps.append(now)
        history[appID] = timestamps
        cacheLock.lock()
        cachedOpenHistory = history
        cacheLock.unlock()
        UserDefaults.standard.set(history, forKey: openHistoryKey)
    }

    static func isEligible(_ appID: String, addedDate: Date) -> Bool {
        let addedTS = addedDate.timeIntervalSince1970
        if let dismissedTS = dismissedTimestamps()[appID], dismissedTS >= addedTS - 1 {
            return false
        }
        // Any app that has ever been opened before (including prior to an in-place app update)
        // is an existing app rather than a brand-new unlaunched installation.
        if let priorOpens = openHistory()[appID], !priorOpens.isEmpty {
            return false
        }
        return 0 <= maxOpenCount
    }
}

private struct ApplicationsGridIcon: View, Equatable {
    let highlighted: Bool

    private static let idleImage = makeImage(highlighted: false)
    private static let highlightedImage = makeImage(highlighted: true)
    static let idleNSImage: NSImage = {
        guard let cgImage = idleImage else {
            return NSImage(systemSymbolName: "square.grid.3x3.fill", accessibilityDescription: nil) ?? NSImage()
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: 128, height: 128))
    }()

    var body: some View {
        if let image = highlighted ? Self.highlightedImage : Self.idleImage {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
        } else {
            Image(systemName: "square.grid.3x3.fill")
                .resizable().scaledToFit()
                .foregroundStyle(.white)
                .accessibilityHidden(true)
        }
    }

    // Render the silver-frost Launchpad-style 3x3 icon at high resolution so
    // scaling during hover wave magnification remains razor sharp.
    private static func makeImage(highlighted: Bool) -> CGImage? {
        let pixels = 256
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: pixels, height: pixels,
            bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        // Work in a 128x128 coordinate system with y=0 at bottom (standard CoreGraphics).
        context.scaleBy(x: 2, y: 2)

        // Match Apple HIG macOS app icon squircle proportion (824/1024 ≈ 80.5% of canvas)
        // so visual size matches Finder, Calendar, Notes, and other native icons identically.
        let box = CGRect(x: 12.5, y: 12.5, width: 103, height: 103)
        let cornerRadius: CGFloat = 23.2
        let backgroundPath = CGPath(roundedRect: box, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)

        // Subtle native icon drop shadow within the HIG transparent margin
        context.saveGState()
        context.setShadow(
            offset: CGSize(width: 0, height: -2.2),
            blur: 4.8,
            color: CGColor(colorSpace: space, components: [0, 0, 0, 0.28])!
        )
        context.setFillColor(red: 0.90, green: 0.91, blue: 0.94, alpha: 1.0)
        context.addPath(backgroundPath)
        context.fillPath()
        context.restoreGState()

        // Silver-white vertical gradient background
        context.saveGState()
        context.addPath(backgroundPath)
        context.clip()
        let topWhite: CGFloat = highlighted ? 1.00 : 0.97
        let bottomRed: CGFloat = highlighted ? 0.89 : 0.84
        let bottomGreen: CGFloat = highlighted ? 0.91 : 0.86
        let bottomBlue: CGFloat = highlighted ? 0.95 : 0.90
        let bgColors = [
            CGColor(colorSpace: space, components: [topWhite, topWhite, min(1, topWhite + 0.01), 1.0])!,
            CGColor(colorSpace: space, components: [bottomRed, bottomGreen, bottomBlue, 1.0])!
        ] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: bgColors, locations: [0, 1]) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: box.midX, y: box.maxY),
                end: CGPoint(x: box.midX, y: box.minY),
                options: []
            )
        }
        context.restoreGState()

        // Crisp specular rim
        let rimRect = box.insetBy(dx: 0.85, dy: 0.85)
        let rimPath = CGPath(roundedRect: rimRect, cornerWidth: cornerRadius - 0.85, cornerHeight: cornerRadius - 0.85, transform: nil)
        context.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 0.85)
        context.setLineWidth(1.7)
        context.addPath(rimPath)
        context.strokePath()

        // 3x3 pastel-vibrant Launchpad tiles
        let palette: [(CGFloat, CGFloat, CGFloat)] = [
            (0.16, 0.56, 0.98), (0.22, 0.78, 0.48), (1.00, 0.62, 0.16),
            (0.96, 0.34, 0.38), (0.60, 0.40, 0.96), (0.98, 0.78, 0.16),
            (0.18, 0.72, 0.84), (0.94, 0.36, 0.68), (0.36, 0.44, 0.94)
        ]
        let cell: CGFloat = 19.5
        let gap: CGFloat = 7.0
        let total = cell * 3 + gap * 2
        let startX = box.midX - total / 2
        let startY = box.midY - total / 2
        for row in 0..<3 {
            for col in 0..<3 {
                let x = startX + CGFloat(col) * (cell + gap)
                let y = startY + CGFloat(2 - row) * (cell + gap)
                let tileRect = CGRect(x: x, y: y, width: cell, height: cell)
                let tilePath = CGPath(roundedRect: tileRect, cornerWidth: 5.4, cornerHeight: 5.4, transform: nil)
                let (r, g, b) = palette[row * 3 + col]
                context.saveGState()
                context.setShadow(
                    offset: CGSize(width: 0, height: -1.2),
                    blur: 2.4,
                    color: CGColor(colorSpace: space, components: [0, 0, 0, 0.16])!
                )
                context.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
                context.addPath(tilePath)
                context.fillPath()
                context.restoreGState()
            }
        }
        return context.makeImage()
    }
}

private struct RecentApplicationDockView: View {
    private let hoverBehavior = RecentAppHoverBehavior.nameBubble.rawValue
    @ObservedObject var settings: SettingsStore
    @ObservedObject var popoverState: RecentAppPopoverState
    let sizeScale: CGFloat
    let isDark: Bool
    let visualLift: CGFloat
    let motion: MinimalIconMotion
    let extendsHitToBottom: Bool
    let showsInlineNameHint: Bool
    let blurredByFavorites: Bool
    var embedsIcon: Bool = true
    var waveController: MinimalWaveTransformController? = nil
    var waveSlot: Int? = nil
    let onOpen: (FavoriteApp) -> Void
    let onQuit: (FavoriteApp) -> Void
    let onFavorite: (FavoriteApp) -> Bool
    let onUnfavorite: (FavoriteApp) -> Void
    let onPopoverVisibilityChanged: (Bool) -> Void
    var contextMenuActions: () -> [FavoriteShelfMenuAction] = { [] }
    var onContextMenuVisibilityChanged: (Bool) -> Void = { _ in }
    @State private var isButtonHovered = false
    @State private var hoverDismissTask: DispatchWorkItem?
    @State private var keepsListOpenForSearch = false
    @State private var capturedWaveMotion = MinimalIconMotion()

    private func openList() {
        hoverDismissTask?.cancel()
        guard !popoverState.isPresented else { return }
        capturedWaveMotion = waveController?.currentMotion(at: waveSlot) ?? motion
        popoverState.isPresented = true
    }

    private func scheduleHoverDismissal() {
        guard hoverBehavior == RecentAppHoverBehavior.programList.rawValue, !keepsListOpenForSearch else { return }
        hoverDismissTask?.cancel()
        let task = DispatchWorkItem { popoverState.isPresented = false }
        hoverDismissTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: task)
    }

    var body: some View {
        let slotWidth = (waveController != nil && waveSlot != nil
            ? MinimalTaskbarSizing.iconSlotWidth
            : (embedsIcon ? 32 : 30)) * sizeScale
        let slotHeight = SettingsStore.layoutReferenceTaskbarHeight * sizeScale
        let activeMotion = waveController != nil ? capturedWaveMotion : motion
        let shownSize = 27 * sizeScale * activeMotion.scale
        let lift = visualLift + activeMotion.lift
        let nameHintEnabled = !blurredByFavorites && !popoverState.isPresented
            && hoverBehavior != RecentAppHoverBehavior.programList.rawValue
        let resolvedAnchorOffset = embedsIcon
            ? CGSize(width: activeMotion.horizontalOffset, height: lift)
            : (popoverState.anchorSize == .zero ? CGSize(width: 0, height: visualLift) : popoverState.anchorOffset)
        let resolvedAnchorSize = embedsIcon
            ? CGSize(width: shownSize, height: shownSize)
            : (popoverState.anchorSize == .zero ? CGSize(width: 27 * sizeScale, height: 27 * sizeScale) : popoverState.anchorSize)
        return Group {
            if embedsIcon {
                Button {
                    if popoverState.isPresented && keepsListOpenForSearch {
                        popoverState.isPresented = false
                    } else {
                        openList()
                        keepsListOpenForSearch = true
                        popoverState.searchFocusRequest = UUID()
                    }
                } label: {
                    let iconContent = ApplicationsGridIcon(highlighted: (extendsHitToBottom ? showsInlineNameHint : isButtonHovered)
                        || popoverState.isPresented)
                        .equatable()
                        .frame(width: FavoriteMagnificationLayout.iconSize * sizeScale,
                               height: FavoriteMagnificationLayout.iconSize * sizeScale)
                        .blur(radius: blurredByFavorites ? 7 * sizeScale : 0)
                        .opacity(blurredByFavorites ? 0.38 : 1)
                        .animation(.easeOut(duration: 0.14), value: blurredByFavorites)
                    Group {
                        if waveController != nil && waveSlot != nil {
                            Color.black.opacity(0.001)
                                .frame(width: slotWidth, height: slotHeight)
                        } else {
                            iconContent
                                .minimalIconHint("应用程序", shown: showsInlineNameHint && nameHintEnabled)
                                .scaleEffect(motion.scale)
                                .offset(x: motion.horizontalOffset, y: -lift)
                                .frame(width: extendsHitToBottom ? slotWidth : nil, height: extendsHitToBottom ? slotHeight : nil)
                        }
                    }
                    .background(Color.black.opacity(extendsHitToBottom ? 0.001 : 0))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered in
                    isButtonHovered = hovered && !blurredByFavorites
                    if isButtonHovered {
                        hoverDismissTask?.cancel()
                        if hoverBehavior == RecentAppHoverBehavior.programList.rawValue { openList() }
                    } else {
                        scheduleHoverDismissal()
                    }
                }
                .frame(width: slotWidth, height: slotHeight)
                .floatingBubbleContextMenu(
                    actions: contextMenuActions(),
                    anchorMetrics: {
                        let m = waveController?.currentMotion(at: waveSlot) ?? motion
                        let s = FavoriteMagnificationLayout.iconSize * sizeScale * m.scale
                        return (CGSize(width: m.horizontalOffset, height: visualLift + m.lift), CGSize(width: s, height: s))
                    },
                    onVisibilityChange: { visible in
                        if visible { popoverState.isPresented = false }
                        onContextMenuVisibilityChanged(visible)
                    }
                )
                .background {
                    if !extendsHitToBottom {
                        MinimalNameHintAnchor(title: "应用程序", enabled: nameHintEnabled,
                            presented: isButtonHovered, topOffset: (slotHeight - shownSize) / 2 - lift,
                            horizontalOffset: motion.horizontalOffset)
                    }
                }
                .accessibilityLabel("应用程序；点击展开列表")
            } else {
                Color.clear
                    .frame(width: slotWidth, height: slotHeight)
                    .allowsHitTesting(false)
                    .onChange(of: popoverState.clickRequest) { _ in
                        if popoverState.isPresented && keepsListOpenForSearch {
                            popoverState.isPresented = false
                        } else {
                            openList()
                            keepsListOpenForSearch = true
                            popoverState.searchFocusRequest = UUID()
                        }
                    }
                    .onChange(of: popoverState.externalHovered) { hovered in
                        if hovered {
                            hoverDismissTask?.cancel()
                            if hoverBehavior == RecentAppHoverBehavior.programList.rawValue { openList() }
                        } else {
                            scheduleHoverDismissal()
                        }
                    }
            }
        }
        .floatingBubbleWindow(
            isPresented: $popoverState.isPresented,
            anchorOffset: resolvedAnchorOffset,
            anchorSize: resolvedAnchorSize,
            locksPositionWhileVisible: true,
            staticRootWhilePresented: true,
            estimatedContentSize: CGSize(width: 339, height: 535)
        ) {
            RecentApplicationsPopoverContentView(
                settings: settings,
                popoverState: popoverState,
                onOpen: onOpen,
                onQuit: onQuit,
                onFavorite: onFavorite,
                onUnfavorite: onUnfavorite,
                onPointerHoverChanged: { hovered in
                    if hovered { hoverDismissTask?.cancel() }
                    else { scheduleHoverDismissal() }
                }
            )
        }
        .onAppear {
            InstalledApplicationCatalog.prewarmIfNeeded()
        }
        .onChange(of: hoverBehavior) { _ in
            hoverDismissTask?.cancel()
            popoverState.isPresented = false
            isButtonHovered = false
        }
        .onDisappear {
            hoverDismissTask?.cancel()
            popoverState.isPresented = false
        }
        .onChange(of: popoverState.isPresented) { isShowing in
            onPopoverVisibilityChanged(isShowing)
            if !isShowing {
                popoverState.searchFocusRequest = nil
                keepsListOpenForSearch = false
            }
        }
    }
}

private struct RecentApplicationsPopoverContentView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var popoverState: RecentAppPopoverState
    let onOpen: (FavoriteApp) -> Void
    let onQuit: (FavoriteApp) -> Void
    let onFavorite: (FavoriteApp) -> Bool
    let onUnfavorite: (FavoriteApp) -> Void
    let onPointerHoverChanged: (Bool) -> Void

    @State private var selectedID: String?
    @State private var searchQuery = ""
    @State private var hoverCoordinator = FloatingListHoverCoordinator()
    @State private var draggedPinID: String?
    @State private var catalogSnapshot: InstalledApplicationCatalog.Snapshot? = InstalledApplicationCatalog.cachedSnapshotIfValid()
        ?? InstalledApplicationCatalog.latestCachedSnapshot()
    @State private var newAppAckRevision = 0

    private static let applicationsFolder = URL(fileURLWithPath: "/Applications", isDirectory: true)
    private static let applicationsFolderIcon = NSWorkspace.shared.icon(forFile: applicationsFolder.path)

    private var normalizedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let query = normalizedQuery
        let favoriteIDs = Set(settings.favoriteApps.map(\.id))
        let pinnedApps = settings.appGroupPins
        let pinnedIDs = Set(pinnedApps.map(\.id))
        let runningIDs = popoverState.runningApplicationIDs
        let excludedIDs = favoriteIDs.union(pinnedIDs)
        let knownRecentIDs = Set(settings.recentApps.map(\.id))
        _ = newAppAckRevision

        let newApps: [FavoriteApp] = (catalogSnapshot?.newlyInstalled ?? []).compactMap { entry in
            let id = entry.app.id
            guard !excludedIDs.contains(id), !runningIDs.contains(id), !knownRecentIDs.contains(id) else { return nil }
            guard NewlyInstalledAppStore.isEligible(id, addedDate: entry.addedDate) else { return nil }
            return entry.app
        }
        let newIDs = Set(newApps.map(\.id))
        let recentUnpinned: [FavoriteApp] = query.isEmpty ? (
            newApps + RecentAppDisplayPolicy.visible(
                from: settings.recentAppsByClosingTime,
                excluding: { excludedIDs.contains($0.id) || newIDs.contains($0.id) }
            )
        ) : []

        let matching: [FavoriteApp] = query.isEmpty ? [] : {
            guard let snapshot = catalogSnapshot else { return [] }
            let stems = snapshot.bundleStemsByID
            return snapshot.applications.filter { app in
                app.applicationName.localizedStandardContains(query)
                    || (stems[app.id]?.localizedStandardContains(query) ?? false)
            }
        }()

        let rowCount = query.isEmpty ? (pinnedApps.count + recentUnpinned.count) : matching.count

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    ApplicationSearchInput(query: $searchQuery, focusRequest: popoverState.searchFocusRequest,
                        move: { step in
                            guard !matching.isEmpty else { return }
                            let index = matching.firstIndex { $0.id == selectedID } ?? -1
                            selectedID = matching[min(matching.count - 1, max(0, index + step))].id
                        }, submit: {
                            guard let app = matching.first(where: { $0.id == selectedID }) ?? matching.first else { return }
                            popoverState.isPresented = false
                            onOpen(app)
                        }, dismiss: { popoverState.isPresented = false })
                    if !searchQuery.isEmpty {
                        Button { searchQuery = ""; popoverState.searchFocusRequest = UUID() } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.buttonStyle(.plain).accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 9).frame(height: 32)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                .onChange(of: searchQuery) { _ in selectedID = nil }
                Button {
                    popoverState.isPresented = false
                    NSWorkspace.shared.open(Self.applicationsFolder)
                } label: {
                    Image(nsImage: Self.applicationsFolderIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 21, height: 21)
                        .frame(width: 32, height: 32)
                        .floatingBubbleControlWell(cornerRadius: 8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .dockMenuFocusAppearance()
                .help("在 Finder 中打开应用程序文件夹")
                .accessibilityLabel("打开应用程序文件夹")
            }
            DockNativeMenuSeparator(horizontalInset: 0, totalHeight: 13)
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if query.isEmpty {
                        appSection(
                            "置顶",
                            applications: pinnedApps,
                            empty: "暂无置顶 App",
                            showsPin: true,
                            canRemoveRecentRecord: false,
                            runningIDs: runningIDs,
                            pinnedIDs: pinnedIDs,
                            favoriteIDs: favoriteIDs,
                            newIDs: newIDs
                        )
                        DockNativeMenuSeparator(horizontalInset: 0, totalHeight: 7)
                        appSection(
                            "最近打开",
                            applications: recentUnpinned,
                            empty: "暂无最近打开的 App",
                            showsPin: false,
                            canRemoveRecentRecord: true,
                            runningIDs: runningIDs,
                            pinnedIDs: pinnedIDs,
                            favoriteIDs: favoriteIDs,
                            newIDs: newIDs
                        )
                    } else {
                        appSection(
                            "所有 App · 搜索结果",
                            applications: matching,
                            empty: catalogSnapshot == nil ? "正在读取 App…" : "没有匹配的 App",
                            showsPin: false,
                            canRemoveRecentRecord: false,
                            runningIDs: runningIDs,
                            pinnedIDs: pinnedIDs,
                            favoriteIDs: favoriteIDs,
                            newIDs: newIDs
                        )
                    }
                }
                .padding(.trailing, 14)
                .background(alignment: .topLeading) {
                    ScrollViewBottomFadeAttachment(
                        itemCount: rowCount,
                        isEnabled: rowCount > 0,
                        fadeHeight: 52
                    )
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                }
            }
            .frame(height: 458)
            .onChange(of: selectedID) { id in
                if let id { proxy.scrollTo(id) }
            }
            }
        }
        .frame(width: 315)
        .padding(12)
        .background {
            TaskbarPointerHoverTracker(onHover: onPointerHoverChanged)
        }
        .task {
            let existingPinsAndRecents = settings.appGroupPins + settings.recentAppsByClosingTime
            FavoriteApplicationIcon.prewarmThumbnails(for: existingPinsAndRecents, size: 30)
            if InstalledApplicationCatalog.cachedSnapshotIfValid() == nil {
                let fresh = await Task.detached(priority: .userInitiated) {
                    InstalledApplicationCatalog.loadSnapshot()
                }.value
                guard !Task.isCancelled else { return }
                catalogSnapshot = fresh
            }
        }
    }

    @ViewBuilder
    private func appSection(
        _ title: String,
        applications: [FavoriteApp],
        empty: String,
        showsPin: Bool,
        canRemoveRecentRecord: Bool,
        runningIDs: Set<String>,
        pinnedIDs: Set<String>,
        favoriteIDs: Set<String>,
        newIDs: Set<String>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                if showsPin {
                    Image(nsImage: RecentAppActionIcons.pinFilledHeader)
                        .help("点击 App 旁的图钉，将它移到置顶区")
                        .accessibilityLabel("点击 App 旁的图钉可置顶")
                }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 5)
            if applications.isEmpty {
                Text(empty)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 5)
                    .padding(.vertical, 4)
            } else {
                LazyVStack(alignment: .leading, spacing: 1.5) {
                    ForEach(applications) { application in
                        let row = RecentApplicationListRowView(
                            application: application,
                            running: runningIDs.contains(application.id),
                            pinned: pinnedIDs.contains(application.id),
                            favorited: favoriteIDs.contains(application.id),
                            isNew: canRemoveRecentRecord && newIDs.contains(application.id),
                            canRemoveRecentRecord: canRemoveRecentRecord,
                            hoverCoordinator: hoverCoordinator,
                            onSelect: {
                                popoverState.isPresented = false
                                if canRemoveRecentRecord && newIDs.contains(application.id) {
                                    NewlyInstalledAppStore.recordOpen(application.id)
                                    newAppAckRevision += 1
                                }
                                onOpen(application)
                            },
                            onToggleFavorite: {
                                if favoriteIDs.contains(application.id) {
                                    onUnfavorite(application)
                                } else {
                                    _ = onFavorite(application)
                                }
                            },
                            onTogglePin: {
                                settings.toggleAppGroupPin(application)
                            },
                            onQuit: {
                                onQuit(application)
                            },
                            onRemoveRecent: {
                                guard !popoverState.runningApplicationIDs.contains(application.id) else { return }
                                if canRemoveRecentRecord && newIDs.contains(application.id) {
                                    NewlyInstalledAppStore.dismiss(application.id)
                                    newAppAckRevision += 1
                                }
                                settings.removeRecentApp(id: application.id)
                            }
                        )
                        .equatable()
                        .background {
                            if application.id == selectedID {
                                RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.26))
                            }
                        }
                        .id(application.id)

                        if showsPin {
                            row
                                .onDrag {
                                    draggedPinID = application.id
                                    return NSItemProvider(object: application.id as NSString)
                                }
                                .onDrop(of: [.plainText], isTargeted: nil) { _ in
                                    guard let draggedPinID else { return false }
                                    self.draggedPinID = nil
                                    settings.moveAppGroupPin(draggedPinID, to: application.id)
                                    return true
                                }
                        } else {
                            row
                        }
                    }
                }
            }
        }
    }
}

private enum RecentAppActionIcons {
    static let pinFilled15 = makePushpin(filled: true, size: 15)
    static let pinOutlined15 = makePushpin(filled: false, size: 15)
    static let pinFilledHeader = makePushpin(filled: true, size: 11.5)
    static let listRemove = makeListRemove(size: 15.5)

    private static func makePushpin(filled: Bool, size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let s = min(rect.width, rect.height) / 24.0
            ctx.saveGState()
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: .pi / 4)
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * s, y: y * s)
            }
            let body = CGMutablePath()
            body.move(to: pt(-4.2, -9.0))
            body.addLine(to: pt(4.2, -9.0))
            body.addQuadCurve(to: pt(5.0, -8.0), control: pt(5.0, -9.0))
            body.addLine(to: pt(5.0, -7.0))
            body.addQuadCurve(to: pt(3.0, -6.2), control: pt(5.0, -6.2))
            body.addLine(to: pt(2.8, -0.6))
            body.addCurve(to: pt(6.4, 3.2), control1: pt(4.6, 0.4), control2: pt(6.4, 1.8))
            body.addQuadCurve(to: pt(5.4, 4.2), control: pt(6.4, 4.2))
            body.addLine(to: pt(-5.4, 4.2))
            body.addQuadCurve(to: pt(-6.4, 3.2), control: pt(-6.4, 4.2))
            body.addCurve(to: pt(-2.8, -0.6), control1: pt(-6.4, 1.8), control2: pt(-4.6, 0.4))
            body.addLine(to: pt(-3.0, -6.2))
            body.addQuadCurve(to: pt(-5.0, -7.0), control: pt(-5.0, -6.2))
            body.addLine(to: pt(-5.0, -8.0))
            body.addQuadCurve(to: pt(-4.2, -9.0), control: pt(-5.0, -9.0))
            body.closeSubpath()

            ctx.setFillColor(NSColor.black.cgColor)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            if filled {
                ctx.addPath(body)
                ctx.fillPath()
                ctx.setLineWidth(2.1 * s)
            } else {
                ctx.setLineWidth(1.75 * s)
                ctx.addPath(body)
                ctx.strokePath()
            }
            ctx.move(to: pt(0, 4.2))
            ctx.addLine(to: pt(0, 10.0))
            ctx.strokePath()
            ctx.restoreGState()
            return true
        }
        img.isTemplate = true
        return img
    }

    private static func makeListRemove(size: CGFloat) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let s = min(rect.width, rect.height) / 24.0
            let ox = rect.midX - 12.0 * s
            let oy = rect.midY - 12.0 * s
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: ox + x * s, y: oy + y * s)
            }
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(1.85 * s)
            ctx.setLineCap(.round)
            ctx.move(to: pt(3.2, 5.8)); ctx.addLine(to: pt(19.2, 5.8))
            ctx.move(to: pt(3.2, 11.4)); ctx.addLine(to: pt(11.4, 11.4))
            ctx.move(to: pt(3.2, 17.0)); ctx.addLine(to: pt(9.4, 17.0))
            ctx.move(to: pt(13.6, 12.2)); ctx.addLine(to: pt(20.6, 19.2))
            ctx.move(to: pt(20.6, 12.2)); ctx.addLine(to: pt(13.6, 19.2))
            ctx.strokePath()
            ctx.restoreGState()
            return true
        }
        img.isTemplate = true
        return img
    }
}

private struct RecentApplicationListRowView: View, Equatable {
    let application: FavoriteApp
    let running: Bool
    let pinned: Bool
    let favorited: Bool
    let isNew: Bool
    let canRemoveRecentRecord: Bool
    let hoverCoordinator: FloatingListHoverCoordinator
    let onSelect: () -> Void
    let onToggleFavorite: () -> Void
    let onTogglePin: () -> Void
    let onQuit: () -> Void
    let onRemoveRecent: () -> Void

    @State private var highlighted = false
    @Environment(\.colorScheme) private var colorScheme

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.application == rhs.application
            && lhs.running == rhs.running
            && lhs.pinned == rhs.pinned
            && lhs.favorited == rhs.favorited
            && lhs.isNew == rhs.isNew
            && lhs.canRemoveRecentRecord == rhs.canRemoveRecentRecord
    }

    private var actionIconGray: Color {
        if colorScheme == .light {
            let level: CGFloat = highlighted ? 108.0 / 255.0 : 136.0 / 255.0
            return Color(nsColor: NSColor(srgbRed: level, green: level, blue: level, alpha: 1))
        } else {
            return Color(white: highlighted ? 0.80 : 0.66)
        }
    }

    private var hoverBackgroundFill: Color {
        colorScheme == .light
            ? Color.black.opacity(0.11)
            : Color.white.opacity(0.16)
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                clearHover()
                onSelect()
            } label: {
                HStack(spacing: 7) {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(Color.secondary)
                            .frame(width: 4, height: 4)
                            .opacity(running ? 1 : 0)
                            .accessibilityHidden(true)
                        FavoriteApplicationIcon(favorite: application, size: 30, useThumbnail: true)
                            .equatable()
                    }
                    HStack(spacing: 5) {
                        Text(application.applicationName)
                            .font(.system(size: 14))
                            .lineLimit(1)
                        if isNew {
                            Text("新")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(Color(nsColor: .systemRed))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule().fill(Color(nsColor: .systemRed).opacity(0.14))
                                )
                                .fixedSize()
                        }
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("打开 \(application.applicationName)")
            .accessibilityValue(running ? "正在运行" : "未运行")
            .dockMenuFocusAppearance()

            if highlighted || pinned {
                HStack(spacing: 3) {
                    if highlighted {
                        rowAction(
                            symbol: favorited ? "star.fill" : "star",
                            label: favorited
                                ? "从任务栏收藏移除 \(application.applicationName)"
                                : "加入任务栏收藏 \(application.applicationName)",
                            action: onToggleFavorite
                        )
                    }
                    pinActionButton
                    if highlighted {
                        if running {
                            rowAction(
                                symbol: "xmark.circle.fill",
                                label: "退出 \(application.applicationName)",
                                action: onQuit
                            )
                        } else if canRemoveRecentRecord {
                            removeRecentActionButton
                        }
                    }
                }
                .foregroundStyle(actionIconGray)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(hoverBackgroundFill)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered in
            if isHovered {
                if !highlighted {
                    highlighted = true
                }
                hoverCoordinator.setHovered(true, id: application.id) {
                    highlighted = false
                }
            } else {
                if highlighted {
                    highlighted = false
                }
                hoverCoordinator.setHovered(false, id: application.id) {}
            }
        }
        .onDisappear {
            if highlighted {
                highlighted = false
                hoverCoordinator.setHovered(false, id: application.id) {}
            }
        }
    }

    private func clearHover() {
        if highlighted {
            highlighted = false
        }
        hoverCoordinator.setHovered(false, id: application.id) {}
    }

    private var pinActionButton: some View {
        let label = pinned
            ? "取消置顶 \(application.applicationName)"
            : "在应用程序列表中置顶 \(application.applicationName)"
        return Button(action: onTogglePin) {
            Image(nsImage: pinned ? RecentAppActionIcons.pinFilled15 : RecentAppActionIcons.pinOutlined15)
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .dockMenuFocusAppearance()
    }

    private var removeRecentActionButton: some View {
        let label = "从列表中移除 \(application.applicationName)"
        return Button {
            clearHover()
            onRemoveRecent()
        } label: {
            Image(nsImage: RecentAppActionIcons.listRemove)
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .dockMenuFocusAppearance()
    }

    private func rowAction(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13.5, weight: .medium))
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .dockMenuFocusAppearance()
    }
}

private struct MinimalIconRowTracker: NSViewRepresentable {
    let slotCenters: [CGFloat?]
    let hitRanges: [Range<CGFloat>?]
    let taskRanges: [String: Range<CGFloat>]
    let taskOrigin: CGFloat
    let virtualSlots: Set<Int>
    let virtualExitWidth: CGFloat
    let virtualExitFalloff: CGFloat
    let virtualEnterWidth: CGFloat
    let virtualEnterFalloff: CGFloat
    let baseHeight: CGFloat
    let waveController: MinimalWaveTransformController
    let tracksPosition: Bool
    let isFrozen: Bool
    let followsDrag: Bool
    let onFrame: (MinimalIconWaveFrame) -> Void

    func makeNSView(context: Context) -> Row { Row() }

    func updateNSView(_ view: Row, context: Context) {
        view.baseHeight = baseHeight
        view.waveController = waveController
        view.virtualExitWidth = virtualExitWidth
        view.virtualExitFalloff = virtualExitFalloff
        view.virtualEnterWidth = virtualEnterWidth
        view.virtualEnterFalloff = virtualEnterFalloff
        view.taskRanges = taskRanges
        view.taskOrigin = taskOrigin
        view.setFrameCallback(isFrozen ? nil : onFrame)
        view.updateSlots(centers: slotCenters, hitRanges: hitRanges,
            virtualSlots: virtualSlots, tracksPosition: tracksPosition)
        view.setFollowsDrag(followsDrag)
    }

    static func dismantleNSView(_ view: Row, coordinator: ()) { view.stopClock() }

    final class Row: NSView {
        var baseHeight: CGFloat = 44
        var virtualExitWidth: CGFloat = 40
        var virtualExitFalloff: CGFloat = 2.0
        var virtualEnterWidth: CGFloat = 0
        var virtualEnterFalloff: CGFloat = 2.0
        private var enteredVirtualFromRealIcon = false
        weak var waveController: MinimalWaveTransformController?
        private var onFrame: ((MinimalIconWaveFrame) -> Void)?
        private var needsFrameDelivery = false
        private var immediateUpdateScheduled = false

        func setFrameCallback(_ callback: ((MinimalIconWaveFrame) -> Void)?) {
            let resumes = onFrame == nil && callback != nil
            onFrame = callback
            if callback == nil {
                taskDwell = TaskHoverDwell()
                stopClock()
            } else if resumes {
                needsFrameDelivery = true
                startClock()
            }
        }
        private var slotCenters: [CGFloat?] = []
        private var hitRanges: [Range<CGFloat>?] = []
        private var virtualSlots: Set<Int> = []
        private var tracksPosition = false
        private var followsDrag = false
        private var hover: MinimalIconHover?
        private var frameState = MinimalIconWaveFrame()
        private var transitionStartedAt: TimeInterval = 0
        private var startProgress: CGFloat = 0
        private var transitionID: Int = 0
        private var lastPointerChangeAt: TimeInterval = 0
        private var waveDisplayLink: AnyObject?
        private var fallbackTimer: Timer?
        private var settledHoverTimer: Timer?
        var taskRanges: [String: Range<CGFloat>] = [:]
        var taskOrigin: CGFloat = 0
        private var taskDwell = TaskHoverDwell()
        private var suppressedByDwell = false
        private var returningAfterDwell = false
        private var tracking: NSTrackingArea?
        private weak var observedClipView: NSClipView?
        private var needsFrameReset = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            guard tracking == nil else { return }
            let area = NSTrackingArea(rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                owner: self)
            addTrackingArea(area)
            tracking = area
            startClock()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if window == nil {
                stopClock()
                needsFrameReset = true
            }
            observedClipView = window == nil ? nil : enclosingScrollView?.contentView
            if let clip = observedClipView {
                clip.postsBoundsChangedNotifications = true
                center.addObserver(self, selector: #selector(geometryChanged),
                    name: NSView.boundsDidChangeNotification, object: clip)
            }
            if let window {
                center.addObserver(self, selector: #selector(geometryChanged),
                    name: NSWindow.didMoveNotification, object: window)
                center.addObserver(self, selector: #selector(geometryChanged),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            startClock()
        }

        func updateSlots(centers: [CGFloat?], hitRanges: [Range<CGFloat>?],
                         virtualSlots: Set<Int>, tracksPosition: Bool) {
            guard slotCenters != centers || self.hitRanges != hitRanges
                    || self.virtualSlots != virtualSlots
                    || self.tracksPosition != tracksPosition else { return }
            needsFrameReset = needsFrameReset || slotCenters != centers || self.tracksPosition != tracksPosition
            slotCenters = centers
            self.hitRanges = hitRanges
            self.virtualSlots = virtualSlots
            self.tracksPosition = tracksPosition
            startClock()
        }

        func setFollowsDrag(_ followsDrag: Bool) {
            guard self.followsDrag != followsDrag else { return }
            self.followsDrag = followsDrag
            startClock()
        }

        private func scheduleImmediateTick() {
            guard onFrame != nil else { return }
            startClock()
            guard !immediateUpdateScheduled else { return }
            immediateUpdateScheduled = true
            let interval = FavoriteMagnificationTiming.pointerThrottleInterval(
                screenMaxFPS: window?.screen?.maximumFramesPerSecond)
            DispatchQueue.main.asyncAfter(deadline: .now() + interval) { [weak self] in
                guard let self else { return }
                self.immediateUpdateScheduled = false
                guard self.onFrame != nil else { return }
                self.tick(at: CACurrentMediaTime())
            }
        }

        override func mouseEntered(with event: NSEvent) { scheduleImmediateTick() }
        override func mouseMoved(with event: NSEvent) { scheduleImmediateTick() }
        override func mouseExited(with event: NSEvent) {
            guard onFrame != nil else { return }
            tick(at: CACurrentMediaTime())
            startClock()
        }

        @objc private func geometryChanged(_ notification: Notification) { startClock() }

        private func distanceFromNearestRealIconEdge(slot: Int, pointX: CGFloat) -> CGFloat {
            // Find the nearest non-virtual slot in the same continuous run.
            var first = slot
            while first > 0, slotCenters[first - 1] != nil { first -= 1 }
            var last = slot
            while last + 1 < slotCenters.count, slotCenters[last + 1] != nil { last += 1 }
            var minDist = CGFloat.greatestFiniteMagnitude
            for idx in first...last where !virtualSlots.contains(idx) {
                if let range = hitRanges[idx] {
                    if pointX < range.lowerBound {
                        minDist = min(minDist, range.lowerBound - pointX)
                    } else if pointX > range.upperBound {
                        minDist = min(minDist, pointX - range.upperBound)
                    } else {
                        return 0
                    }
                }
            }
            return minDist
        }

        private func sampleHover() -> MinimalIconHover? {
            suppressedByDwell = false
            var taskID: String?
            defer { if taskID == nil { taskDwell = TaskHoverDwell() } }
            guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor else {
                enteredVirtualFromRealIcon = false
                return nil
            }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard bounds.intersection(visibleRect).contains(point) else {
                enteredVirtualFromRealIcon = false
                return nil
            }
            let inBaseBar = point.y >= 0 && point.y <= baseHeight
            let overMagnified = waveController?.containsMagnifiedIcon(at: point) == true
            guard inBaseBar || overMagnified else {
                enteredVirtualFromRealIcon = false
                return nil
            }
            // Use the resting hit ranges so the return animation cannot restart its own timer.
            if tracksPosition, inBaseBar, !followsDrag {
                let x = point.x - taskOrigin
                taskID = taskRanges.first { $0.value.contains(x) }?.key
                if taskDwell.suppressesWave(over: taskID, now: CACurrentMediaTime()) {
                    suppressedByDwell = true
                    enteredVirtualFromRealIcon = false
                    return nil
                }
            }
            if let slot = hitRanges.firstIndex(where: { $0?.contains(point.x) == true }),
               let center = slotCenters[slot] {
                if !virtualSlots.contains(slot) {
                    enteredVirtualFromRealIcon = true
                    return MinimalIconHover(slot: slot, pointerX: tracksPosition ? point.x : center,
                        virtualFalloff: virtualExitFalloff)
                }
                let candidate = MinimalIconHover(slot: slot, pointerX: tracksPosition ? point.x : center)
                let dist = distanceFromNearestRealIconEdge(slot: slot, pointX: point.x)
                if enteredVirtualFromRealIcon && sameRun(hover, candidate) {
                    // 图标 → 任务项
                    guard virtualExitWidth >= 0.5, dist <= virtualExitWidth else {
                        enteredVirtualFromRealIcon = false
                        return nil
                    }
                    return MinimalIconHover(slot: slot, pointerX: tracksPosition ? point.x : center,
                        virtualFalloff: virtualExitFalloff)
                } else {
                    // 任务项 → 图标
                    enteredVirtualFromRealIcon = false
                    guard virtualEnterWidth >= 0.5, dist <= virtualEnterWidth else { return nil }
                    return MinimalIconHover(slot: slot, pointerX: tracksPosition ? point.x : center,
                        virtualFalloff: virtualEnterFalloff)
                }
            }
            if overMagnified {
                var bestSlot: Int?
                var bestDist = CGFloat.greatestFiniteMagnitude
                for (index, center) in slotCenters.enumerated() where !virtualSlots.contains(index) {
                    guard let center else { continue }
                    let dist = abs(point.x - center)
                    if dist < bestDist {
                        bestDist = dist
                        bestSlot = index
                    }
                }
                if let slot = bestSlot, let center = slotCenters[slot] {
                    enteredVirtualFromRealIcon = true
                    return MinimalIconHover(slot: slot, pointerX: tracksPosition ? point.x : center,
                        virtualFalloff: virtualExitFalloff)
                }
            }
            enteredVirtualFromRealIcon = false
            return nil
        }

        private func sameRun(_ lhs: MinimalIconHover?, _ rhs: MinimalIconHover) -> Bool {
            guard let lhs, slotCenters.indices.contains(lhs.slot), slotCenters.indices.contains(rhs.slot) else {
                return false
            }
            return slotCenters[min(lhs.slot, rhs.slot)...max(lhs.slot, rhs.slot)].allSatisfy { $0 != nil }
        }

        private func startClock() {
            guard onFrame != nil, window?.isVisible == true, waveDisplayLink == nil, fallbackTimer == nil else { return }
            settledHoverTimer?.invalidate()
            settledHoverTimer = nil
            if #available(macOS 14, *) {
                let link = displayLink(target: self, selector: #selector(displayTick(_:)))
                let fps = Float(max(1, window?.screen?.maximumFramesPerSecond ?? 60))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, fps), maximum: fps, preferred: fps)
                link.add(to: .main, forMode: .common)
                waveDisplayLink = link
            } else {
                let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick(at: CACurrentMediaTime()) }
                }
                fallbackTimer = timer
                RunLoop.main.add(timer, forMode: .common)
            }
        }

        func stopClock() {
            if #available(macOS 14, *) { (waveDisplayLink as? CADisplayLink)?.invalidate() }
            waveDisplayLink = nil
            fallbackTimer?.invalidate()
            fallbackTimer = nil
            settledHoverTimer?.invalidate()
            settledHoverTimer = nil
        }

        private func watchSettledHover() {
            stopClock()
            guard hover != nil else { return }
            // A missed AppKit exit event must not leave the last enlarged frame on screen.
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkSettledHover() }
            }
            settledHoverTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        private func checkSettledHover() {
            guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor else {
                stopClock()
                hover = nil
                send(MinimalIconWaveFrame())
                return
            }
            if sampleHover() != hover { startClock() }
        }

        @available(macOS 14, *)
        @objc private func displayTick(_ link: CADisplayLink) {
            tick(at: link.targetTimestamp)
        }

        private func tick(at time: TimeInterval) {
            guard onFrame != nil else {
                stopClock()
                return
            }
            // Mouse events only wake the clock. Read one live position per frame,
            // so queued events cannot pull the wave backwards.
            let newHover = sampleHover()
            if !tracksPosition {
                if frameState.progress > 0 {
                    if hover != nil {
                        startProgress = frameState.progress
                        transitionStartedAt = time
                        transitionID &+= 1
                        hover = nil
                    }
                    let eased = FavoriteMagnificationTiming.progress(elapsed: time - transitionStartedAt, exiting: true)
                    let progress = startProgress * (1 - eased)
                    let pointer = progress > 0 ? frameState.pointer : nil
                    send(MinimalIconWaveFrame(hover: nil, pointer: pointer, progress: progress,
                        eased: eased, transitionID: transitionID))
                    if eased >= 1 {
                        needsFrameReset = false
                        watchSettledHover()
                    }
                    return
                }
                hover = newHover
                needsFrameReset = false
                send(MinimalIconWaveFrame(hover: newHover, eased: 1, transitionID: transitionID))
                watchSettledHover()
                return
            }

            if newHover != hover {
                lastPointerChangeAt = time
            }

            var pointer = frameState.pointer
            if needsFrameReset || newHover.map({ !sameRun(pointer, $0) }) == true {
                pointer = newHover
                startProgress = 0
                transitionStartedAt = time
                transitionID &+= 1
                needsFrameReset = false
            } else if (hover == nil) != (newHover == nil) {
                startProgress = frameState.progress
                transitionStartedAt = time
                transitionID &+= 1
            }
            if hover != nil && newHover == nil { returningAfterDwell = suppressedByDwell }
            if newHover != nil { returningAfterDwell = false }
            hover = newHover
            let exiting = hover == nil
            let target: CGFloat = exiting ? 0 : 1
            let eased = FavoriteMagnificationTiming.progress(elapsed: time - transitionStartedAt, exiting: exiting, afterDwell: returningAfterDwell)
            let progress = startProgress + (target - startProgress) * eased
            if let hover { pointer = hover }
            else if progress == 0 { pointer = nil }

            send(MinimalIconWaveFrame(hover: hover, pointer: pointer, progress: progress,
                eased: eased, transitionID: transitionID))
            // Keep the display link active briefly while the pointer moves so
            // continuous mouse sweeps don't tear down and recreate CADisplayLink every frame.
            if !followsDrag, eased == 1, pointer == hover,
               (hover == nil || time - lastPointerChangeAt >= 0.25) {
                watchSettledHover()
            }
        }

        private func send(_ frame: MinimalIconWaveFrame) {
            guard frameState != frame || needsFrameDelivery else { return }
            needsFrameDelivery = false
            frameState = frame
            onFrame?(frame)
        }
    }
}

/// A separate, non-interactive hint can extend outside the scrolling icon row.
private struct MinimalNameHintAnchor: NSViewRepresentable {
    let title: String
    let enabled: Bool
    var presented: Bool? = nil
    var sizeScale: CGFloat = 1
    var topOffset: CGFloat = 0
    var horizontalOffset: CGFloat = 0

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.title = title
        view.enabled = enabled
        view.presentation = presented
        view.sizeScale = sizeScale
        view.topOffset = topOffset
        view.horizontalOffset = horizontalOffset
        if enabled && presented == true { view.showHint() }
        else if !enabled || presented == false { view.scheduleHideHint() }
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.hideHint() }

    final class Anchor: NSView {
        var title = ""
        var enabled = false
        var presentation: Bool?
        var sizeScale: CGFloat = 1
        var topOffset: CGFloat = 0
        var horizontalOffset: CGFloat = 0
        private var tracking: NSTrackingArea?
        private static weak var hintOwner: Anchor?
        private static let hint: NSPanel = {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            panel.animationBehavior = .none
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents = true
            panel.hasShadow = false
            panel.isReleasedWhenClosed = false
            panel.level = .popUpMenu
            panel.contentView = FloatingBubbleHintView(title: "", width: 28,
                fontSize: SmallBubbleMetrics.fontSize, arrowX: 14,
                contentOutset: SmallBubbleMetrics.shadowOutset)
            return panel
        }()

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if presentation != nil {
                if let tracking { removeTrackingArea(tracking) }
                tracking = nil
                return
            }
            guard tracking == nil else { return }
            let area = NSTrackingArea(rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(area)
            tracking = area
        }

        override func mouseEntered(with event: NSEvent) {
            if presentation == nil { showHint() }
        }

        func showHint() {
            guard enabled, let parent = window, parent.isVisible,
                  !visibleRect.isEmpty, let screen = parent.screen else { return }
            let target = parent.convertToScreen(convert(bounds, to: nil))
            let centerX = target.midX + horizontalOffset
            let fontSize = SmallBubbleMetrics.fontSize
            let width = SmallBubbleMetrics.width(for: title, sizeScale: sizeScale)
            let height = SmallBubbleMetrics.height
            let screenFrame = screen.visibleFrame
            let placement = SmallBubbleMetrics.placement(
                width: width,
                iconCenter: centerX,
                horizontalBounds: (screenFrame.minX + 8)...max(screenFrame.minX + 8, screenFrame.maxX - 8)
            )
            let pad = SmallBubbleMetrics.shadowOutset
            let frame = NSRect(x: placement.left, y: target.maxY + SmallBubbleMetrics.iconGap - topOffset,
                width: width, height: height).insetBy(dx: -pad, dy: -pad)
            let panel = Self.hint
            panel.appearance = parent.effectiveAppearance
            if let view = panel.contentView as? FloatingBubbleHintView {
                view.update(title: title, width: width, fontSize: fontSize, arrowX: placement.arrow)
            }
            if panel.frame != frame { panel.setFrame(frame, display: !panel.isVisible) }
            if panel.parent !== parent {
                panel.parent?.removeChildWindow(panel)
                parent.addChildWindow(panel, ordered: .above)
            }
            Self.hintOwner = self
            if !panel.isVisible { panel.orderFrontRegardless() }
        }

        override func mouseExited(with event: NSEvent) { if presentation == nil { hideHint() } }
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { hideHint() }
            super.viewWillMove(toWindow: newWindow)
        }

        func scheduleHideHint() {
            guard Self.hintOwner === self else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.enabled || self.presentation == false else { return }
                self.hideHint()
            }
        }

        func hideHint() {
            guard Self.hintOwner === self else { return }
            let panel = Self.hint
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            Self.hintOwner = nil
        }
    }
}

enum FavoriteShelfItem: Identifiable {
    case app(FavoriteApp)
    case separator(String)
    case trash(isFull: Bool)
    case applications
    case folder(FavoriteFolder)
    case insertionGap(String)

    var id: String {
        switch self {
        case .app(let app): return app.id
        case .separator(let key): return "utility:separator:\(key)"
        case .trash: return WindowModel.trashAppKey
        case .applications: return "utility:applications"
        case .folder(let folder): return "utility:folder:\(folder.id)"
        case .insertionGap(let id): return "drop-gap:\(id)"
        }
    }

    var name: String {
        switch self {
        case .app(let app): return app.applicationName
        case .separator: return ""
        case .trash: return "废纸篓"
        case .applications: return "应用程序"
        case .folder(let folder): return folder.name
        case .insertionGap: return ""
        }
    }

    var app: FavoriteApp? {
        if case .app(let app) = self { return app }
        return nil
    }

    var isRemovable: Bool {
        switch self {
        case .app, .folder: return true
        case .separator, .trash, .applications, .insertionGap: return false
        }
    }

    var trashIsFull: Bool? {
        if case .trash(let isFull) = self { return isFull }
        return nil
    }

    var isSeparator: Bool {
        if case .separator = self { return true }
        return false
    }

    private static let emptyLightTrashIcon = renderLightTrashIcon(isFull: false)
    private static let fullLightTrashIcon = renderLightTrashIcon(isFull: true)

    var lightTrashIcon: NSImage {
        if case .trash(let isFull) = self {
            return isFull ? Self.fullLightTrashIcon : Self.emptyLightTrashIcon
        }
        return icon(for: Date())
    }

    private static func renderLightTrashIcon(isFull: Bool) -> NSImage {
        let image = FavoriteShelfItem.trash(isFull: isFull).icon(for: Date())
        guard let appearance = NSAppearance(named: .aqua),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return image }
        appearance.performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            image.draw(in: NSRect(x: 0, y: 0, width: 128, height: 128))
            context.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
        }
        let output = NSImage(size: NSSize(width: 128, height: 128))
        output.addRepresentation(bitmap)
        return output
    }

    func icon(for date: Date) -> NSImage {
        switch self {
        case .app(let app): return FavoriteApplicationIcon.image(for: app, date: date)
        case .separator: return NSImage()
        case .trash(let isFull):
            return NSImage(named: NSImage.Name(isFull ? "NSTrashFull" : "NSTrashEmpty"))
                ?? NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
                ?? NSImage()
        case .applications: return ApplicationsGridIcon.idleNSImage
        case .folder(let folder): return FavoriteFolderIcon.image(for: folder)
        case .insertionGap: return NSImage()
        }
    }
}

private struct FavoriteDockView: View {
    let favorites: [FavoriteApp]
    let smsSlots: Int
    let smsTask: AnyView?
    private var smsIndex: Int? {
        guard smsSlots > 0 else { return nil }
        return items.firstIndex { $0.id == "drop-gap:sms:0" }
    }
    let transientAppIDs: Set<String>
    let folders: [FavoriteFolder]
    let voiceChatAppIDs: Set<String>
    let showsTrash: Bool
    var showsApplications: Bool = false
    var isApplicationsPopoverPresented: Bool = false
    @ObservedObject var folderPopoverState: FavoriteFolderPopoverState
    var suppressApplicationsHoverLabel: Bool = false
    let isTrashFull: Bool
    let indicatorStates: [String: DockIconIndicatorState]
    let badgeLabels: [String: String]
    let shortcutIndices: Set<Int>
    let hoverFeedbackEnabled: Bool
    let configuredPeakScale: CGFloat
    let reducesMotion: Bool
    let hitRegionWidth: CGFloat?
    let showsHoverLabel: Bool
    let sizeScale: CGFloat
    let visualLift: CGFloat
    let onOpen: (FavoriteApp) -> Void
    let onPerformWindowAction: (@escaping () -> Void) -> Void
    let onOpenTrash: () -> Void
    let onOpenFolder: (FavoriteFolder) -> Void
    let onRemove: (FavoriteApp) -> Void
    let onAppContextMenu: (FavoriteApp) -> [FavoriteShelfMenuAction]
    let onApplicationsContextMenu: () -> [FavoriteShelfMenuAction]
    let onTrashContextMenu: () -> [FavoriteShelfMenuAction]
    let onReorder: ([String]) -> Void
    let onRemoveFolder: (FavoriteFolder) -> Void
    let onReorderFolders: ([String]) -> Void
    let onDropURLs: ([URL], FavoriteShelfInsertion) -> Bool
    let onDragChanged: (Bool) -> Void
    let onHoverActivity: (Bool) -> Void
    var onResizeTaskbarHeight: (CGFloat) -> Void = { _ in }
    let onMagnificationChange: (Bool) -> Void
    var onMagnificationBoundsChange: (CGFloat, CGFloat) -> Void = { _, _ in }
    var onClickApplications: (CGSize, CGSize) -> Void = { _, _ in }
    var onDismissApplicationsPopover: () -> Void = {}
    var onFolderPopoverDismissed: () -> Void = {}
    var onHoverApplications: (Bool, CGSize, CGSize) -> Void = { _, _, _ in }
    var applicationsAnchorView: AnyView? = nil
    @State private var visualController = FavoriteDockVisualController()
    @State private var isApplicationsHovered = false
    @State private var draggedFavoriteID: String?
    @State private var dragStartIDs: [String]?
    @State private var dragTranslation: CGFloat = 0
    @State private var dragPointerX: CGFloat?
    @State private var dragStartLayoutOffset: CGFloat = 0
    @State private var hoverTargetID: String?
    @State private var isSettlingDrag = false
    @State private var isPointerInside = false
    @State private var externalInsertion: FavoriteShelfInsertion?
    @State private var calendarIconDate = Date()
    @AppStorage(DeveloperDebugSettings.virtualIconEnabledKey) private var virtualIconEnabled = true
    @AppStorage(DeveloperDebugSettings.virtualIconExitWidthKey) private var virtualIconExitWidth = 40.0
    @AppStorage(DeveloperDebugSettings.virtualIconExitFalloffKey) private var virtualIconExitFalloff = 2.0
    @AppStorage(DeveloperDebugSettings.virtualIconEnterWidthKey) private var virtualIconEnterWidth = 0.0
    @AppStorage(DeveloperDebugSettings.virtualIconEnterFalloffKey) private var virtualIconEnterFalloff = 2.0
    @AppStorage(DeveloperDebugSettings.focusIndicatorEffectKey) private var focusIndicatorEffectRaw = FocusIndicatorEffect.mutedBlue.rawValue
    @AppStorage(FavoriteMagnificationLayout.iconGapKey) private var developerIconGap = Double(FavoriteMagnificationLayout.defaultIconGap)

    private var itemStep: CGFloat { FavoriteMagnificationLayout.itemStep * sizeScale }
    private var buttonSize: CGFloat { itemStep }
    private var hoverSafetyWidth: CGFloat {
        FavoriteMagnificationLayout.sideClearance(for: sizeScale)
    }
    private var peakScale: CGFloat {
        FavoriteMagnificationLayout.configuredScale(configuredPeakScale,
            enabled: hoverFeedbackEnabled, reducesMotion: reducesMotion)
    }
    private var items: [FavoriteShelfItem] {
        let finderApps = favorites.filter { $0.bundleIdentifier == "com.apple.finder" }.map(FavoriteShelfItem.app)
        var movableApps = favorites.filter { $0.bundleIdentifier != "com.apple.finder" }.map(FavoriteShelfItem.app)
        var folderItems = folders.map(FavoriteShelfItem.folder)
        if let insertion = externalInsertion {
            let appInsertIndex = max(0, min(insertion.appIndex - finderApps.count, movableApps.count))
            movableApps.insert(contentsOf: (0..<insertion.appCount).map { .insertionGap("app:\($0)") },
                               at: appInsertIndex)
            folderItems.insert(contentsOf: (0..<insertion.folderCount).map { .insertionGap("folder:\($0)") },
                               at: min(insertion.folderIndex, folderItems.count))
        }
        if smsSlots > 0, let index = movableApps.firstIndex(where: { $0.id == SMSCodeStore.appID }) {
            movableApps.replaceSubrange(index...index, with: (0..<smsSlots).map { .insertionGap("sms:\($0)") })
        }
        let allApps = finderApps + movableApps
        let folderSection = folderItems + (showsApplications ? [.applications] : [])
        let hasBeforeTrash = !allApps.isEmpty || !folderSection.isEmpty
        return allApps
            + (!allApps.isEmpty && !folderSection.isEmpty ? [.separator("folders")] : [])
            + folderSection
            + (showsTrash && hasBeforeTrash ? [.separator("trash")] : [])
            + (showsTrash ? [.trash(isFull: isTrashFull)] : [])
    }

    private func shelfItemAnchorMetrics(for itemID: String) -> (offset: CGSize, size: CGSize) {
        let baseSize = FavoriteMagnificationLayout.iconSize * sizeScale
        guard let index = items.firstIndex(where: { $0.id == itemID }),
              let center = visualController.view?.iconCenter(for: itemID),
              let top = visualController.view?.iconTop(for: itemID) else {
            return (CGSize(width: 0, height: visualLift), CGSize(width: baseSize, height: baseSize))
        }
        let separatorsBefore = items.prefix(index).filter(\.isSeparator).count
        let restingCenterX = (CGFloat(index) + 0.5) * itemStep
            - CGFloat(separatorsBefore) * FavoriteMagnificationLayout.separatorCompression * sizeScale
        let shownSize = max(baseSize, (top.y - center.y) * 2)
        let slotHeight = SettingsStore.layoutReferenceTaskbarHeight * sizeScale
        return (
            CGSize(width: center.x - restingCenterX, height: center.y - slotHeight / 2),
            CGSize(width: shownSize, height: shownSize)
        )
    }

    private func applicationsAnchorMetrics() -> (offset: CGSize, size: CGSize) {
        shelfItemAnchorMetrics(for: "utility:applications")
    }

    private func folderOriginAnchorMetrics(for folder: FavoriteFolder) -> (offset: CGSize, size: CGSize) {
        let itemID = "utility:folder:\(folder.id)"
        let baseSize = FavoriteMagnificationLayout.iconSize * sizeScale
        guard let center = visualController.view?.iconCenter(for: itemID),
              let top = visualController.view?.iconTop(for: itemID) else {
            let fallbackIndex = items.firstIndex(where: { $0.id == itemID }) ?? 0
            let separatorsBefore = items.prefix(fallbackIndex).filter(\.isSeparator).count
            let restingCenterX = (CGFloat(fallbackIndex) + 0.5) * itemStep
                - CGFloat(separatorsBefore) * FavoriteMagnificationLayout.separatorCompression * sizeScale
            let slotHeight = SettingsStore.layoutReferenceTaskbarHeight * sizeScale
            return (
                CGSize(width: restingCenterX - 0.5, height: slotHeight / 2 + visualLift - 0.5),
                CGSize(width: baseSize, height: baseSize)
            )
        }
        let shownSize = max(baseSize, (top.y - center.y) * 2)
        return (
            CGSize(width: center.x - 0.5, height: center.y - 0.5),
            CGSize(width: shownSize, height: shownSize)
        )
    }

    private func handleFolderLeftClick(_ folder: FavoriteFolder) {
        if FavoriteFolderClickBehavior.effective(for: folder) == .openInFinder {
            folderPopoverState.dismiss()
            onOpenFolder(folder)
        } else {
            onDismissApplicationsPopover()
            let anchor = folderOriginAnchorMetrics(for: folder)
            folderPopoverState.toggle(folder, anchorOffset: anchor.offset, anchorSize: anchor.size)
        }
    }

    private func presentFolderPopover(_ folder: FavoriteFolder) {
        onDismissApplicationsPopover()
        let anchor = folderOriginAnchorMetrics(for: folder)
        folderPopoverState.present(folder, anchorOffset: anchor.offset, anchorSize: anchor.size)
    }

    var body: some View {
        HStack(spacing: itemStep - buttonSize) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if item.isSeparator {
                    Color.clear
                        .frame(width: FavoriteShelfSeparator.slotWidth * sizeScale, height: buttonSize)
                        .accessibilityHidden(true)
                } else if case .insertionGap = item {
                    Color.clear.frame(width: buttonSize, height: buttonSize)
                        .accessibilityHidden(true)
                } else {
                    let appShortcutIndex = item.app.flatMap { app in
                        favorites.firstIndex(where: { $0.id == app.id })
                    }
                    FavoriteShelfButton(
                    item: item,
                    isRunning: (indicatorStates[item.id] ?? .none) != .none,
                    badgeLabel: item.app.flatMap { badgeLabels[$0.id] },
                    shortcutLabel: appShortcutIndex.flatMap { idx in
                        shortcutIndices.contains(idx + 1) && idx < OptionWindowHotKeyMonitor.favoriteShortcutLabels.count
                            ? OptionWindowHotKeyMonitor.favoriteShortcutLabels[idx] : nil
                    },
                    isMovable: item.isRemovable && !isFixedFinder(item) && !isTransient(item),
                    isTransient: isTransient(item),
                    sizeScale: sizeScale,
                    onOpen: {
                        guard draggedFavoriteID == nil else { return }
                        switch item {
                        case .app(let app): onOpen(app)
                        case .separator, .insertionGap: break
                        case .trash: onOpenTrash()
                        case .applications:
                            let anchor = applicationsAnchorMetrics()
                            onClickApplications(anchor.offset, anchor.size)
                        case .folder(let folder):
                            handleFolderLeftClick(folder)
                        }
                    }
                    )
                    .overlay {
                        if case .applications = item, let applicationsAnchorView {
                            applicationsAnchorView
                        }
                    }
                    .offset(y: -visualLift)
                    .offset(x: offset(for: item.id))
                    .animation(
                        draggedFavoriteID == item.id ? nil
                            : .easeOut(duration: reducesMotion ? 0.07 : 0.16),
                        value: hoverTargetID
                    )
                    .zIndex(draggedFavoriteID == item.id ? 20 : 0)
                    .transaction { transaction in
                        if draggedFavoriteID == item.id && !isSettlingDrag {
                            transaction.animation = nil
                            transaction.disablesAnimations = true
                        }
                    }
                }
            }
        }
        .frame(
            width: CGFloat(items.count) * itemStep
                - CGFloat(items.filter(\.isSeparator).count) * FavoriteMagnificationLayout.separatorCompression * sizeScale,
            height: SettingsStore.layoutReferenceTaskbarHeight * sizeScale,
            alignment: .center
        )
        .overlay(alignment: .bottomLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .floatingBubbleWindow(
                    isPresented: Binding(
                        get: { folderPopoverState.isPresented },
                        set: { newValue in
                            if !newValue && folderPopoverState.isPresented {
                                folderPopoverState.dismiss()
                                onFolderPopoverDismissed()
                            }
                        }
                    ),
                    anchorOffset: folderPopoverState.anchorOffset,
                    anchorSize: folderPopoverState.anchorSize,
                    locksPositionWhileVisible: true
                ) {
                    if let activeFolder = folderPopoverState.activeFolder {
                        FavoriteFolderPopoverContent(
                            rootFolder: activeFolder,
                            onDismiss: {
                                folderPopoverState.dismiss()
                                onFolderPopoverDismissed()
                            },
                            onPerformAction: onPerformWindowAction
                        )
                        .id(activeFolder.id)
                    }
                }
        }
        .background {
            FavoriteDockVisualView(
                items: items,
                calendarIconDate: calendarIconDate,
                indicatorStates: indicatorStates,
                badgeLabels: badgeLabels,
                voiceChatAppIDs: voiceChatAppIDs,
                sizeScale: sizeScale,
                peakScale: peakScale,
                visualLift: visualLift,
                dragOffsets: items.map { offset(for: $0.id) },
                dragSlotShifts: items.map { slotShift(for: $0.id) },
                draggedFavoriteID: draggedFavoriteID,
                isSettlingDrag: isSettlingDrag,
                showsHoverLabel: showsHoverLabel && !folderPopoverState.isPresented,
                suppressApplicationsHoverLabel: suppressApplicationsHoverLabel,
                controller: visualController,
                onMagnificationBoundsChange: onMagnificationBoundsChange,
                onResizeTaskbarHeight: onResizeTaskbarHeight
            )
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            FavoriteShelfInteractionView(
                passthroughRange: smsIndex.map { index in
                    let start = CGFloat(index) * itemStep + hoverSafetyWidth
                    return start..<(start + CGFloat(smsSlots) * itemStep)
                },
                shelfInset: hoverSafetyWidth,
                shelfWidth: hitRegionWidth ?? .greatestFiniteMagnitude,
                shelfHeight: SettingsStore.layoutReferenceTaskbarHeight * sizeScale,
                previewSize: FavoriteMagnificationLayout.iconSize * peakScale * sizeScale,
                virtualExitWidth: virtualIconEnabled
                    ? min(CGFloat(min(max(virtualIconExitWidth, 0), 120)) * sizeScale, hoverSafetyWidth) : 0,
                virtualExitFalloff: CGFloat(min(max(virtualIconExitFalloff, 0.5), 4.0)),
                virtualEnterWidth: virtualIconEnabled
                    ? min(CGFloat(min(max(virtualIconEnterWidth, 0), 120)) * sizeScale, hoverSafetyWidth) : 0,
                virtualEnterFalloff: CGFloat(min(max(virtualIconEnterFalloff, 0.5), 4.0)),
                isExternallyPaused: isApplicationsPopoverPresented || folderPopoverState.isPresented,
                onTaskEdgeSettle: {
                    if draggedFavoriteID == nil { visualController.updatePointer(nil, afterDwell: true) }
                },
                onLocationChange: { location, virtualFalloff in
                    guard draggedFavoriteID == nil else { return }
                    let isHovered = location != nil
                    let isMagnifying = hoverFeedbackEnabled && draggedFavoriteID == nil && isHovered
                    if isPointerInside != isMagnifying { isPointerInside = isMagnifying }
                    onHoverActivity(isMagnifying)
                    // Pointer tracking also drives the name bubble when magnification is off.
                    guard let location else {
                        visualController.updatePointer(nil)
                        onMagnificationChange(false)
                        if isApplicationsHovered {
                            isApplicationsHovered = false
                            onHoverApplications(false, .zero, .zero)
                        }
                        return
                    }
                    let separatorCount = items.filter(\.isSeparator).count
                    let rowWidth = CGFloat(items.count) * itemStep
                        - CGFloat(separatorCount) * FavoriteMagnificationLayout.separatorCompression * sizeScale
                    let rawPointerX = location.x - hoverSafetyWidth
                    let pointerX: CGFloat
                    if rawPointerX > rowWidth {
                        pointerX = rowWidth + (rawPointerX - rowWidth) * virtualFalloff
                    } else if rawPointerX < 0 {
                        pointerX = rawPointerX * virtualFalloff
                    } else if virtualIconEnabled && (virtualIconExitWidth >= 0.5 || virtualIconEnterWidth >= 0.5) {
                        pointerX = rawPointerX
                    } else {
                        pointerX = FavoriteMagnificationLayout.clampedPointerX(
                            trackingX: location.x,
                            count: items.count,
                            sizeScale: sizeScale,
                            separatorCount: separatorCount
                        )
                    }
                    visualController.updatePointer(pointerX)
                    onMagnificationChange(isMagnifying)
                    if showsApplications {
                        let hoveredID = visualController.view?.itemID(at: CGPoint(
                            x: location.x - hoverSafetyWidth,
                            y: location.y
                        ))
                        let hoveringApps = hoveredID == "utility:applications"
                        if hoveringApps != isApplicationsHovered {
                            isApplicationsHovered = hoveringApps
                            let anchor = hoveringApps ? applicationsAnchorMetrics() : (.zero, .zero)
                            onHoverApplications(hoveringApps, anchor.offset, anchor.size)
                        }
                    }
                },
                itemAt: { location in
                    visualController.view?.itemID(at: CGPoint(
                        x: location.x - hoverSafetyWidth,
                        y: location.y
                    ))
                },
                iconCenterForItem: { id in
                    guard let center = visualController.view?.iconCenter(for: id) else { return nil }
                    return CGPoint(x: center.x + hoverSafetyWidth, y: center.y)
                },
                iconTopForItem: { id in
                    guard let top = visualController.view?.iconTop(for: id) else { return nil }
                    return CGPoint(x: top.x + hoverSafetyWidth, y: top.y)
                },
                iconForItem: { id in items.first { $0.id == id }?.icon(for: calendarIconDate) },
                canDragItem: { id in
                    guard let item = items.first(where: { $0.id == id }) else { return false }
                    return item.isRemovable && !isFixedFinder(item) && !isTransient(item)
                },
                onClick: { id in
                    guard draggedFavoriteID == nil, let item = items.first(where: { $0.id == id }) else { return }
                    switch item {
                    case .app(let app): onOpen(app)
                    case .folder(let folder): handleFolderLeftClick(folder)
                    case .trash: onOpenTrash()
                    case .applications:
                        let anchor = applicationsAnchorMetrics()
                        onClickApplications(anchor.offset, anchor.size)
                    case .separator, .insertionGap: break
                    }
                },
                onContextMenu: { id in
                    guard draggedFavoriteID == nil,
                          let item = items.first(where: { $0.id == id }) else { return [] }
                    return contextMenuActions(for: item)
                },
                onContextMenuVisibilityChange: { id in
                    if id != nil {
                        onDismissApplicationsPopover()
                        folderPopoverState.dismiss()
                    }
                    visualController.view?.setContextMenuItem(id)
                    visualController.setMagnificationPaused(id != nil)
                },
                onDragUpdate: updateDrag,
                onDragEnd: { outside in
                    visualController.view?.hideDraggedItem(nil)
                    if outside { clearDropTarget() }
                    if outside { onMagnificationChange(false) }
                    finishReorder(outside: outside)
                },
                onRemove: { id in
                    guard let item = items.first(where: { $0.id == id }) else { return }
                    clearDropTarget()
                    dragTranslation = 0
                    dragPointerX = nil
                    dragStartLayoutOffset = 0
                    draggedFavoriteID = nil
                    dragStartIDs = nil
                    isSettlingDrag = false
                    visualController.view?.hideDraggedItem(nil)
                    onMagnificationChange(false)
                    remove(item)
                    onDragChanged(false)
                },
                onDropPreview: { urls, x in
                    if isTrashDropTarget(x: x) { externalInsertion = nil; return !urls.isEmpty }
                    let incoming = newDropURLs(FavoriteShelfDrop.supportedURLs(urls))
                    guard !incoming.isEmpty else { return false }
                    let insertion = insertionTarget(incoming, x: x)
                    if externalInsertion != insertion {
                        withAnimation(.easeOut(duration: 0.16)) { externalInsertion = insertion }
                    }
                    return true
                },
                onDropURLs: { urls, x in
                    if isTrashDropTarget(x: x) {
                        externalInsertion = nil
                        do {
                            try TrashActions.moveToTrash(urls)
                            return true
                        } catch {
                            let alert = NSAlert(error: error)
                            alert.runModal()
                            return false
                        }
                    }
                    let incoming = newDropURLs(FavoriteShelfDrop.supportedURLs(urls))
                    guard !incoming.isEmpty else { return false }
                    let insertion = insertionTarget(incoming, x: x)
                    externalInsertion = nil
                    return onDropURLs(incoming, insertion)
                },
                onExternalDragChanged: { active in
                    if !active { withAnimation(.easeOut(duration: 0.16)) { externalInsertion = nil } }
                    onDragChanged(active)
                }
            )
            .frame(width: CGFloat(items.count) * itemStep
                - CGFloat(items.filter(\.isSeparator).count) * FavoriteMagnificationLayout.separatorCompression * sizeScale
                + 2 * hoverSafetyWidth,
                height: SettingsStore.layoutReferenceTaskbarHeight * sizeScale
                    + FavoriteMagnificationLayout.headroom(for: sizeScale, peakScale: peakScale))
        }
        .overlay(alignment: .leading) {
            if let smsTask, let index = smsIndex {
                smsTask.frame(width: CGFloat(smsSlots) * itemStep)
                    .offset(x: CGFloat(index) * itemStep)
            }
        }
        .contentShape(Rectangle())
        .onChange(of: hoverFeedbackEnabled) { enabled in
            if !enabled {
                isPointerInside = false
                onHoverActivity(false)
                visualController.updatePointer(nil)
                onMagnificationChange(false)
            }
        }
        .onChange(of: isApplicationsPopoverPresented) { presented in
            let anyPaused = presented || folderPopoverState.isPresented
            visualController.view?.setContextMenuItem(presented ? "utility:applications"
                : folderPopoverState.activeFolder.map { "utility:folder:\($0.id)" })
            visualController.setMagnificationPaused(anyPaused)
            if !anyPaused {
                isPointerInside = false
                onHoverActivity(false)
                visualController.updatePointer(nil)
                onMagnificationChange(false)
            }
        }
        .onChange(of: folderPopoverState.activeFolder?.id) { activeID in
            let anyPaused = isApplicationsPopoverPresented || activeID != nil
            visualController.view?.setContextMenuItem(activeID.map { "utility:folder:\($0)" }
                ?? (isApplicationsPopoverPresented ? "utility:applications" : nil))
            visualController.setMagnificationPaused(anyPaused)
            if !anyPaused {
                isPointerInside = false
                onHoverActivity(false)
                visualController.updatePointer(nil)
                onMagnificationChange(false)
            }
        }
        .onReceive(Timer.publish(every: 20, on: .main, in: .common).autoconnect()) { date in
            if CalendarLiveIcon.dayKey(for: calendarIconDate) != CalendarLiveIcon.dayKey(for: date) {
                calendarIconDate = date
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            calendarIconDate = Date()
        }
        .onDisappear {
            isPointerInside = false
            onHoverActivity(false)
            visualController.updatePointer(nil)
            onMagnificationChange(false)
        }
    }

    private func remove(_ item: FavoriteShelfItem) {
        guard !isFixedFinder(item), !isTransient(item) else { return }
        switch item {
        case .app(let app): onRemove(app)
        case .folder(let folder): onRemoveFolder(folder)
        case .separator, .trash, .applications, .insertionGap: break
        }
    }

    private func isFixedFinder(_ item: FavoriteShelfItem) -> Bool {
        item.app?.bundleIdentifier == "com.apple.finder"
    }

    private func isTransient(_ item: FavoriteShelfItem) -> Bool {
        transientAppIDs.contains(item.id)
    }

    private func contextMenuActions(for item: FavoriteShelfItem) -> [FavoriteShelfMenuAction] {
        switch item {
        case .app(let app):
            return onAppContextMenu(app)
        case .folder(let folder):
            return FavoriteFolderClickBehavior.contextMenuActions(
                for: folder,
                onOpenInFinder: { onOpenFolder(folder) },
                onOpenPopover: { DispatchQueue.main.async { presentFolderPopover(folder) } },
                onRemove: { onRemoveFolder(folder) }
            )
        case .applications:
            return onApplicationsContextMenu()
        case .trash:
            return onTrashContextMenu()
        case .separator, .insertionGap:
            return []
        }
    }

    private func isTrashDropTarget(x: CGFloat) -> Bool {
        guard showsTrash, let center = visualController.view?.iconCenter(for: "utility:trash") else { return false }
        return abs(x - center.x) <= 16 * sizeScale
    }

    private func newDropURLs(_ urls: [URL]) -> [URL] {
        var seenApps = Set(favorites.map(\.id))
        var seenFolders = Set(folders.map { $0.url.resolvingSymlinksInPath().path })
        return urls.filter { url in
            if url.pathExtension.lowercased() == "app" {
                let bundle = Bundle(url: url)
                let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                    ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
                    ?? url.deletingPathExtension().lastPathComponent
                let id = bundle?.bundleIdentifier ?? "name:\(name)"
                return seenApps.insert(id).inserted
            }
            return seenFolders.insert(url.path).inserted
        }
    }

    private func insertionTarget(_ urls: [URL], x: CGFloat) -> FavoriteShelfInsertion {
        let appCount = urls.filter { $0.pathExtension.lowercased() == "app" }.count
        return FavoriteShelfInsertion.target(pointerX: x / sizeScale, appTotal: favorites.count,
            folderTotal: folders.count, hasUtilities: showsTrash || !folders.isEmpty || urls.count > appCount,
            incomingApps: appCount, incomingFolders: urls.count - appCount, preview: externalInsertion)
    }

    private func updateDrag(_ id: String, _ translation: CGSize, _ outside: Bool,
                            _ trackingX: CGFloat) {
        guard !isSettlingDrag, let item = items.first(where: { $0.id == id }),
              item.isRemovable, !isFixedFinder(item), !isTransient(item) else { return }
        if draggedFavoriteID == nil {
            draggedFavoriteID = id
            dragStartIDs = item.app != nil
                ? favorites.filter { $0.bundleIdentifier != "com.apple.finder" }.map(\.id)
                : folders.map { "utility:folder:\($0.id)" }
            let startPointerX = FavoriteMagnificationLayout.clampedPointerX(
                trackingX: trackingX - translation.width, count: items.count,
                sizeScale: sizeScale, separatorCount: items.filter(\.isSeparator).count)
            if let index = items.firstIndex(where: { $0.id == id }) {
                dragStartLayoutOffset = FavoriteMagnificationLayout(
                    count: items.count, pointerX: hoverFeedbackEnabled ? startPointerX : nil,
                    sizeScale: sizeScale,
                    separatorIndices: Set(items.indices.filter { items[$0].isSeparator }),
                    peakScale: peakScale
                ).offsets[index]
            }
            isPointerInside = false
            onHoverActivity(false)
            onDragChanged(true)
        }
        guard draggedFavoriteID == id else { return }
        onDragChanged(true)
        dragTranslation = outside ? 0 : translation.width
        dragPointerX = outside || !hoverFeedbackEnabled ? nil
            : FavoriteMagnificationLayout.clampedPointerX(
                trackingX: trackingX, count: items.count,
                sizeScale: sizeScale, separatorCount: items.filter(\.isSeparator).count)
        visualController.updatePointer(dragPointerX)
        onMagnificationChange(dragPointerX != nil)
        visualController.view?.hideDraggedItem(outside ? id : nil)
        if outside { clearDropTarget() } else { updateDropTarget() }
    }

    private func updateDropTarget() {
        guard let draggedFavoriteID,
              let keys = dragStartIDs,
              let sourceIndex = keys.firstIndex(of: draggedFavoriteID),
              let targetIndex = FavoriteShelfReorderTarget.index(
                source: sourceIndex, count: keys.count, translation: dragTranslation,
                itemStep: itemStep,
                previewIndex: hoverTargetID.flatMap { keys.firstIndex(of: $0) }) else {
            clearDropTarget()
            return
        }
        hoverTargetID = keys[targetIndex]
    }

    private func clearDropTarget() {
        hoverTargetID = nil
    }

    private func finishReorder(outside: Bool) {
        isSettlingDrag = true
        let releaseTargetIndex: Int? = {
            guard !outside, let draggedFavoriteID,
                  let keys = dragStartIDs,
                  let sourceIndex = keys.firstIndex(of: draggedFavoriteID) else { return nil }
            return FavoriteShelfReorderTarget.index(source: sourceIndex, count: keys.count,
                translation: dragTranslation, itemStep: itemStep,
                previewIndex: hoverTargetID.flatMap { keys.firstIndex(of: $0) })
        }()
        let dragLayout = dragPointerX.map { pointerX in
            FavoriteMagnificationLayout(
                count: items.count, pointerX: pointerX, sizeScale: sizeScale,
                separatorIndices: Set(items.indices.filter { items[$0].isSeparator }),
                peakScale: peakScale)
        }
        if let sourceID = draggedFavoriteID,
           let sourceItemIndex = items.firstIndex(where: { $0.id == sourceID }),
           let currentOffset = dragLayout?.offsets[sourceItemIndex] {
            dragTranslation += dragStartLayoutOffset - currentOffset
            dragStartLayoutOffset = currentOffset
        }
        if let sourceID = draggedFavoriteID,
           let targetIndex = releaseTargetIndex,
           var keys = dragStartIDs,
           let sourceIndex = keys.firstIndex(of: sourceID) {
            keys.remove(at: sourceIndex)
            keys.insert(sourceID, at: targetIndex)
            if let newIndex = keys.firstIndex(of: sourceID) {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    let shift = newIndex - sourceIndex
                    dragTranslation -= CGFloat(shift) * itemStep
                    if let sourceItemIndex = items.firstIndex(where: { $0.id == sourceID }),
                       let newOffset = dragLayout?.offsets[sourceItemIndex + shift] {
                        dragTranslation += dragStartLayoutOffset - newOffset
                        dragStartLayoutOffset = newOffset
                    }
                    hoverTargetID = nil
                    if sourceID.hasPrefix("utility:folder:") {
                        onReorderFolders(keys.map { String($0.dropFirst("utility:folder:".count)) })
                    } else {
                        let fixedIDs = favorites.filter { $0.bundleIdentifier == "com.apple.finder" }.map(\.id)
                        onReorder(fixedIDs + keys)
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) {
            withAnimation(.easeOut(duration: FavoriteShelfInteractionMetrics.dragSettleDuration)) {
                dragTranslation = 0
                hoverTargetID = nil
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
            draggedFavoriteID = nil
            dragStartIDs = nil
            dragPointerX = nil
            dragStartLayoutOffset = 0
            isSettlingDrag = false
            isPointerInside = !outside && hoverFeedbackEnabled
            onHoverActivity(isPointerInside)
            onDragChanged(false)
        }
    }

    private func offset(for id: String) -> CGFloat {
        if id == draggedFavoriteID {
            guard let dragPointerX,
                  let index = items.firstIndex(where: { $0.id == id }) else { return dragTranslation }
            let layout = FavoriteMagnificationLayout(
                count: items.count, pointerX: dragPointerX, sizeScale: sizeScale,
                separatorIndices: Set(items.indices.filter { items[$0].isSeparator }),
                peakScale: peakScale)
            return dragTranslation + dragStartLayoutOffset - layout.offsets[index]
        }
        guard let draggedFavoriteID,
              let hoverTargetID,
              let keys = dragStartIDs,
              let sourceIndex = keys.firstIndex(of: draggedFavoriteID),
              let targetIndex = keys.firstIndex(of: hoverTargetID),
              let itemIndex = keys.firstIndex(of: id),
              let visualIndex = items.firstIndex(where: { $0.id == id }) else { return 0 }
        let layout = FavoriteMagnificationLayout(
            count: items.count, pointerX: dragPointerX, sizeScale: sizeScale,
            separatorIndices: Set(items.indices.filter { items[$0].isSeparator }),
            peakScale: peakScale)
        if sourceIndex < targetIndex, (sourceIndex + 1...targetIndex).contains(itemIndex) {
            return layout.reorderPreviewOffset(from: visualIndex,
                to: visualIndex - 1, sizeScale: sizeScale)
        }
        if targetIndex < sourceIndex, (targetIndex..<sourceIndex).contains(itemIndex) {
            return layout.reorderPreviewOffset(from: visualIndex,
                to: visualIndex + 1, sizeScale: sizeScale)
        }
        return 0
    }

    private func slotShift(for id: String) -> Int {
        guard let draggedFavoriteID, id != draggedFavoriteID,
              let hoverTargetID, let keys = dragStartIDs,
              let source = keys.firstIndex(of: draggedFavoriteID),
              let target = keys.firstIndex(of: hoverTargetID),
              let index = keys.firstIndex(of: id) else { return 0 }
        if source < target, (source + 1...target).contains(index) { return -1 }
        if target < source, (target..<source).contains(index) { return 1 }
        return 0
    }
}

@MainActor
final class FavoriteDockVisualController {
    weak var view: FavoriteDockVisualView.DrawingView?

    func updatePointer(_ x: CGFloat?, proximity: CGFloat = 1, afterDwell: Bool = false) {
        view?.updatePointer(x, proximity: proximity, afterDwell: afterDwell)
    }

    func setMagnificationPaused(_ paused: Bool) {
        view?.setMagnificationPaused(paused)
    }

}

struct FavoriteDockVisualView: NSViewRepresentable {
    let items: [FavoriteShelfItem]
    let calendarIconDate: Date
    let indicatorStates: [String: DockIconIndicatorState]
    let badgeLabels: [String: String]
    let voiceChatAppIDs: Set<String>
    let sizeScale: CGFloat
    let peakScale: CGFloat
    let visualLift: CGFloat
    let dragOffsets: [CGFloat]
    let dragSlotShifts: [Int]
    let draggedFavoriteID: String?
    let isSettlingDrag: Bool
    let showsHoverLabel: Bool
    var suppressApplicationsHoverLabel: Bool = false
    let controller: FavoriteDockVisualController
    let onMagnificationBoundsChange: (CGFloat, CGFloat) -> Void
    var onResizeTaskbarHeight: (CGFloat) -> Void = { _ in }

    func makeNSView(context: Context) -> DrawingView {
        let view = DrawingView()
        controller.view = view
        view.onMagnificationBoundsChange = onMagnificationBoundsChange
        view.onResizeTaskbarHeight = onResizeTaskbarHeight
        view.configure(
            items: items,
            calendarIconDate: calendarIconDate,
            indicatorStates: indicatorStates,
            badgeLabels: badgeLabels,
            voiceChatAppIDs: voiceChatAppIDs,
            sizeScale: sizeScale,
            peakScale: peakScale,
            visualLift: visualLift,
            dragOffsets: dragOffsets,
            dragSlotShifts: dragSlotShifts,
            draggedFavoriteID: draggedFavoriteID,
            isSettlingDrag: isSettlingDrag,
            showsHoverLabel: showsHoverLabel,
            suppressApplicationsHoverLabel: suppressApplicationsHoverLabel
        )
        return view
    }

    func updateNSView(_ view: DrawingView, context: Context) {
        controller.view = view
        view.onMagnificationBoundsChange = onMagnificationBoundsChange
        view.onResizeTaskbarHeight = onResizeTaskbarHeight
        view.configure(
            items: items,
            calendarIconDate: calendarIconDate,
            indicatorStates: indicatorStates,
            badgeLabels: badgeLabels,
            voiceChatAppIDs: voiceChatAppIDs,
            sizeScale: sizeScale,
            peakScale: peakScale,
            visualLift: visualLift,
            dragOffsets: dragOffsets,
            dragSlotShifts: dragSlotShifts,
            draggedFavoriteID: draggedFavoriteID,
            isSettlingDrag: isSettlingDrag,
            showsHoverLabel: showsHoverLabel,
            suppressApplicationsHoverLabel: suppressApplicationsHoverLabel
        )
    }

    static func dismantleNSView(_ view: DrawingView, coordinator: ()) {
        view.onMagnificationBoundsChange = nil
        view.updatePointer(nil)
    }

    final class DrawingView: NSView {
        var onMagnificationBoundsChange: ((CGFloat, CGFloat) -> Void)?
        var onResizeTaskbarHeight: ((CGFloat) -> Void)?
        private var lastReportedBounds: (CGFloat, CGFloat)?
        private let separatorResizer = DockSeparatorHeightResizer()
        static func highResolutionIcon(for item: FavoriteShelfItem, date: Date,
                                       showsVoiceBadge: Bool = false) -> CGImage? {
            let image = item.icon(for: date)
            if showsVoiceBadge, item.app != nil {
                return WeChatVoiceChatPolicy.iconWithBadge(image)
            }
            if item.trashIsFull != nil,
               let lightAppearance = NSAppearance(named: .aqua) {
                var lightTrashIcon: CGImage?
                lightAppearance.performAsCurrentDrawingAppearance {
                    guard let bitmap = NSBitmapImageRep(
                        bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256,
                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                        isPlanar: false, colorSpaceName: .deviceRGB,
                        bytesPerRow: 0, bitsPerPixel: 0
                    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
                        return
                    }
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = context
                    image.draw(in: NSRect(x: 0, y: 0, width: 256, height: 256))
                    context.flushGraphics()
                    NSGraphicsContext.restoreGraphicsState()
                    lightTrashIcon = bitmap.cgImage
                }
                return lightTrashIcon
            }
            var proposedRect = NSRect(x: 0, y: 0, width: 128, height: 128)
            return image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil)
        }

        private struct EntryState {
            let iconPosition: CGPoint
            let iconScale: CGFloat
            let indicatorPosition: CGPoint
            let indicatorScale: CGFloat
        }

        private var iconLayers: [CALayer] = []
        private var pressOverlayLayers: [String: CALayer] = [:]
        private var indicatorLayers: [CALayer] = []
        private var badgeLayers: [CALayer] = []
        private let hoverLabelLayer = CAShapeLayer()
        private var hoverBubble: FloatingBubbleHintView?
        private var smallBubbleSettingsObserver: NSObjectProtocol?
        private let hoverLabelTextLayer = CATextLayer()
        private var favoriteIDs: [String] = []
        private var favoriteNames: [String] = []
        private var trashIsFull: Bool?
        private var calendarDayKey: String?
        private var isMagnificationPaused = false
        private var indicatorStates: [String: DockIconIndicatorState] = [:]
        private var badgeLabels: [String: String] = [:]
        private var voiceChatAppIDs: Set<String> = []
        private var sizeScale: CGFloat = 1
        private var peakScale: CGFloat = FavoriteMagnificationLayout.maximumScale
        private var visualLift: CGFloat = 0
        private var dragOffsets: [CGFloat] = []
        private var slotShiftStarts: [CGFloat] = []
        private var slotShiftTargets: [CGFloat] = []
        private var slotShiftStartedAt: CFTimeInterval?
        private var slotShiftTimer: Timer?
        private var slotShiftDisplayLink: AnyObject?
        private var draggedFavoriteID: String?
        private var isSettlingDrag = false
        private var showsHoverLabel = false
        private var displayedHoverLabel: String?
        private var hoverLabelWidth: CGFloat = 0
        private var hoverLabelSizeScale: CGFloat = 0
        private var pointerX: CGFloat?
        private var pointerProximity: CGFloat = 1
        private var entryStates: [EntryState] = []
        private var entryStartedAt: CFTimeInterval?
        private var isExitingMagnification = false
        private var returningAfterDwell = false
        private var entryTimer: Timer?
        private var entryDisplayLink: AnyObject?
        private var mouseDownMonitor: Any?
        private var mouseUpMonitor: Any?
        private var globalMouseUpMonitor: Any?
        private var consumedMouseUpObserver: NSObjectProtocol?
        private var lastSmallBubbleSignature: String = ""
        private var pressedFavoriteID: String?
        private var pressStartedAt: CFTimeInterval = 0
        private var contextMenuFavoriteID: String?
        private var pressGeneration = 0

        deinit {
            if let smallBubbleSettingsObserver { NotificationCenter.default.removeObserver(smallBubbleSettingsObserver) }
            if let consumedMouseUpObserver { NotificationCenter.default.removeObserver(consumedMouseUpObserver) }
            if #available(macOS 14, *) {
                (entryDisplayLink as? CADisplayLink)?.invalidate()
                (slotShiftDisplayLink as? CADisplayLink)?.invalidate()
            }
            entryTimer?.invalidate()
            slotShiftTimer?.invalidate()
            if let mouseDownMonitor { NSEvent.removeMonitor(mouseDownMonitor) }
            if let mouseUpMonitor { NSEvent.removeMonitor(mouseUpMonitor) }
            if let globalMouseUpMonitor { NSEvent.removeMonitor(globalMouseUpMonitor) }
        }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = false
            hoverLabelLayer.zPosition = 30
            hoverLabelLayer.fillColor = NSColor(calibratedWhite: 0.96, alpha: 0.96).cgColor
            hoverLabelLayer.strokeColor = NSColor(calibratedWhite: 0.18, alpha: 0.20).cgColor
            hoverLabelLayer.lineWidth = 0.75
            hoverLabelLayer.shadowColor = NSColor.black.cgColor
            hoverLabelLayer.shadowOpacity = 0.20
            hoverLabelLayer.shadowRadius = 5
            hoverLabelLayer.shadowOffset = CGSize(width: 0, height: -2)
            hoverLabelLayer.opacity = 0
            hoverLabelTextLayer.alignmentMode = .center
            hoverLabelTextLayer.truncationMode = .end
            hoverLabelTextLayer.foregroundColor = NSColor(calibratedWhite: 0.08, alpha: 1).cgColor
            hoverLabelLayer.addSublayer(hoverLabelTextLayer)
            layer?.addSublayer(hoverLabelLayer)
            lastSmallBubbleSignature = "\(SmallBubbleMetrics.fontSize)|\(SmallBubbleMetrics.iconGap)|\(FavoriteMagnificationLayout.iconGap)|\(FocusIndicatorEffect.current.rawValue)"
            smallBubbleSettingsObserver = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: UserDefaults.standard, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                let sig = "\(SmallBubbleMetrics.fontSize)|\(SmallBubbleMetrics.iconGap)|\(FavoriteMagnificationLayout.iconGap)|\(FocusIndicatorEffect.current.rawValue)"
                guard sig != self.lastSmallBubbleSignature else { return }
                self.lastSmallBubbleSignature = sig
                self.updateIndicatorColors()
                self.updateLayers(animated: false)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let mouseDownMonitor {
                NSEvent.removeMonitor(mouseDownMonitor)
                self.mouseDownMonitor = nil
            }
            if let mouseUpMonitor {
                NSEvent.removeMonitor(mouseUpMonitor)
                self.mouseUpMonitor = nil
            }
            if let globalMouseUpMonitor {
                NSEvent.removeMonitor(globalMouseUpMonitor)
                self.globalMouseUpMonitor = nil
            }
            if let consumedMouseUpObserver {
                NotificationCenter.default.removeObserver(consumedMouseUpObserver)
                self.consumedMouseUpObserver = nil
            }
            separatorResizer.detach()
            if window == nil {
                finishPress()
                stopEntryAnimation()
                stopSlotShiftAnimation()
            }
            guard window != nil else { return }
            consumedMouseUpObserver = NotificationCenter.default.addObserver(
                forName: .taskDockConsumedLeftMouseUp, object: nil, queue: .main
            ) { [weak self] _ in
                self?.finishPress()
            }
            separatorResizer.separatorPositions = { [weak self] in
                guard let self else { return [] }
                return self.favoriteIDs.enumerated().compactMap { index, id in
                    guard id.hasPrefix("utility:separator"), self.iconLayers.indices.contains(index) else { return nil }
                    return self.iconLayers[index].position.x
                }
            }
            separatorResizer.activeBarHeight = { [weak self] in
                SettingsStore.layoutReferenceTaskbarHeight * (self?.sizeScale ?? 1)
            }
            separatorResizer.currentHeight = { [weak self] in
                SettingsStore.layoutReferenceTaskbarHeight * (self?.sizeScale ?? 1)
            }
            separatorResizer.onHeightChanged = { [weak self] height in
                self?.onResizeTaskbarHeight?(height)
            }
            separatorResizer.onDragStateChanged = { [weak self] dragging in
                self?.setMagnificationPaused(dragging)
            }
            separatorResizer.attach(to: self)
            mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                if let id = self.favoriteItemID(at: point, utilitiesOnly: false) {
                    self.beginPress(for: id)
                }
                return event
            }
            mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
                self?.finishPress()
                return event
            }
            globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
                DispatchQueue.main.async { self?.finishPress() }
            }
        }

        func beginPress(for id: String) {
            guard let index = favoriteIDs.firstIndex(of: id),
                  !id.hasPrefix("utility:separator") else { return }
            finishPress()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (otherID, overlay) in pressOverlayLayers where otherID != id {
                overlay.removeAllAnimations()
                overlay.opacity = 0
            }
            CATransaction.commit()
            pressedFavoriteID = id
            pressStartedAt = CACurrentMediaTime()
            pressGeneration += 1
            let icon = iconLayers[index]
            let overlay = DockIconLayerShared.ensurePressOverlay(on: icon, existing: pressOverlayLayers[id])
            pressOverlayLayers[id] = overlay
            DockIconLayerShared.showPressOverlay(overlay, on: icon)
        }

        func setContextMenuItem(_ id: String?) {
            if let previous = contextMenuFavoriteID {
                if let overlay = pressOverlayLayers[previous] {
                    DockIconLayerShared.clearPressOverlay(overlay)
                }
                pressedFavoriteID = nil
                pressGeneration += 1
            }
            contextMenuFavoriteID = nil
            if let id {
                beginPress(for: id)
                contextMenuFavoriteID = id
            }
        }

        private func finishPress() {
            guard contextMenuFavoriteID == nil else { return }
            guard let id = pressedFavoriteID else { return }
            pressedFavoriteID = nil
            pressGeneration += 1
            let generation = pressGeneration
            DockIconLayerShared.schedulePressClear(startedAt: pressStartedAt) { [weak self] in
                guard let self, self.pressGeneration == generation,
                      let overlay = self.pressOverlayLayers[id] else { return }
                DockIconLayerShared.clearPressOverlay(overlay)
            }
        }

        func utilityItemID(at point: CGPoint) -> String? {
            favoriteItemID(at: point, utilitiesOnly: true)
        }

        func itemID(at point: CGPoint) -> String? {
            favoriteItemID(at: point, utilitiesOnly: false)
        }

        func iconCenter(for id: String) -> CGPoint? {
            guard let index = favoriteIDs.firstIndex(of: id),
                  iconLayers.indices.contains(index) else { return nil }
            let icon = iconLayers[index].presentation() ?? iconLayers[index]
            return CGPoint(x: icon.position.x,
                           y: icon.position.y + icon.bounds.height * icon.transform.m22 / 2)
        }

        func iconTop(for id: String) -> CGPoint? {
            guard let index = favoriteIDs.firstIndex(of: id), iconLayers.indices.contains(index) else { return nil }
            let icon = iconLayers[index].presentation() ?? iconLayers[index]
            return CGPoint(x: icon.position.x, y: icon.position.y + icon.bounds.height * icon.transform.m22)
        }

        private var hiddenDraggedItemID: String?

        func hideDraggedItem(_ id: String?) {
            hiddenDraggedItemID = id
            updateLayers(animated: false)
        }

        private func favoriteItemID(at point: CGPoint, utilitiesOnly: Bool) -> String? {
            var bottomCandidate: (id: String, scale: CGFloat, distance: CGFloat)?
            for index in iconLayers.indices.reversed() {
                let id = favoriteIDs[index]
                guard !id.hasPrefix("utility:separator"), !id.hasPrefix("drop-gap:"),
                      id != hiddenDraggedItemID else { continue }
                if utilitiesOnly,
                   id != "utility:trash" && id != "utility:applications" && !id.hasPrefix("utility:folder:") { continue }
                let icon = iconLayers[index].presentation() ?? iconLayers[index]
                let halfWidth = max(15 * sizeScale, icon.bounds.width * icon.transform.m11 / 2)
                let halfHeight = max(15 * sizeScale, icon.bounds.height * icon.transform.m22 / 2)
                let centerY = icon.position.y + icon.bounds.height * icon.transform.m22 / 2
                let horizontalDistance = abs(point.x - icon.position.x)
                guard horizontalDistance <= halfWidth else { continue }
                if abs(point.y - centerY) <= halfHeight {
                    return id
                }
                // Keep the visible icon's horizontal footprint clickable all
                // the way down to the screen edge, including while magnified.
                if point.y >= 0, point.y < centerY - halfHeight,
                   point.y <= SettingsStore.layoutReferenceTaskbarHeight * sizeScale {
                    let scale = icon.transform.m11
                    if let previous = bottomCandidate {
                        guard scale > previous.scale + 0.001
                            || (abs(scale - previous.scale) <= 0.001
                                && horizontalDistance < previous.distance) else { continue }
                    }
                    bottomCandidate = (id, scale, horizontalDistance)
                }
            }
            return bottomCandidate?.id
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateIndicatorColors()
        }

        func configure(
            items: [FavoriteShelfItem],
            calendarIconDate: Date,
            indicatorStates: [String: DockIconIndicatorState],
            badgeLabels: [String: String],
            voiceChatAppIDs: Set<String>,
            sizeScale: CGFloat,
            peakScale: CGFloat,
            visualLift: CGFloat,
            dragOffsets: [CGFloat],
            dragSlotShifts: [Int],
            draggedFavoriteID: String?,
            isSettlingDrag: Bool,
            showsHoverLabel: Bool,
            suppressApplicationsHoverLabel: Bool = false
        ) {
            let ids = items.map(\.id)
            let names = items.map { $0.id == "utility:applications" && suppressApplicationsHoverLabel ? "" : $0.name }
            let nextTrashIsFull = items.compactMap(\.trashIsFull).first
            let trashChanged = trashIsFull != nextTrashIsFull
            let nextCalendarDayKey = CalendarLiveIcon.dayKey(for: calendarIconDate)
            let calendarDayChanged = calendarDayKey != nextCalendarDayKey
            let favoritesChanged = ids != favoriteIDs
            let namesChanged = names != favoriteNames
            let indicatorsChanged = favoritesChanged || self.indicatorStates != indicatorStates
            let badgesChanged = favoritesChanged || self.badgeLabels != badgeLabels
            let voiceChatChanged = self.voiceChatAppIDs != voiceChatAppIDs
            let sizeChanged = self.sizeScale != sizeScale || self.peakScale != peakScale
                || self.visualLift != visualLift
            let retainedIDs = Set(favoriteIDs)
            if favoritesChanged {
                stopEntryAnimation()
                stopSlotShiftAnimation()
                let oldIcons = Dictionary(uniqueKeysWithValues: zip(favoriteIDs, iconLayers))
                let oldIndicators = Dictionary(uniqueKeysWithValues: zip(favoriteIDs, indicatorLayers))
                let oldBadges = Dictionary(uniqueKeysWithValues: zip(favoriteIDs, badgeLayers))
                let nextIDs = Set(ids)
                for id in favoriteIDs where !nextIDs.contains(id) {
                    oldIcons[id]?.removeFromSuperlayer()
                    oldIndicators[id]?.removeFromSuperlayer()
                    oldBadges[id]?.removeFromSuperlayer()
                    pressOverlayLayers[id] = nil
                }
                let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
                iconLayers = items.map { item in
                    if let existing = oldIcons[item.id] { return existing }
                    let icon = DockIconLayerShared.makeIconLayer(
                        contents: item.isSeparator ? nil : Self.highResolutionIcon(
                            for: item, date: calendarIconDate,
                            showsVoiceBadge: voiceChatAppIDs.contains(item.id)),
                        backingScale: backingScale
                    )
                    if item.isSeparator {
                        icon.backgroundColor = favoriteShelfSeparatorColor.cgColor
                        icon.cornerRadius = FavoriteShelfSeparator.width * sizeScale / 2
                    }
                    layer?.addSublayer(icon)
                    return icon
                }
                indicatorLayers = items.map { item in
                    if let existing = oldIndicators[item.id] { return existing }
                    let indicator = DockIconLayerShared.makeIndicatorLayer()
                    layer?.addSublayer(indicator)
                    return indicator
                }
                badgeLayers = items.map { item in
                    if let existing = oldBadges[item.id] { return existing }
                    let badge = DockIconLayerShared.makeBadgeLayer()
                    layer?.addSublayer(badge)
                    return badge
                }
                favoriteIDs = ids
                slotShiftStarts = Array(repeating: 0, count: ids.count)
                slotShiftTargets = slotShiftStarts
            }
            if trashChanged,
               let index = items.firstIndex(where: { $0.trashIsFull != nil }) {
                iconLayers[index].contents = Self.highResolutionIcon(
                    for: items[index], date: calendarIconDate)
            }
            if voiceChatChanged {
                for (index, item) in items.enumerated() where item.app != nil {
                    let wasActive = self.voiceChatAppIDs.contains(item.id)
                    let isActive = voiceChatAppIDs.contains(item.id)
                    guard wasActive != isActive else { continue }
                    iconLayers[index].contents = Self.highResolutionIcon(
                        for: item, date: calendarIconDate, showsVoiceBadge: isActive)
                }
            }
            if calendarDayChanged {
                for (index, item) in items.enumerated() {
                    guard let app = item.app, CalendarLiveIcon.isCalendar(app) else { continue }
                    iconLayers[index].contents = Self.highResolutionIcon(
                        for: item, date: calendarIconDate)
                }
            }
            calendarDayKey = nextCalendarDayKey
            trashIsFull = nextTrashIsFull
            favoriteNames = names
            let dragOffsetsChanged = self.dragOffsets != dragOffsets
            let nextSlotShifts = dragSlotShifts.map(CGFloat.init)
            let slotShiftsChanged = nextSlotShifts != slotShiftTargets
            guard indicatorsChanged || badgesChanged || namesChanged || trashChanged
                    || voiceChatChanged || calendarDayChanged
                    || sizeChanged || dragOffsetsChanged || slotShiftsChanged
                    || self.draggedFavoriteID != draggedFavoriteID
                    || self.isSettlingDrag != isSettlingDrag
                    || self.showsHoverLabel != showsHoverLabel else { return }
            let previousIndicatorStates = self.indicatorStates
            self.indicatorStates = indicatorStates
            self.badgeLabels = badgeLabels
            self.voiceChatAppIDs = voiceChatAppIDs
            self.sizeScale = sizeScale
            self.peakScale = peakScale
            self.visualLift = visualLift
            self.dragOffsets = dragOffsets
            if slotShiftsChanged { animateSlotShifts(to: nextSlotShifts) }
            self.draggedFavoriteID = draggedFavoriteID
            self.isSettlingDrag = isSettlingDrag
            self.showsHoverLabel = showsHoverLabel
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let iconSize = FavoriteMagnificationLayout.iconSize * sizeScale
            for (index, icon) in iconLayers.enumerated() {
                let isSeparator = items[index].isSeparator
                icon.bounds = CGRect(
                    x: 0, y: 0,
                    width: isSeparator ? FavoriteShelfSeparator.width * sizeScale : iconSize,
                    height: isSeparator ? FavoriteShelfSeparator.height * sizeScale : iconSize
                )
                if isSeparator { icon.cornerRadius = FavoriteShelfSeparator.width * sizeScale / 2 }
            }
            if indicatorsChanged || sizeChanged {
                updateIndicatorColors(previousStates: (!favoritesChanged && !sizeChanged) ? previousIndicatorStates : nil)
            }
            if badgesChanged || sizeChanged {
                for (index, badge) in badgeLayers.enumerated() {
                    configureBadge(badge, label: badgeLabels[ids[index]], sizeScale: sizeScale)
                }
            }
            hoverLabelTextLayer.contentsScale = window?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor ?? 2
            CATransaction.commit()
            updateLayers(animated: false, animateReorderIDs: favoritesChanged ? retainedIDs : [])
        }

        private func slotShiftProgress(at time: CFTimeInterval) -> CGFloat {
            guard let slotShiftStartedAt else { return 1 }
            let fraction = min(1, max(0, CGFloat((time - slotShiftStartedAt) / 0.16)))
            return 1 - pow(1 - fraction, 3)
        }

        private func currentSlotShift(at index: Int, time: CFTimeInterval) -> CGFloat {
            guard slotShiftTargets.indices.contains(index) else { return 0 }
            let progress = slotShiftProgress(at: time)
            return slotShiftStarts[index]
                + (slotShiftTargets[index] - slotShiftStarts[index]) * progress
        }

        private func animateSlotShifts(to targets: [CGFloat]) {
            let now = CACurrentMediaTime()
            slotShiftStarts = targets.indices.map { currentSlotShift(at: $0, time: now) }
            slotShiftTargets = targets
            slotShiftStartedAt = now
            if slotShiftTimer == nil && slotShiftDisplayLink == nil {
                if #available(macOS 14, *) {
                    let link = displayLink(target: self, selector: #selector(slotShiftDisplayTick))
                    link.add(to: .main, forMode: .common)
                    slotShiftDisplayLink = link
                } else {
                    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                        self?.tickSlotShiftAnimation()
                    }
                    slotShiftTimer = timer
                    RunLoop.main.add(timer, forMode: .common)
                }
            }
        }

        @available(macOS 14, *)
        @objc private func slotShiftDisplayTick() {
            tickSlotShiftAnimation()
        }

        private func tickSlotShiftAnimation() {
            if slotShiftProgress(at: CACurrentMediaTime()) >= 1 {
                stopSlotShiftAnimation()
            }
            updateLayers(animated: false)
        }

        private func stopSlotShiftAnimation() {
            if #available(macOS 14, *) {
                (slotShiftDisplayLink as? CADisplayLink)?.invalidate()
            }
            slotShiftDisplayLink = nil
            slotShiftTimer?.invalidate()
            slotShiftTimer = nil
            slotShiftStartedAt = nil
            slotShiftStarts = slotShiftTargets
        }

        private func updateIndicatorColors(previousStates: [String: DockIconIndicatorState]? = nil) {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let sepColor = favoriteShelfSeparatorColor.cgColor
            for (index, indicator) in indicatorLayers.enumerated() where favoriteIDs.indices.contains(index) {
                let id = favoriteIDs[index]
                let state = indicatorStates[id] ?? .none
                let prev = previousStates?[id]
                let shouldAnimate = prev != nil && prev != state && prev != DockIconIndicatorState.none && state != .none
                state.apply(to: indicator, scale: sizeScale, isDark: isDark, animated: shouldAnimate)
            }
            for (index, id) in favoriteIDs.enumerated() where id.hasPrefix("utility:separator") && iconLayers.indices.contains(index) {
                iconLayers[index].backgroundColor = sepColor
            }
        }

        private func configureBadge(_ badge: CALayer, label: String?, sizeScale: CGFloat) {
            let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            DockIconLayerShared.configureBadgeLayer(badge, label: label, sizeScale: sizeScale, backingScale: backingScale)
        }

        func updatePointer(_ x: CGFloat?, proximity: CGFloat = 1, afterDwell: Bool = false) {
            guard !isMagnificationPaused else { return }
            let clampedProximity = min(1, max(0, proximity))
            guard pointerX != x || abs(pointerProximity - clampedProximity) > 0.0005 else { return }
            if (pointerX == nil) != (x == nil) {
                entryStates = zip(iconLayers, indicatorLayers).map { icon, indicator in
                    let visibleIcon = icon.presentation() ?? icon
                    let visibleIndicator = indicator.presentation() ?? indicator
                    return EntryState(
                        iconPosition: visibleIcon.position,
                        iconScale: visibleIcon.transform.m11,
                        indicatorPosition: visibleIndicator.position,
                        indicatorScale: visibleIndicator.transform.m11
                    )
                }
                (iconLayers + indicatorLayers + badgeLayers).forEach { $0.removeAllAnimations() }
                entryStartedAt = CACurrentMediaTime()
                isExitingMagnification = x == nil
                returningAfterDwell = afterDwell && x == nil
                if #available(macOS 14, *) {
                    (entryDisplayLink as? CADisplayLink)?.invalidate()
                    entryDisplayLink = nil
                    let link = displayLink(target: self, selector: #selector(entryDisplayTick))
                    let fps = Float(max(1, window?.screen?.maximumFramesPerSecond ?? 60))
                    link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, fps), maximum: fps, preferred: fps)
                    link.add(to: .main, forMode: .common)
                    entryDisplayLink = link
                } else {
                    entryTimer?.invalidate()
                    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                        self?.advanceEntryAnimation()
                    }
                    RunLoop.main.add(timer, forMode: .common)
                    entryTimer = timer
                }
            }
            pointerX = x
            pointerProximity = x == nil ? 0 : clampedProximity
            updateLayers(animated: false)
        }

        @available(macOS 14, *)
        @objc private func entryDisplayTick() {
            advanceEntryAnimation()
        }

        func setMagnificationPaused(_ paused: Bool) {
            guard isMagnificationPaused != paused else { return }
            if paused {
                hoverLabelLayer.opacity = 0
                hoverBubble?.isHidden = true
                stopEntryAnimation()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for icon in iconLayers + indicatorLayers + badgeLayers {
                    let visible = icon.presentation() ?? icon
                    let position = visible.position
                    let transform = visible.transform
                    icon.removeAllAnimations()
                    icon.position = position
                    icon.transform = transform
                }
                CATransaction.commit()
            }
            isMagnificationPaused = paused
            if !paused { updateLayers(animated: true) }
        }

        private func advanceEntryAnimation() {
            guard let entryStartedAt else { stopEntryAnimation(); return }
            if FavoriteMagnificationTiming.progress(elapsed: CACurrentMediaTime() - entryStartedAt,
                exiting: isExitingMagnification, afterDwell: returningAfterDwell) >= 1 {
                stopEntryAnimation()
            }
            updateLayers(animated: false)
        }

        private func stopEntryAnimation() {
            if #available(macOS 14, *) {
                (entryDisplayLink as? CADisplayLink)?.invalidate()
            }
            entryDisplayLink = nil
            entryTimer?.invalidate()
            entryTimer = nil
            entryStartedAt = nil
            entryStates = []
        }

        private func animateReorderPosition(_ target: CGPoint, on layer: CALayer) {
            guard layer.position != target else { return }
            let current = layer.presentation()?.position ?? layer.position
            layer.position = target
            let movement = CABasicAnimation(keyPath: "position")
            movement.fromValue = current
            movement.toValue = target
            movement.duration = 0.18
            movement.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(movement, forKey: "favorite-reorder-position")
        }

        private func updateLayers(animated: Bool, animateReorderIDs: Set<String> = []) {
            guard !isMagnificationPaused else { return }
            let effectivePeakScale = pointerX == nil ? 1 : 1 + (peakScale - 1) * pointerProximity
            let layout = FavoriteMagnificationLayout(
                count: iconLayers.count,
                pointerX: pointerX,
                sizeScale: sizeScale,
                separatorIndices: Set(favoriteIDs.enumerated().compactMap { index, id in
                    id.hasPrefix("utility:separator") ? index : nil
                }),
                peakScale: effectivePeakScale
            )
            let entryProgress: CGFloat
            if let entryStartedAt {
                entryProgress = FavoriteMagnificationTiming.progress(
                    elapsed: CACurrentMediaTime() - entryStartedAt, exiting: isExitingMagnification, afterDwell: returningAfterDwell)
            } else {
                entryProgress = 1
            }
            CATransaction.begin()
            CATransaction.setDisableActions(!animated)
            if animated {
                CATransaction.setAnimationDuration(0.14)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            }
            let hoveredIndex: Int? = pointerX.flatMap { x in
                guard showsHoverLabel, !favoriteNames.isEmpty else { return nil }
                if let draggedFavoriteID {
                    return favoriteIDs.firstIndex(of: draggedFavoriteID)
                }
                let separatorIndices = Set(favoriteIDs.enumerated().compactMap {
                    $0.element.hasPrefix("utility:separator") ? $0.offset : nil
                })
                let rowWidth = CGFloat(favoriteNames.count) * FavoriteMagnificationLayout.itemStep * sizeScale
                    - CGFloat(separatorIndices.count) * FavoriteMagnificationLayout.separatorCompression * sizeScale
                guard x >= 0 && x <= rowWidth else { return nil }
                return FavoriteMagnificationLayout.hoveredItemIndex(
                    pointerX: x, count: favoriteNames.count, sizeScale: sizeScale,
                    separatorIndices: separatorIndices,
                    excludedIndices: Set(favoriteNames.enumerated().compactMap {
                        $0.element.isEmpty ? $0.offset : nil
                    })
                )
            }
            var hoveredIconTop: CGPoint?
            var visibleLeft = CGFloat.greatestFiniteMagnitude
            var visibleRight = -CGFloat.greatestFiniteMagnitude
            let slotTime = CACurrentMediaTime()
            for (index, icon) in iconLayers.enumerated() {
                let favoriteID = favoriteIDs[index]
                let isDragHidden = favoriteID == hiddenDraggedItemID
                icon.opacity = isDragHidden ? 0 : 1
                let isDragged = favoriteID == draggedFavoriteID && pointerX != nil
                let scale = isDragged ? peakScale : layout.scales[index]
                let isRunning = (indicatorStates[favoriteID] ?? .none) != .none
                let slotShift = currentSlotShift(at: index, time: slotTime)
                let slotDestination = index + (slotShift < 0 ? -1 : 1)
                let slotOffset = layout.reorderPreviewOffset(from: index,
                    to: slotDestination, sizeScale: sizeScale) * abs(slotShift)
                let geometry = layout.visualGeometry(
                    at: index,
                    sizeScale: sizeScale,
                    dragOffset: favoriteID == draggedFavoriteID
                        ? (dragOffsets.indices.contains(index) ? dragOffsets[index] : 0)
                        : slotOffset,
                    isNoWindow: true
                )
                let isSeparator = favoriteID.hasPrefix("utility:separator")
                let targetIconPosition = CGPoint(
                    x: geometry.centerX,
                    y: (isSeparator ? FavoriteShelfSeparator.bottomInset * sizeScale
                        : isDragged ? FavoriteMagnificationLayout.iconBottomInset * sizeScale
                            - FavoriteMagnificationLayout.lift(for: scale) * sizeScale
                        : geometry.iconBottomY) + visualLift
                )
                // The dragged icon already has a floating preview at its live
                // pointer position. Replaying its entry from the original slot
                // makes it visibly jump when the pointer returns to the shelf.
                let entry = favoriteID != draggedFavoriteID && entryStates.indices.contains(index)
                    ? entryStates[index] : nil
                let displayedScale = entry.map {
                    FavoriteMagnificationLayout.interpolate($0.iconScale, scale, progress: entryProgress)
                } ?? scale
                let displayedIconPosition = entry.map {
                    CGPoint(
                        x: $0.iconPosition.x + (targetIconPosition.x - $0.iconPosition.x) * entryProgress,
                        y: $0.iconPosition.y + (targetIconPosition.y - $0.iconPosition.y) * entryProgress
                    )
                } ?? targetIconPosition
                let animatePosition = animateReorderIDs.contains(favoriteID)
                    && (favoriteID != draggedFavoriteID || isSettlingDrag)
                if animatePosition {
                    animateReorderPosition(displayedIconPosition, on: icon)
                } else {
                    icon.position = displayedIconPosition
                }
                if isSeparator {
                    icon.transform = CATransform3DIdentity
                    icon.zPosition = 0
                    indicatorLayers[index].opacity = 0
                    badgeLayers[index].opacity = 0
                    continue
                }
                if !isDragHidden {
                    let halfWidth = FavoriteMagnificationLayout.iconSize * sizeScale * displayedScale / 2
                    visibleLeft = min(visibleLeft, displayedIconPosition.x - halfWidth)
                    visibleRight = max(visibleRight, displayedIconPosition.x + halfWidth)
                }
                icon.transform = CATransform3DMakeScale(displayedScale, displayedScale, 1)
                icon.zPosition = favoriteID == draggedFavoriteID ? 20 : displayedScale
                if index == hoveredIndex {
                    hoveredIconTop = CGPoint(
                        x: displayedIconPosition.x,
                        y: displayedIconPosition.y
                            + FavoriteMagnificationLayout.iconSize * sizeScale * displayedScale
                    )
                }

                let indicator = indicatorLayers[index]
                let targetIndicatorPosition = CGPoint(
                    x: geometry.centerX,
                    y: geometry.indicatorCenterY + visualLift
                )
                let indicatorScale = 1 + (scale - 1) * 0.5
                let displayedIndicatorPosition = entry.map {
                    CGPoint(
                        x: $0.indicatorPosition.x + (targetIndicatorPosition.x - $0.indicatorPosition.x) * entryProgress,
                        y: $0.indicatorPosition.y + (targetIndicatorPosition.y - $0.indicatorPosition.y) * entryProgress
                    )
                } ?? targetIndicatorPosition
                if animatePosition {
                    animateReorderPosition(displayedIndicatorPosition, on: indicator)
                } else {
                    indicator.position = displayedIndicatorPosition
                }
                let displayedIndicatorScale = entry.map {
                    $0.indicatorScale + (indicatorScale - $0.indicatorScale) * entryProgress
                } ?? indicatorScale
                indicator.transform = CATransform3DMakeScale(displayedIndicatorScale, displayedIndicatorScale, 1)
                indicator.opacity = isRunning && !isDragHidden ? 1 : 0

                let badge = badgeLayers[index]
                let badgePosition = FavoriteShelfBadgeMetrics.position(
                    iconBottomCenter: displayedIconPosition,
                    iconWidth: FavoriteMagnificationLayout.iconSize * sizeScale,
                    iconScale: displayedScale
                )
                if animatePosition {
                    animateReorderPosition(badgePosition, on: badge)
                } else {
                    badge.position = badgePosition
                }
                let badgeScale = FavoriteShelfBadgeMetrics.scale(for: displayedScale)
                badge.transform = CATransform3DMakeScale(badgeScale, badgeScale, 1)
                badge.opacity = badgeLabels[favoriteID] == nil || isDragHidden ? 0 : 1
            }
            updateHoverLabel(at: hoveredIconTop, index: hoveredIndex)
            CATransaction.commit()
            reportMagnificationBounds(left: visibleLeft, right: visibleRight)
        }

        private func reportMagnificationBounds(left: CGFloat, right: CGFloat) {
            let contentWidth = CGFloat(favoriteIDs.count) * FavoriteMagnificationLayout.itemStep * sizeScale
                - CGFloat(favoriteIDs.filter { $0.hasPrefix("utility:separator") }.count) * FavoriteMagnificationLayout.separatorCompression * sizeScale
            let edgeInset = (FavoriteMagnificationLayout.itemStep - FavoriteMagnificationLayout.iconSize) / 2 * sizeScale
            let leading = left.isFinite ? max(0, edgeInset - left) : 0
            let trailing = right.isFinite ? max(0, right - (contentWidth - edgeInset)) : 0
            if let previous = lastReportedBounds,
               abs(previous.0 - leading) < 0.01, abs(previous.1 - trailing) < 0.01 { return }
            lastReportedBounds = (leading, trailing)
            // These are the same interpolated icon frames rendered above. The
            // bar follows them directly, without starting a second animation.
            DispatchQueue.main.async { [weak self] in
                self?.onMagnificationBoundsChange?(leading, trailing)
            }
        }

        private func updateHoverLabel(at iconTop: CGPoint?, index: Int?) {
            hoverLabelLayer.opacity = 0
            guard !isMagnificationPaused, hiddenDraggedItemID == nil, let iconTop, let index else {
                hoverLabelLayer.opacity = 0
                hoverBubble?.isHidden = true
                return
            }
            let title = favoriteNames[index]
            let fontSize = SmallBubbleMetrics.fontSize
            let viewOriginX = convert(.zero, to: window?.contentView).x
            let contentWidth = window?.contentView?.bounds.width ?? bounds.width
            if displayedHoverLabel != title || hoverLabelTextLayer.fontSize != fontSize
                || hoverLabelSizeScale != sizeScale {
                displayedHoverLabel = title
                hoverLabelSizeScale = sizeScale
                let font = NSFont.systemFont(ofSize: fontSize, weight: .regular)
                hoverLabelWidth = SmallBubbleMetrics.width(for: title, sizeScale: sizeScale)
                hoverLabelTextLayer.font = font
                hoverLabelTextLayer.fontSize = fontSize
                hoverLabelTextLayer.string = title
                let totalHeight = FavoriteMagnificationLayout.hoverLabelHeight * sizeScale
                hoverLabelLayer.bounds = CGRect(x: 0, y: 0, width: hoverLabelWidth, height: totalHeight)
                hoverLabelLayer.path = Self.hoverLabelPath(
                    width: hoverLabelWidth, height: totalHeight, scale: sizeScale)
                hoverLabelTextLayer.frame = CGRect(
                    x: 9 * sizeScale, y: 10 * sizeScale,
                    width: hoverLabelWidth - 18 * sizeScale, height: 17 * sizeScale)
            }
            let placement = SmallBubbleMetrics.placement(width: hoverLabelWidth, iconCenter: iconTop.x,
                horizontalBounds: (8 - viewOriginX)...(max(8, contentWidth - 8) - viewOriginX))
            let left = placement.left
            let arrow = placement.arrow
            if hoverBubble == nil {
                let hint = FloatingBubbleHintView(title: title, width: hoverLabelWidth, fontSize: fontSize, arrowX: arrow)
                addSubview(hint)
                hoverBubble = hint
            }
            hoverBubble?.update(title: title, width: hoverLabelWidth, fontSize: fontSize, arrowX: arrow)
            hoverBubble?.frame = CGRect(x: left, y: iconTop.y + SmallBubbleMetrics.iconGap,
                                       width: hoverLabelWidth, height: SmallBubbleMetrics.height)
            hoverBubble?.isHidden = false
        }

        private static func hoverLabelPath(width: CGFloat, height: CGFloat, scale: CGFloat) -> CGPath {
            let tailHeight = 6 * scale
            let radius = 12 * scale
            let center = width / 2
            let path = CGMutablePath()
            path.move(to: CGPoint(x: radius, y: tailHeight))
            path.addLine(to: CGPoint(x: center - 6 * scale, y: tailHeight))
            path.addLine(to: CGPoint(x: center, y: 0))
            path.addLine(to: CGPoint(x: center + 6 * scale, y: tailHeight))
            path.addLine(to: CGPoint(x: width - radius, y: tailHeight))
            path.addQuadCurve(to: CGPoint(x: width, y: tailHeight + radius),
                              control: CGPoint(x: width, y: tailHeight))
            path.addLine(to: CGPoint(x: width, y: height - radius))
            path.addQuadCurve(to: CGPoint(x: width - radius, y: height),
                              control: CGPoint(x: width, y: height))
            path.addLine(to: CGPoint(x: radius, y: height))
            path.addQuadCurve(to: CGPoint(x: 0, y: height - radius),
                              control: CGPoint(x: 0, y: height))
            path.addLine(to: CGPoint(x: 0, y: tailHeight + radius))
            path.addQuadCurve(to: CGPoint(x: radius, y: tailHeight),
                              control: CGPoint(x: 0, y: tailHeight))
            path.closeSubpath()
            return path
        }
    }
}

private struct FavoriteShortcutBadge: View {
    let label: String
    let sizeScale: CGFloat

    var body: some View {
        Text(label)
            .font(.system(size: 10 * sizeScale, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: 14 * sizeScale, height: 14 * sizeScale)
            .background(Color.accentColor, in: Circle())
            .offset(x: 3, y: -3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct FavoriteShelfButton: View {
    let item: FavoriteShelfItem
    let isRunning: Bool
    let badgeLabel: String?
    let shortcutLabel: String?
    let isMovable: Bool
    let isTransient: Bool
    let sizeScale: CGFloat
    let onOpen: () -> Void

    var body: some View {
        button
    }

    private var button: some View {
        Button(action: onOpen) {
            Color.clear
                .frame(width: 30 * sizeScale, height: 30 * sizeScale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: 30 * sizeScale, height: 30 * sizeScale)
        .contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
            if let shortcutLabel {
                FavoriteShortcutBadge(label: shortcutLabel, sizeScale: sizeScale)
            }
        }
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(isMovable
            ? "点击打开；长按或右键显示菜单；拖动可调整收藏顺序，拖出停留 0.5 秒后松手移除收藏"
            : isTransient
                ? "点击打开；长按或右键可固定到 Dock"
                : "点击打开；长按或右键显示菜单")
    }

    private var accessibilityLabel: String {
        switch item {
        case .app(let app): return "\(isTransient ? "Dock 临时" : "收藏")：\(app.applicationName)"
        case .separator: return "分隔线"
        case .trash(let isFull): return isFull ? "打开废纸篓，非空" : "打开废纸篓，空"
        case .applications: return "应用程序；点击展开列表"
        case .folder(let folder): return "打开收藏文件夹：\(folder.name)"
        case .insertionGap: return ""
        }
    }

    private var accessibilityValue: String {
        guard item.app != nil else { return "" }
        return [isRunning ? "正在运行" : "未运行", badgeLabel.map { "\($0) 条未读" }]
            .compactMap { $0 }.joined(separator: "，")
    }
}

private enum DownloadFileIcon {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for pathOrFilename: String) -> NSImage {
        let key = pathOrFilename as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: pathOrFilename)
        cache.setObject(icon, forKey: key)
        return icon
    }
}

private enum FavoriteFolderIcon {
    private static let cache = NSCache<NSString, NSImage>()

    static func image(for folder: FavoriteFolder) -> NSImage {
        let key = folder.path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let icon = NSWorkspace.shared.icon(forFile: folder.path)
        cache.setObject(icon, forKey: key)
        return icon
    }
}

private struct FavoriteApplicationIcon: View, Equatable {
    let favorite: FavoriteApp
    var size: CGFloat = 26
    var useThumbnail = false
    private static let iconCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 256
        return c
    }()
    private static let thumbnailCache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 512
        return c
    }()

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.favorite.id == rhs.favorite.id
            && lhs.favorite.bundlePath == rhs.favorite.bundlePath
            && lhs.size == rhs.size
            && lhs.useThumbnail == rhs.useThumbnail
    }

    var body: some View {
        let now = Date()
        let img = useThumbnail
            ? Self.thumbnail(for: favorite, pointSize: size, date: now)
            : Self.image(for: favorite, date: now)
        Image(nsImage: img)
            .resizable()
            .renderingMode(.original)
            .interpolation(.high)
            .frame(width: size, height: size)
    }

    fileprivate static func prewarmThumbnails(for favorites: [FavoriteApp], size: CGFloat) {
        guard !favorites.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            let now = Date()
            for app in favorites {
                _ = thumbnail(for: app, pointSize: size, date: now)
            }
        }
    }

    fileprivate static func thumbnail(for favorite: FavoriteApp, pointSize: CGFloat, date: Date) -> NSImage {
        let calendarKey = CalendarLiveIcon.isCalendar(favorite)
            ? CalendarLiveIcon.dayKey(for: date) : ""
        let px = max(16, Int((pointSize * 2).rounded()))
        let thumbKey = "\(favorite.id)|\(favorite.bundlePath ?? "")|\(calendarKey)|\(px)" as NSString
        if let cached = Self.thumbnailCache.object(forKey: thumbKey) { return cached }

        let source = image(for: favorite, date: date)
        let targetSize = NSSize(width: pointSize, height: pointSize)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return source
        }
        ctx.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.current = nsCtx
        source.draw(
            in: NSRect(x: 0, y: 0, width: CGFloat(px), height: CGFloat(px)),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()
        guard let cgImage = ctx.makeImage() else { return source }
        let rasterized = NSImage(cgImage: cgImage, size: targetSize)
        Self.thumbnailCache.setObject(rasterized, forKey: thumbKey)
        return rasterized
    }

    fileprivate static func image(for favorite: FavoriteApp, date: Date) -> NSImage {
        let calendarKey = CalendarLiveIcon.isCalendar(favorite)
            ? CalendarLiveIcon.dayKey(for: date) : ""
        let cacheKey = "\(favorite.id)|\(favorite.bundlePath ?? "")|\(calendarKey)" as NSString
        if let cached = Self.iconCache.object(forKey: cacheKey) { return cached }
        if CalendarLiveIcon.isCalendar(favorite) {
            let icon = CalendarLiveIcon.image(for: date)
            Self.iconCache.setObject(icon, forKey: cacheKey)
            return icon
        }
        let workspace = NSWorkspace.shared
        let icon: NSImage
        if let bundlePath = favorite.bundlePath, !bundlePath.isEmpty,
           FileManager.default.fileExists(atPath: bundlePath) {
            icon = workspace.icon(forFile: bundlePath)
        } else if let bundleIdentifier = favorite.bundleIdentifier,
                  let url = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            icon = workspace.icon(forFile: url.path)
        } else if let bundlePath = favorite.bundlePath, !bundlePath.isEmpty {
            icon = workspace.icon(forFile: bundlePath)
        } else {
            icon = NSImage(named: NSImage.applicationIconName)
                ?? NSImage(size: NSSize(width: 24, height: 24))
        }
        Self.iconCache.setObject(icon, forKey: cacheKey)
        return icon
    }
}
