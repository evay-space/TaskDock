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
        print("TASKBAR_ITEM_SIZING_OK titles scale bounds group-geometry overflow-collapse")
    }
}
