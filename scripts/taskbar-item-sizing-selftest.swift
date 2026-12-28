import AppKit

@main
struct TaskbarItemSizingSelfTest {
    static func main() {
        precondition(TaskbarItemWidthMode(rawValue: "adaptive") == .adaptive)
        let capped = TaskbarItemSizing.adaptiveWidth(title: String(repeating: "长标题", count: 30),
            fontSize: 12, scale: 1.5, maximumWidth: 240)
        precondition(capped == 360)
        precondition(TaskbarItemSizing.adaptiveWidth(title: "微信", fontSize: 12, scale: 1,
            maximumWidth: 240) == TaskbarItemSizing.minimumAdaptiveWidth)
        let short = TaskbarItemSizing.adaptiveWidth(title: "微信", fontSize: 12, scale: 1)
        let long = TaskbarItemSizing.adaptiveWidth(title: String(repeating: "长标题", count: 30), fontSize: 12, scale: 1)
        precondition(short == 80 && long == TaskbarItemSizing.defaultFixedWidth)
        precondition(TaskbarItemSizing.adaptiveWidth(title: String(repeating: "长标题", count: 30), fontSize: 12, scale: 2) == 296)
        precondition(TaskbarItemSizing.adaptiveWidth(title: "微信", fontSize: 12, scale: 2) == 2 * short)
        precondition(TaskbarItemSizing.adaptiveWidth(title: "", fontSize: 12, scale: 1) == 80)
        precondition(TaskbarItemSizing.displayTitle("页面 - Microsoft Edge - 用户", bundleIdentifier: "com.microsoft.edgemac") == "页面")
        precondition(TaskbarItemSizing.displayTitle("页面 - 工作 - Microsoft Edge - 用户", bundleIdentifier: "com.microsoft.edgemac") == "页面 - 工作")
        precondition(TaskbarItemSizing.displayTitle("页面 - Microsoft Edge", bundleIdentifier: "com.microsoft.edgemac") == "页面")
        precondition(TaskbarItemSizing.displayTitle("Microsoft Edge", bundleIdentifier: "com.microsoft.edgemac") == "浏览器窗口")
        precondition(TaskbarItemSizing.displayTitle("文件 - Microsoft Edge", bundleIdentifier: "other") == "文件 - Microsoft Edge")
        precondition(TaskbarItemSizing.displayTitle("页面 - Google Chrome - 工作", bundleIdentifier: "com.google.Chrome") == "页面")
        precondition(TaskbarItemSizing.displayTitle("Google Chrome", bundleIdentifier: "com.google.Chrome") == "浏览器窗口")
        let frames = TaskbarItemSizing.groupFrames(widths: [[72, 220], [100], [148, 88]], spacing: 4)
        precondition(frames.count == 3)
        precondition(frames[0].minX == 0 && frames[0].maxX == 296)
        precondition(frames[1].minX == 300 && frames[1].maxX == 400)
        precondition(frames[2].minX == 404 && frames[2].maxX == 644)
        precondition(TaskbarItemSizing.groupFrames(widths: [], spacing: 4).isEmpty)
        let groups = [
            TaskbarOverflowGroup(id: "focused", windowCount: 2, expandedWidth: 300, collapsedWidth: 148,
                isAlreadyCollapsed: false, containsFocusedWindow: true),
            TaskbarOverflowGroup(id: "other", windowCount: 2, expandedWidth: 300, collapsedWidth: 148,
                isAlreadyCollapsed: false, containsFocusedWindow: false),
            TaskbarOverflowGroup(id: "single", windowCount: 1, expandedWidth: 148, collapsedWidth: 80,
                isAlreadyCollapsed: false, containsFocusedWindow: false)
        ]
        func collapsed(_ available: CGFloat, preceding: [CGFloat] = []) -> Set<String> {
            TaskbarOverflowLayout.additionalCollapsedIDs(groups: groups,
                precedingItemWidths: preceding, availableWidth: available, spacing: 4)
        }
        precondition(collapsed(0) == ["focused", "other"])
        precondition(collapsed(760).isEmpty)
        precondition(collapsed(755.75).isEmpty, "Sub-point rounding must not collapse a window group")
        precondition(collapsed(755) == ["other"])
        precondition(collapsed(700) == ["other"])
        precondition(collapsed(520) == ["focused", "other"])
        precondition(collapsed(760, preceding: [120]) == ["other"])
        precondition(TaskbarOverflowLayout.additionalCollapsedIDs(groups: [groups[2]],
            precedingItemWidths: [], availableWidth: 50, spacing: 4).isEmpty)
        let items: [TaskbarOverflowLayout.Item] = [
            .init(id: "icon", width: 30, minimum: 30, singleWindow: true),
            .init(id: "single", width: 148, minimum: 40, singleWindow: true),
            .init(id: "a", width: 148, minimum: 40, singleWindow: false),
            .init(id: "b", width: 148, minimum: 40, singleWindow: false)
        ]
        let savings = TaskbarOverflowLayout.singleWindowSavings(items)
        precondition(savings == 108)
        precondition(TaskbarOverflowLayout.additionalCollapsedIDs(groups: groups, deficit: 108 - savings).isEmpty)
        precondition(TaskbarOverflowLayout.additionalCollapsedIDs(groups: groups, deficit: 109 - savings) == ["other"])
        for budget in stride(from: 520, through: 120, by: -1) {
            let fitted = TaskbarOverflowLayout.fittedWidths(items, availableWidth: CGFloat(budget), spacing: 4)
            precondition(fitted["icon"] == 30)
            precondition(abs(fitted["single"]! - CGFloat(max(40, min(148, budget - 338)))) < 0.001)
            if budget >= 378 { precondition(fitted["a"] == 148 && fitted["b"] == 148) }
            let expected = CGFloat(max(162, min(486, budget)))
            precondition(abs(fitted.values.reduce(12, +) - expected) < 0.001)
        }
        let restored = TaskbarOverflowLayout.fittedWidths(items, availableWidth: 486, spacing: 4)
        precondition(restored["single"] == 148)
        for fixed in [true, false] {
            let marked = TaskbarItemSizing.windowWidths(title: "顺丰速运+", fontSize: 8, scale: 64.0/38,
                marked: true, bare: false, progress: false, maximum: 112, fixed: fixed)
            let scale: CGFloat = 64.0 / 38
            let titleWidth = TaskbarItemSizing.titleWidth("顺丰速运+", size: 8 * scale)
            let reserved = (8 + 19 + 7 + 8 + 10) * scale
            precondition(marked.preferred >= titleWidth + reserved)
            precondition(TaskbarItemSizing.capsuleIconSize == 19)
            let shortOverrun = TaskbarItemSizing.windowWidths(title: "一二三四五六七", fontSize: 12,
                scale: 1, marked: false, bare: false, progress: false, maximum: 120, fixed: fixed)
            precondition(shortOverrun.base == 120 && shortOverrun.preferred > 120 && shortOverrun.preferred <= 144)
        }
        let balanced = TaskbarItemSizing.balancedTitle("金龙鱼母婴旗舰店报表", width: 96, size: 12, marked: false)
        precondition(balanced == "金龙鱼母婴\n旗舰店报表")
        let longTitle = String(repeating: "很长的标题", count: 10)
        precondition(TaskbarItemSizing.balancedTitle(longTitle, width: 96, size: 12, marked: false) == longTitle)
        let extra = [TaskbarOverflowLayout.Item(id: "one", width: 120, minimum: 40, singleWindow: true, preferredWidth: 135)]
        for (budget, expected) in [(135, 135), (132, 120), (100, 100), (150, 135)] {
            precondition(TaskbarOverflowLayout.fittedWidths(extra, availableWidth: CGFloat(budget),
                spacing: 4)["one"] == CGFloat(expected))
        }
        print("TASKBAR_ITEM_SIZING_OK titles scale bounds group-geometry overflow-collapse")
    }
}
