import AppKit

enum TaskbarItemWidthMode: String, CaseIterable, Identifiable {
    case fixed, adaptive
    var id: String { rawValue }
    var label: String { self == .fixed ? "固定长度" : "自适应长度" }
}

enum TaskbarItemSizing {
    static let defaultFixedWidth: CGFloat = 148
    static let minimumAdaptiveWidth: CGFloat = 80
    static let maximumWidthRange: ClosedRange<CGFloat> = 80...320

    static func displayTitle(_ title: String, bundleIdentifier: String?) -> String {
        let appName: String
        switch bundleIdentifier {
        case "com.microsoft.edgemac": appName = "Microsoft Edge"
        case "com.google.Chrome": appName = "Google Chrome"
        default: return title
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.compare(appName, options: .caseInsensitive) == .orderedSame { return "浏览器窗口" }
        guard let range = title.range(of: " - \(appName)", options: [.backwards, .caseInsensitive]) else { return title }
        let page = String(title[..<range.lowerBound])
        let suffix = String(title[range.upperBound...])
        guard !page.isEmpty, suffix.isEmpty || suffix.hasPrefix(" - ") else { return title }
        return page
    }

    static func adaptiveWidth(title: String, fontSize: CGFloat, scale: CGFloat,
                              maximumWidth: CGFloat = defaultFixedWidth,
                              horizontalChrome: CGFloat = 48) -> CGFloat {
        let font = NSFont.systemFont(ofSize: fontSize * scale, weight: .medium)
        let textWidth = (title as NSString).size(withAttributes: [.font: font]).width
        // Icon, text gap, horizontal padding, and a little rounding clearance.
        return min(maximumWidth * scale, max(minimumAdaptiveWidth * scale, ceil(textWidth + horizontalChrome * scale)))
    }

    static func downloadGroupTitle(_ count: Int) -> String { "下载  \(count)项" }

    static func downloadGroupWidth(count: Int, fontSize: CGFloat, scale: CGFloat) -> CGFloat {
        let font = NSFont.systemFont(ofSize: max(9.5, fontSize) * scale, weight: .medium)
        let title = downloadGroupTitle(count) as NSString
        let horizontalChrome: CGFloat = 21 + 14 + 2 * 5 + 2 * 9
        return ceil(title.size(withAttributes: [.font: font]).width + horizontalChrome * scale)
    }

    static func downloadWidth(title: String, isComplete: Bool, mode: TaskbarItemWidthMode,
                              fontSize: CGFloat, scale: CGFloat) -> CGFloat {
        let width = mode == .fixed ? defaultFixedWidth * scale
            : adaptiveWidth(title: title, fontSize: fontSize, scale: scale, horizontalChrome: 45)
        return isComplete ? max(width, 158 * scale) : width
    }

    static func groupFrames(widths: [[CGFloat]], spacing: CGFloat) -> [(minX: CGFloat, maxX: CGFloat)] {
        var x: CGFloat = 0
        return widths.map { items in
            let start = x
            let width = items.reduce(0, +) + CGFloat(max(0, items.count - 1)) * spacing
            x += width + spacing
            return (start, start + width)
        }
    }
}

struct TaskbarOverflowGroup {
    let id: String
    let windowCount: Int
    let expandedWidth: CGFloat
    let collapsedWidth: CGFloat
    let isAlreadyCollapsed: Bool
    let containsFocusedWindow: Bool
}

enum TaskbarOverflowLayout {
    static let fitTolerance: CGFloat = 0.5

    static func additionalCollapsedIDs(
        groups: [TaskbarOverflowGroup], precedingItemWidths: [CGFloat],
        availableWidth: CGFloat, spacing: CGFloat, leadingPadding: CGFloat = 0
    ) -> Set<String> {
        guard availableWidth.isFinite else { return [] }
        let itemCount = groups.count + precedingItemWidths.count
        var requiredWidth = leadingPadding + precedingItemWidths.reduce(0, +)
            + groups.reduce(0) { $0 + ($1.isAlreadyCollapsed ? $1.collapsedWidth : $1.expandedWidth) }
            + CGFloat(max(itemCount - 1, 0)) * spacing
        guard requiredWidth > availableWidth + fitTolerance else { return [] }

        let candidates = groups.enumerated().filter {
            $0.element.windowCount > 1 && !$0.element.isAlreadyCollapsed
                && $0.element.collapsedWidth < $0.element.expandedWidth
        }.sorted { lhs, rhs in
            if lhs.element.containsFocusedWindow != rhs.element.containsFocusedWindow {
                return !lhs.element.containsFocusedWindow
            }
            let lhsSaving = lhs.element.expandedWidth - lhs.element.collapsedWidth
            let rhsSaving = rhs.element.expandedWidth - rhs.element.collapsedWidth
            return lhsSaving == rhsSaving ? lhs.offset < rhs.offset : lhsSaving > rhsSaving
        }
        var collapsed = Set<String>()
        for candidate in candidates {
            collapsed.insert(candidate.element.id)
            requiredWidth -= candidate.element.expandedWidth - candidate.element.collapsedWidth
            if requiredWidth <= availableWidth + fitTolerance { break }
        }
        return collapsed
    }
}
