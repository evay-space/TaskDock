import AppKit
import CoreServices
import SwiftUI

final class DockSubmenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

enum DockLoginItemsService {
    static func resolveBundleURL(for app: FavoriteApp) -> URL? {
        if let path = app.bundlePath, !path.isEmpty, FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        if let bundleID = app.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.standardizedFileURL
        }
        return nil
    }

    static func resolveBundleURL(bundleIdentifier: String?, pid: pid_t) -> URL? {
        if let running = NSRunningApplication(processIdentifier: pid),
           let url = running.bundleURL {
            return url.standardizedFileURL
        }
        if let bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return url.standardizedFileURL
        }
        return nil
    }

    static func isOpenAtLogin(bundleURL: URL) -> Bool {
        let targetPath = bundleURL.standardizedFileURL.path
        guard let list = LSSharedFileListCreate(
            nil,
            kLSSharedFileListSessionLoginItems.takeUnretainedValue(),
            nil
        )?.takeRetainedValue(),
              let items = LSSharedFileListCopySnapshot(list, nil)?.takeRetainedValue() as? [LSSharedFileListItem] else {
            return false
        }
        let flags = UInt32(kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes)
        for item in items {
            if let url = LSSharedFileListItemCopyResolvedURL(item, flags, nil)?.takeRetainedValue() as URL?,
               url.standardizedFileURL.path == targetPath {
                return true
            }
        }
        return false
    }

    static func toggleOpenAtLogin(bundleURL: URL) {
        let targetURL = bundleURL.standardizedFileURL
        let targetPath = targetURL.path
        guard let list = LSSharedFileListCreate(
            nil,
            kLSSharedFileListSessionLoginItems.takeUnretainedValue(),
            nil
        )?.takeRetainedValue(),
              let items = LSSharedFileListCopySnapshot(list, nil)?.takeRetainedValue() as? [LSSharedFileListItem] else {
            return
        }
        let flags = UInt32(kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes)
        for item in items {
            if let url = LSSharedFileListItemCopyResolvedURL(item, flags, nil)?.takeRetainedValue() as URL?,
               url.standardizedFileURL.path == targetPath {
                LSSharedFileListItemRemove(list, item)
                return
            }
        }
        _ = LSSharedFileListInsertItemURL(
            list,
            kLSSharedFileListItemLast.takeUnretainedValue(),
            nil,
            nil,
            targetURL as CFURL,
            nil,
            nil
        )
    }
}

@MainActor
final class DockSubmenuPresenter: ObservableObject {
    private var panel: DockSubmenuPanel?
    private var dismissWorkItem: DispatchWorkItem?
    @Published var activeRowIndex: Int?

    private static let horizontalOverlap: CGFloat = 8

    func isPointerInsideSubmenu() -> Bool {
        guard let panel, panel.isVisible else { return false }
        return FloatingBubbleFramedContentView.bubbleScreenFrame(for: panel).contains(NSEvent.mouseLocation)
    }

    func present(
        children: [FavoriteShelfMenuAction],
        rowIndex: Int,
        rowScreenRect: CGRect,
        parentWindowFrame: CGRect,
        onSelect: @escaping (@escaping () -> Void) -> Void
    ) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        if activeRowIndex == rowIndex, panel != nil { return }
        closeImmediate()
        activeRowIndex = rowIndex

        let normalized = DockNativeMenuListView.normalizedActions(children)
        guard !normalized.isEmpty else { return }

        let contentView = AnyView(
            DockNativeMenuListView(
                actions: normalized,
                isSubmenu: true,
                onSelect: { [weak self] action in
                    self?.closeImmediate()
                    onSelect(action)
                },
                onHoverSubmenuSurface: { [weak self] inside in
                    if inside {
                        self?.dismissWorkItem?.cancel()
                        self?.dismissWorkItem = nil
                    } else {
                        self?.scheduleClose()
                    }
                }
            )
        )

        let probe = NSHostingController(rootView: contentView)
        let visible = NSScreen.screens.first(where: { $0.frame.intersects(rowScreenRect) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let fit = probe.sizeThatFits(in: CGSize(width: 320, height: visible.height - 24))
        let width = max(164, min(fit.width, 300))
        let height = fit.height

        let parentRight = parentWindowFrame.width > 0 ? parentWindowFrame.maxX : (rowScreenRect.maxX + 5)
        let parentLeft = parentWindowFrame.width > 0 ? parentWindowFrame.minX : (rowScreenRect.minX - 5)
        let parentMinY = parentWindowFrame.height > 0 ? parentWindowFrame.minY : (visible.minY + 8)

        var x = parentRight - Self.horizontalOverlap
        if x + width > visible.maxX - 8 {
            x = max(visible.minX + 8, parentLeft + Self.horizontalOverlap - width)
        }
        let minSubmenuY = max(visible.minY + 8, parentMinY)
        let y = min(
            max(rowScreenRect.maxY - height + 5, minSubmenuY),
            visible.maxY - height - 8
        )

        let pad = FloatingBubbleFramedContentView.shadowOutset
        let logicalFrame = NSRect(x: x, y: y, width: width, height: height)
        let root = AnyView(FloatingBubbleSurface(arrowX: 30, showsArrow: false) { contentView })
        let submenuPanel = DockSubmenuPanel(
            contentRect: logicalFrame.insetBy(dx: -pad, dy: -pad),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        submenuPanel.isOpaque = false
        submenuPanel.backgroundColor = .clear
        submenuPanel.appearance = NSApp.effectiveAppearance
        submenuPanel.hasShadow = false
        submenuPanel.level = .popUpMenu + 1
        submenuPanel.isReleasedWhenClosed = false
        submenuPanel.hidesOnDeactivate = false
        submenuPanel.acceptsMouseMovedEvents = true
        submenuPanel.contentView = FloatingBubbleFramedContentView(
            rootView: root,
            bubbleSize: logicalFrame.size,
            arrowX: 30,
            showsArrow: false,
            appearance: submenuPanel.effectiveAppearance
        )
        panel = submenuPanel
        submenuPanel.orderFrontRegardless()
    }

    func scheduleClose() {
        dismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isPointerInsideSubmenu() { return }
            self.closeImmediate()
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }

    func cancelScheduledClose() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
    }

    func closeImmediate() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        activeRowIndex = nil
        if let panel {
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
    }
}

private struct MenuRowScreenGeometryReader: NSViewRepresentable {
    let onUpdate: (CGRect, CGRect) -> Void

    func makeNSView(context: Context) -> ProbeView {
        let v = ProbeView()
        v.onUpdate = onUpdate
        return v
    }

    func updateNSView(_ nsView: ProbeView, context: Context) {
        nsView.onUpdate = onUpdate
        nsView.report()
    }

    final class ProbeView: NSView {
        var onUpdate: ((CGRect, CGRect) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() {
            super.layout()
            report()
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            report()
        }
        func report() {
            guard let window else { return }
            let rectInWindow = convert(bounds, to: nil)
            onUpdate?(
                window.convertToScreen(rectInWindow),
                FloatingBubbleFramedContentView.bubbleScreenFrame(for: window)
            )
        }
    }
}

struct DockNativeMenuListView: View {
    let actions: [FavoriteShelfMenuAction]
    var isSubmenu: Bool = false
    let onSelect: (@escaping () -> Void) -> Void
    var onHoverSubmenuSurface: ((Bool) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredIndex: Int?
    @State private var optionPressed = NSEvent.modifierFlags.contains(.option)
    @State private var rowRects: [Int: CGRect] = [:]
    @State private var parentWindowFrame: CGRect = .zero
    @StateObject private var submenuPresenter = DockSubmenuPresenter()
    @State private var flagsLocalMonitor: Any?
    @State private var flagsGlobalMonitor: Any?

    /// Optical weight compensation for transparent NSHostingView panels where CoreText
    /// disables stem darkening (`CGContextSetShouldSmoothFonts`), matching native `NSContextMenuItemView`.
    private static let lightMenuNSFont: NSFont = {
        let desc = NSFont.systemFont(ofSize: 13).fontDescriptor.addingAttributes([
            .traits: [NSFontDescriptor.TraitKey.weight: CGFloat(0.16)]
        ])
        return NSFont(descriptor: desc, size: 13) ?? .systemFont(ofSize: 13)
    }()

    private static let darkMenuNSFont: NSFont = {
        let desc = NSFont.systemFont(ofSize: 13).fontDescriptor.addingAttributes([
            .traits: [NSFontDescriptor.TraitKey.weight: CGFloat(0.08)]
        ])
        return NSFont(descriptor: desc, size: 13) ?? .systemFont(ofSize: 13)
    }()

    private static let highlightedMenuNSFont: NSFont = {
        let desc = NSFont.systemFont(ofSize: 13).fontDescriptor.addingAttributes([
            .traits: [NSFontDescriptor.TraitKey.weight: CGFloat(0.12)]
        ])
        return NSFont(descriptor: desc, size: 13) ?? .systemFont(ofSize: 13)
    }()

    private static let lightMenuFont = Font(lightMenuNSFont)
    private static let darkMenuFont = Font(darkMenuNSFont)
    private static let highlightedMenuFont = Font(highlightedMenuNSFont)

    static func normalizedActions(_ raw: [FavoriteShelfMenuAction]) -> [FavoriteShelfMenuAction] {
        var result: [FavoriteShelfMenuAction] = []
        for item in raw {
            let isSep = item.title == nil && !item.isSectionHeader && item.children == nil
            if isSep {
                if result.isEmpty { continue }
                let prev = result[result.count - 1]
                if prev.title == nil && !prev.isSectionHeader && prev.children == nil { continue }
            }
            result.append(item)
        }
        while let last = result.last, last.title == nil && !last.isSectionHeader && last.children == nil {
            result.removeLast()
        }
        return result
    }

    static func preferredWidth(for actions: [FavoriteShelfMenuAction], isSubmenu: Bool = false) -> CGFloat {
        let font = lightMenuNSFont
        let hasLeadingSymbol = actions.contains { $0.symbol != nil }
        let hasSubmenu = actions.contains { $0.children != nil }
        var maxText: CGFloat = 0
        for action in actions {
            if let title = action.title {
                maxText = max(maxText, (title as NSString).size(withAttributes: [.font: font]).width)
            }
            if let alt = action.optionTitle {
                maxText = max(maxText, (alt as NSString).size(withAttributes: [.font: font]).width)
            }
        }
        let extra = (hasLeadingSymbol ? 20 : 0) + (hasSubmenu ? 18 : 0) + 32
        return min(280, max(isSubmenu ? 164 : 176, ceil(maxText + CGFloat(extra))))
    }

    private func itemForegroundColor(isHighlighted: Bool, isEnabled: Bool) -> Color {
        if isHighlighted {
            return .white
        }
        guard isEnabled else {
            return Color(nsColor: .tertiaryLabelColor)
        }
        return colorScheme == .light ? Color.black.opacity(0.96) : Color.white.opacity(0.95)
    }

    var body: some View {
        let cleanActions = Self.normalizedActions(actions)
        let hasAnyLeadingSymbol = cleanActions.contains { $0.symbol != nil }
        let width = Self.preferredWidth(for: cleanActions, isSubmenu: isSubmenu)
        let baseItemFont = colorScheme == .light ? Self.lightMenuFont : Self.darkMenuFont

        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(cleanActions.enumerated()), id: \.offset) { index, action in
                if action.isSectionHeader, let header = action.title {
                    Text(header)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                        .padding(.horizontal, hasAnyLeadingSymbol ? 27 : 10)
                        .padding(.top, index == 0 ? 4 : 6)
                        .padding(.bottom, 3)
                } else if let baseTitle = action.title {
                    let useOption = optionPressed && action.optionTitle != nil && action.optionPerform != nil
                    let displayTitle = useOption ? (action.optionTitle ?? baseTitle) : baseTitle
                    let hasChildren = (action.children?.isEmpty == false)
                    let isHighlighted = (hoveredIndex == index || submenuPresenter.activeRowIndex == index)
                        && action.isEnabled
                    let rowColor = itemForegroundColor(isHighlighted: isHighlighted, isEnabled: action.isEnabled)

                    Button {
                        guard action.isEnabled else { return }
                        if hasChildren { return }
                        let perform = useOption ? action.optionPerform : action.perform
                        guard let perform else { return }
                        submenuPresenter.closeImmediate()
                        onSelect(perform)
                    } label: {
                        HStack(spacing: 6) {
                            if hasAnyLeadingSymbol {
                                Group {
                                    if let symbol = action.symbol {
                                        Image(systemName: symbol)
                                            .font(.system(size: symbol == "diamond.fill" ? 8.5 : 11, weight: .medium))
                                    } else {
                                        Color.clear
                                    }
                                }
                                .frame(width: 14, alignment: .center)
                            }
                            Text(displayTitle)
                                .font(isHighlighted ? Self.highlightedMenuFont : baseItemFont)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 8)
                            if hasChildren {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(
                                        isHighlighted
                                            ? Color.white
                                            : (action.isEnabled
                                                ? (colorScheme == .light ? Color.black.opacity(0.85) : Color.white.opacity(0.85))
                                                : Color(nsColor: .tertiaryLabelColor))
                                    )
                            }
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .foregroundStyle(rowColor)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isHighlighted ? Color.accentColor : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .dockMenuFocusAppearance()
                    .disabled(!action.isEnabled)
                    .background(
                        MenuRowScreenGeometryReader { rect, windowFrame in
                            rowRects[index] = rect
                            parentWindowFrame = windowFrame
                        }
                    )
                    .onHover { inside in
                        if inside {
                            hoveredIndex = index
                            if let children = action.children, !children.isEmpty, action.isEnabled {
                                submenuPresenter.cancelScheduledClose()
                                let rect = rowRects[index] ?? .zero
                                submenuPresenter.present(
                                    children: children,
                                    rowIndex: index,
                                    rowScreenRect: rect,
                                    parentWindowFrame: parentWindowFrame,
                                    onSelect: onSelect
                                )
                            } else if submenuPresenter.activeRowIndex != nil,
                                      !submenuPresenter.isPointerInsideSubmenu() {
                                submenuPresenter.scheduleClose()
                            }
                        } else if hoveredIndex == index {
                            hoveredIndex = nil
                            if action.children != nil, !submenuPresenter.isPointerInsideSubmenu() {
                                submenuPresenter.scheduleClose()
                            }
                        }
                    }
                } else {
                    DockNativeMenuSeparator()
                }
            }
        }
        .padding(5)
        .frame(width: width)
        .background(
            TaskbarPointerHoverTracker { inside in
                onHoverSubmenuSurface?(inside)
            }
        )
        .onAppear {
            optionPressed = NSEvent.modifierFlags.contains(.option)
            flagsLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                optionPressed = event.modifierFlags.contains(.option)
                return event
            }
            flagsGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
                optionPressed = event.modifierFlags.contains(.option)
            }
        }
        .onDisappear {
            submenuPresenter.closeImmediate()
            if let flagsLocalMonitor { NSEvent.removeMonitor(flagsLocalMonitor) }
            if let flagsGlobalMonitor { NSEvent.removeMonitor(flagsGlobalMonitor) }
            flagsLocalMonitor = nil
            flagsGlobalMonitor = nil
        }
    }
}

/// Matches macOS 26 `NSContextMenuItemView` (`NSMenuItem.separator()`) geometry and tint:
/// 1.0pt bar, 11.0pt total row height, 16.0pt horizontal inset from outer bubble edge
/// (`5pt` container padding + `11pt` inner horizontal padding), `rgba(0,0,0,0.102)` in Aqua
/// and `rgba(1,1,1,0.141)` in DarkAqua.
struct DockNativeMenuSeparator: View {
    var horizontalInset: CGFloat = 11
    var totalHeight: CGFloat = 11
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(colorScheme == .light ? Color.black.opacity(0.105) : Color.white.opacity(0.145))
            .frame(height: 1)
            .padding(.horizontal, horizontalInset)
            .frame(height: totalHeight)
            .accessibilityHidden(true)
    }
}

@MainActor
enum DockNativeMenuBuilder {
    private static func findRunningApplication(for app: FavoriteApp) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { running in
            guard !running.isTerminated else { return false }
            if let bundleID = app.bundleIdentifier {
                return running.bundleIdentifier == bundleID
            }
            if let path = app.bundlePath {
                return running.bundleURL?.standardizedFileURL.path == URL(fileURLWithPath: path).standardizedFileURL.path
            }
            return false
        }
    }

    private static func hideOthers(except target: NSRunningApplication) {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        target.activate(options: [.activateIgnoringOtherApps])
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard app.activationPolicy == .regular,
                  app.processIdentifier != target.processIdentifier,
                  app.processIdentifier != selfPID else { continue }
            _ = app.hide()
        }
    }

    private static func windowListSection(
        windows: [WindowModel],
        onSelectWindow: @escaping (WindowModel) -> Void
    ) -> [FavoriteShelfMenuAction] {
        guard !windows.isEmpty else { return [] }
        let rows = windows.map { window -> FavoriteShelfMenuAction in
            let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? window.applicationName
                : window.title
            let symbol: String?
            if window.isFocused {
                symbol = "checkmark"
            } else if window.isMinimized {
                symbol = "diamond.fill"
            } else {
                symbol = nil
            }
            return FavoriteShelfMenuAction(
                title: title,
                symbol: symbol,
                perform: { onSelectWindow(window) }
            )
        }
        return rows + [.separator]
    }

    static func appMenu(
        app: FavoriteApp,
        appWindows: [WindowModel],
        isPinned: Bool,
        isFixedFinder: Bool,
        isSingleIcon: Bool,
        onSelectWindow: @escaping (WindowModel) -> Void,
        onOpenApp: @escaping () -> Void,
        onShowAllWindows: (() -> Void)?,
        onTogglePinned: (() -> Void)?,
        onToggleSingleIcon: @escaping () -> Void,
        onQuitApp: @escaping () -> Void,
        onPerformWindowAction: @escaping (@escaping () -> Void) -> Void
    ) -> [FavoriteShelfMenuAction] {
        if app.bundleIdentifier == "com.apple.finder" || isFixedFinder {
            return finderMenu(
                finderApp: app,
                finderWindows: appWindows,
                isSingleIcon: isSingleIcon,
                onSelectWindow: onSelectWindow,
                onOpenFinder: onOpenApp,
                onShowAllWindows: onShowAllWindows,
                onToggleSingleIcon: onToggleSingleIcon,
                onPerformWindowAction: onPerformWindowAction
            )
        }

        var actions: [FavoriteShelfMenuAction] = []
        actions += windowListSection(windows: appWindows, onSelectWindow: onSelectWindow)

        // 选项 ▸ 子菜单
        let bundleURL = DockLoginItemsService.resolveBundleURL(for: app)
        var optionChildren: [FavoriteShelfMenuAction] = []
        if let onTogglePinned {
            optionChildren.append(FavoriteShelfMenuAction(
                title: isPinned ? "从程序坞中移除" : "在程序坞中保留",
                perform: onTogglePinned
            ))
        }
        if let bundleURL {
            let openAtLogin = DockLoginItemsService.isOpenAtLogin(bundleURL: bundleURL)
            optionChildren.append(FavoriteShelfMenuAction(
                title: "登录时打开",
                symbol: openAtLogin ? "checkmark" : nil,
                perform: { DockLoginItemsService.toggleOpenAtLogin(bundleURL: bundleURL) }
            ))
            optionChildren.append(FavoriteShelfMenuAction(
                title: "在访达中显示",
                perform: {
                    onPerformWindowAction {
                        NSWorkspace.shared.activateFileViewerSelecting([bundleURL])
                    }
                }
            ))
        }
        optionChildren.append(.separator)
        optionChildren.append(FavoriteShelfMenuAction(
            title: "显示为单图标",
            symbol: isSingleIcon ? "checkmark" : nil,
            perform: onToggleSingleIcon
        ))

        actions.append(.submenu(title: "选项", children: optionChildren))
        actions.append(.separator)

        if let running = findRunningApplication(for: app) {
            actions.append(FavoriteShelfMenuAction(
                title: "显示所有窗口",
                perform: {
                    if let onShowAllWindows {
                        onShowAllWindows()
                    } else {
                        onOpenApp()
                    }
                }
            ))
            let isHidden = running.isHidden
            actions.append(FavoriteShelfMenuAction(
                title: isHidden ? "显示" : "隐藏",
                optionTitle: "隐藏其他",
                optionPerform: { hideOthers(except: running) },
                perform: {
                    if isHidden {
                        _ = running.unhide()
                        running.activate(options: [.activateIgnoringOtherApps])
                    } else {
                        _ = running.hide()
                    }
                }
            ))
            actions.append(FavoriteShelfMenuAction(
                title: "退出",
                optionTitle: "强制退出",
                optionPerform: { _ = running.forceTerminate() },
                perform: onQuitApp
            ))
        } else {
            actions.append(FavoriteShelfMenuAction(
                title: "打开",
                perform: onOpenApp
            ))
        }

        return actions
    }

    private static func finderMenu(
        finderApp: FavoriteApp,
        finderWindows: [WindowModel],
        isSingleIcon: Bool,
        onSelectWindow: @escaping (WindowModel) -> Void,
        onOpenFinder: @escaping () -> Void,
        onShowAllWindows: (() -> Void)?,
        onToggleSingleIcon: @escaping () -> Void,
        onPerformWindowAction: @escaping (@escaping () -> Void) -> Void
    ) -> [FavoriteShelfMenuAction] {
        var actions: [FavoriteShelfMenuAction] = []
        actions += windowListSection(windows: finderWindows, onSelectWindow: onSelectWindow)

        actions.append(FavoriteShelfMenuAction(
            title: "新建访达窗口",
            perform: {
                onPerformWindowAction {
                    NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
                }
            }
        ))

        let sidebarFavorites = FinderSidebarFavoritesService.favorites()
        if !sidebarFavorites.isEmpty {
            actions.append(.separator)
            for entry in sidebarFavorites {
                actions.append(FavoriteShelfMenuAction(
                    title: entry.url == nil ? "\(entry.name)（不可用）" : entry.name,
                    isEnabled: entry.url != nil,
                    perform: {
                        if let url = entry.url {
                            onPerformWindowAction { NSWorkspace.shared.open(url) }
                        }
                    }
                ))
            }
        }

        actions.append(.separator)
        actions.append(.submenu(title: "选项", children: [
            FavoriteShelfMenuAction(
                title: "显示为单图标",
                symbol: isSingleIcon ? "checkmark" : nil,
                perform: onToggleSingleIcon
            )
        ]))
        actions.append(.separator)

        actions.append(FavoriteShelfMenuAction(
            title: "显示所有窗口",
            perform: {
                if let onShowAllWindows {
                    onShowAllWindows()
                } else {
                    onOpenFinder()
                }
            }
        ))

        if let running = findRunningApplication(for: finderApp) {
            let isHidden = running.isHidden
            actions.append(FavoriteShelfMenuAction(
                title: isHidden ? "显示" : "隐藏",
                optionTitle: "隐藏其他",
                optionPerform: { hideOthers(except: running) },
                perform: {
                    if isHidden {
                        _ = running.unhide()
                        running.activate(options: [.activateIgnoringOtherApps])
                    } else {
                        _ = running.hide()
                    }
                }
            ))
            actions.append(FavoriteShelfMenuAction(
                title: "重新开启",
                perform: {
                    _ = running.terminate()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        onOpenFinder()
                    }
                }
            ))
        }

        return actions
    }

    static func taskWindowMenu(
        window: WindowModel,
        groupWindows: [WindowModel],
        isCollapsedGroup: Bool,
        isPinned: Bool,
        isSingleIcon: Bool,
        onSelectWindow: @escaping (WindowModel) -> Void,
        onTogglePinned: @escaping () -> Void,
        onToggleSingleIcon: @escaping () -> Void,
        onBlockWindowType: @escaping () -> Void,
        onShowAllWindows: @escaping () -> Void,
        onCloseWindowOrGroup: @escaping () -> Void,
        onQuitApp: @escaping () -> Void,
        onPerformWindowAction: @escaping (@escaping () -> Void) -> Void
    ) -> [FavoriteShelfMenuAction] {
        var actions: [FavoriteShelfMenuAction] = []
        if isCollapsedGroup && groupWindows.count > 1 {
            actions += windowListSection(windows: groupWindows, onSelectWindow: onSelectWindow)
        }

        if !window.isTrashWindow {
            var optionChildren: [FavoriteShelfMenuAction] = [
                FavoriteShelfMenuAction(
                    title: isPinned ? "从程序坞中移除" : "在程序坞中保留",
                    perform: onTogglePinned
                )
            ]
            if let bundleURL = DockLoginItemsService.resolveBundleURL(
                bundleIdentifier: window.bundleIdentifier,
                pid: window.pid
            ) {
                let openAtLogin = DockLoginItemsService.isOpenAtLogin(bundleURL: bundleURL)
                optionChildren.append(FavoriteShelfMenuAction(
                    title: "登录时打开",
                    symbol: openAtLogin ? "checkmark" : nil,
                    perform: { DockLoginItemsService.toggleOpenAtLogin(bundleURL: bundleURL) }
                ))
                optionChildren.append(FavoriteShelfMenuAction(
                    title: "在访达中显示",
                    perform: {
                        onPerformWindowAction {
                            NSWorkspace.shared.activateFileViewerSelecting([bundleURL])
                        }
                    }
                ))
            }
            optionChildren.append(.separator)
            optionChildren.append(FavoriteShelfMenuAction(
                title: "显示为单图标",
                symbol: isSingleIcon ? "checkmark" : nil,
                perform: onToggleSingleIcon
            ))
            optionChildren.append(FavoriteShelfMenuAction(
                title: "屏蔽此类窗口",
                perform: onBlockWindowType
            ))
            actions.append(.submenu(title: "选项", children: optionChildren))
            actions.append(.separator)
        }

        actions.append(FavoriteShelfMenuAction(title: "显示所有窗口", perform: onShowAllWindows))

        if let running = NSRunningApplication(processIdentifier: window.pid), !running.isTerminated {
            let isHidden = running.isHidden
            actions.append(FavoriteShelfMenuAction(
                title: isHidden ? "显示" : "隐藏",
                optionTitle: "隐藏其他",
                optionPerform: { hideOthers(except: running) },
                perform: {
                    if isHidden {
                        _ = running.unhide()
                        running.activate(options: [.activateIgnoringOtherApps])
                    } else {
                        _ = running.hide()
                    }
                }
            ))
            actions.append(FavoriteShelfMenuAction(
                title: isCollapsedGroup ? "关闭所有窗口" : "关闭窗口",
                perform: onCloseWindowOrGroup
            ))
            if window.bundleIdentifier != "com.apple.finder" && !window.isTrashWindow {
                actions.append(FavoriteShelfMenuAction(
                    title: "退出",
                    optionTitle: "强制退出",
                    optionPerform: { _ = running.forceTerminate() },
                    perform: onQuitApp
                ))
            }
        } else {
            actions.append(FavoriteShelfMenuAction(
                title: isCollapsedGroup ? "关闭所有窗口" : "关闭窗口",
                perform: onCloseWindowOrGroup
            ))
        }

        return actions
    }

    static func applicationsMenu(
        currentHoverBehavior: String,
        onSetHoverBehavior: @escaping (String) -> Void,
        onOpenApplicationsFolder: @escaping () -> Void
    ) -> [FavoriteShelfMenuAction] {
        let isAutoOpen = currentHoverBehavior == RecentAppHoverBehavior.programList.rawValue
        return [
            .sectionHeader("悬停显示方式"),
            FavoriteShelfMenuAction(
                title: "名称气泡（点击展开）",
                symbol: !isAutoOpen ? "checkmark" : nil,
                perform: { onSetHoverBehavior(RecentAppHoverBehavior.nameBubble.rawValue) }
            ),
            FavoriteShelfMenuAction(
                title: "自动展开程序列表",
                symbol: isAutoOpen ? "checkmark" : nil,
                perform: { onSetHoverBehavior(RecentAppHoverBehavior.programList.rawValue) }
            ),
            .separator,
            FavoriteShelfMenuAction(
                title: "打开“应用程序”",
                perform: onOpenApplicationsFolder
            )
        ]
    }

    static func trashMenu(
        isFull: Bool,
        trashWindow: WindowModel?,
        onSelectWindow: @escaping (WindowModel) -> Void,
        onOpen: @escaping () -> Void,
        onRestoreLatest: @escaping () -> Void,
        onEmpty: @escaping () -> Void
    ) -> [FavoriteShelfMenuAction] {
        var actions: [FavoriteShelfMenuAction] = []
        if let trashWindow {
            actions += windowListSection(windows: [trashWindow], onSelectWindow: onSelectWindow)
        }
        actions.append(FavoriteShelfMenuAction(title: "打开", perform: onOpen))
        actions.append(.separator)
        actions.append(FavoriteShelfMenuAction(
            title: "恢复上一次删除文件",
            isEnabled: isFull,
            perform: onRestoreLatest
        ))
        actions.append(FavoriteShelfMenuAction(
            title: "清倒废纸篓",
            isEnabled: isFull,
            perform: onEmpty
        ))
        return actions
    }
}
