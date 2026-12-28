import AppKit
import SwiftUI

final class DockSubmenuPanel: NSPanel {
    override var canBecomeKey: Bool { true }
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
    @State private var rowRects: [Int: CGRect] = [:]
    @State private var parentWindowFrame: CGRect = .zero
    @StateObject private var submenuPresenter = DockSubmenuPresenter()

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

        }
        let extra = (hasLeadingSymbol ? 20 : 0) + (hasSubmenu ? 18 : 0) + 32
        let minimum = actions.contains { !$0.quickActions.isEmpty } ? 242 : (isSubmenu ? 164 : 192)
        return min(280, max(CGFloat(minimum), ceil(maxText + CGFloat(extra))))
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

        let rows = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(cleanActions.enumerated()), id: \.offset) { index, action in
                if !action.quickActions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Array(action.quickActions.enumerated()), id: \.offset) { _, item in
                            WindowLayoutButton(action: item) {
                                submenuPresenter.closeImmediate()
                                if let perform = item.perform { onSelect(perform) }
                            }
                        }
                    }
                    .padding(.horizontal, 4).padding(.vertical, 5)
                    .onHover { if $0 { hoveredIndex = nil; submenuPresenter.scheduleClose() } }
                } else if action.isSectionHeader, let header = action.title {
                    Text(header)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 10)
                        .padding(.top, index == 0 ? 4 : 6)
                        .padding(.bottom, 3)
                } else if let baseTitle = action.title {
                    let hasChildren = (action.children?.isEmpty == false)
                    let isHighlighted = (hoveredIndex == index || submenuPresenter.activeRowIndex == index)
                        && action.isEnabled
                    let rowColor = itemForegroundColor(isHighlighted: isHighlighted, isEnabled: action.isEnabled)

                    Button {
                        guard action.isEnabled else { return }
                        if hasChildren { return }
                        guard let perform = action.perform else { return }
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
                            Text(baseTitle)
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
        Group {
            if isSubmenu && cleanActions.count > 12 {
                ScrollView { rows.padding(.trailing, 10) }.frame(height: 312)
            } else {
                rows
            }
        }
        .padding(5)
        .frame(width: width)
        .background(
            TaskbarPointerHoverTracker { inside in
                onHoverSubmenuSurface?(inside)
            }
        )
        .onDisappear { submenuPresenter.closeImmediate() }
    }
}

private struct WindowLayoutButton: View {
    let action: FavoriteShelfMenuAction
    let select: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: select) {
            VStack(spacing: 4) {
                Image(systemName: action.symbol ?? "rectangle")
                    .font(.system(size: 15, weight: .medium)).frame(height: 17)
                Text(action.title ?? "").font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity).frame(height: 47)
            .foregroundStyle(hovered ? Color.white : Color.primary)
            .background(hovered ? Color.accentColor : Color.primary.opacity(0.065),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dockMenuFocusAppearance()
        .onHover { hovered = $0 }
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
            .fill(colorScheme == .light ? Color.black.opacity(0.22) : Color.white.opacity(0.20))
            .frame(height: 1)
            .padding(.horizontal, horizontalInset)
            .frame(height: totalHeight)
            .accessibilityHidden(true)
    }
}

enum WindowMenuCommand {
    case activate(WindowModel)
    case minimize([WindowModel])
    case show([WindowModel])
    case arrange(WindowModel, WindowMenuLayout)
    case restoreFrame(WindowModel)
}

@MainActor
enum TaskDockMenuBuilder {
    typealias Item = FavoriteShelfMenuAction

    static func windowMenu(
        app: FavoriteApp, windows: [WindowModel], target: WindowModel?, appIcon: Bool,
        isRunning: Bool, isPinned: Bool, isSingleIcon: Bool,
        restorable: Set<String>,
        onCommand: @escaping (WindowMenuCommand) -> Void,
        onOpen: @escaping () -> Void, onTogglePinned: @escaping () -> Void,
        onToggleSingleIcon: @escaping () -> Void, onClose: @escaping () -> Void,
        onQuit: @escaping () -> Void, onPerform: @escaping (@escaping () -> Void) -> Void
    ) -> [Item] {
        let finder = app.bundleIdentifier == "com.apple.finder"
        let actual = windows.filter { !$0.id.hasSuffix("-hidden-app") }
        let selected = target.flatMap { w in actual.first { $0.id == w.id } }
        let subject = selected ?? (actual.count == 1 ? actual.first : nil)
        let title = subject?.taskbarDisplayTitle ?? ""
        let header = !appIcon && !title.isEmpty ? title
            : app.applicationName + (actual.count > 1 ? " · \(actual.count) 个窗口" : "")
        var items: [Item] = [.sectionHeader(header)]
        if let subject {
            let layouts = WindowMenuLayout.allCases.map { layout in
                Item(title: layout.label, symbol: layout.symbol, perform: { onCommand(.arrange(subject, layout)) })
            }
            items.append(Item(title: "窗口布局", quickActions: layouts, perform: nil))
            if restorable.contains(subject.nativeWindowID) {
                items.append(Item(title: "还原大小和位置", symbol: "arrow.uturn.backward",
                                  perform: { onCommand(.restoreFrame(subject)) }))
            }
            if subject.isMinimized || subject.isAppHidden || !subject.isFocused {
                items.append(Item(title: subject.isMinimized || subject.isAppHidden ? "恢复窗口" : "切换到此窗口",
                                  symbol: "macwindow", perform: { onCommand(.activate(subject)) }))
            }
            if !subject.isMinimized && !subject.isAppHidden {
                items.append(Item(title: "最小化窗口", symbol: "minus.rectangle",
                                  perform: { onCommand(.minimize([subject])) }))
            }
            let others = actual.filter { $0.nativeWindowID != subject.nativeWindowID && !$0.isMinimized && !$0.isAppHidden }
            if !others.isEmpty {
                items.append(Item(title: "最小化同应用其他窗口", symbol: "rectangle.on.rectangle",
                                  perform: { onCommand(.minimize(others)) }))
            }
        } else if actual.isEmpty && !finder {
            items.append(Item(title: isRunning ? "打开主窗口" : "打开应用", symbol: "arrow.up.forward.app", perform: onOpen))
        }
        if appIcon && app.id == WindowModel.weChatKey && !actual.contains(where: { $0.minimalGroupKey == app.id }) && !actual.isEmpty {
            items.append(Item(title: "打开微信主窗口", symbol: "macwindow", perform: onOpen))
        }
        if actual.count > 1 {
            let choices = actual.map { window in
                Item(title: window.taskbarDisplayTitle.isEmpty ? window.applicationName : window.taskbarDisplayTitle,
                     symbol: window.isFocused ? "checkmark" : (window.isMinimized ? "minus.rectangle" : "macwindow"),
                     perform: { onCommand(.activate(window)) })
            }
            items.append(Item(title: "切换窗口（\(actual.count)）", symbol: "square.stack", children: choices, perform: nil))
            if selected == nil {
                let visible = actual.filter { !$0.isMinimized && !$0.isAppHidden }
                if !visible.isEmpty {
                    items.append(Item(title: "全部最小化", symbol: "minus.rectangle",
                                      perform: { onCommand(.minimize(visible)) }))
                }
                items.append(Item(title: "全部显示", symbol: "rectangle.stack", perform: { onCommand(.show(actual)) }))
            }
        }
        if finder && appIcon {
            items.append(Item(title: "打开个人文件夹", symbol: "house", perform: {
                onPerform { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) }
            }))
            let folders = FinderSidebarFavoritesService.favorites().compactMap { entry -> Item? in
                guard let url = entry.url else { return nil }
                return Item(title: entry.name, symbol: "folder", perform: { onPerform { NSWorkspace.shared.open(url) } })
            }
            if !folders.isEmpty {
                items.append(Item(title: "访达收藏夹", symbol: "folder", children: folders, perform: nil))
            }
        }
        items.append(.separator)
        if !finder {
            items.append(Item(title: isPinned ? "取消收藏" : "加入任务栏收藏", symbol: isPinned ? "star.fill" : "star",
                              perform: onTogglePinned))
        }
        let auxiliary = !appIcon && actual.first?.minimalGroupKey == WindowModel.weChatAuxiliaryKey
        if !auxiliary && !windows.contains(where: \.isUURemoteSession) {
            items.append(Item(title: isSingleIcon ? "取消单图标显示" : "显示为单图标",
                              symbol: isSingleIcon ? "checkmark.square" : "square", perform: onToggleSingleIcon))
        }
        items.append(.separator)
        if !actual.isEmpty && (!appIcon || subject != nil) {
            let closeTitle = subject?.finderTab != nil ? "关闭此标签页" : (subject == nil ? "关闭该窗口组" : "关闭此窗口")
            items.append(Item(title: closeTitle, symbol: "xmark.rectangle", perform: onClose))
        }
        if appIcon && isRunning && !finder {
            items.append(Item(title: "退出 " + app.applicationName, symbol: "power", perform: onQuit))
        }
        return items
    }

    static func applicationsMenu(
        onOpenApplicationsFolder: @escaping () -> Void
    ) -> [FavoriteShelfMenuAction] {
        [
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
            actions.append(Item(title: trashWindow.title, symbol: "macwindow", perform: { onSelectWindow(trashWindow) }))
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
