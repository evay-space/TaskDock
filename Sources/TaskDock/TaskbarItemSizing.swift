import AppKit

enum TaskbarItemWidthMode: String, CaseIterable, Identifiable {
    case fixed, adaptive
    var id: String { rawValue }
    var label: String { self == .fixed ? "固定长度" : "自适应长度" }
}

enum TaskbarItemSizing {
    static let capsuleIconSize: CGFloat = 19
    static let cornerBadgeScale: CGFloat = 0.42
    static func badgeBorder(_ diameter: CGFloat) -> CGFloat { max(0.75, diameter * 0.085) }
    static let defaultFixedWidth: CGFloat = 148
    static let minimumAdaptiveWidth: CGFloat = 80
    static let maximumWidthRange: ClosedRange<CGFloat> = 80...320

    static func displayTitle(_ title: String, bundleIdentifier: String?) -> String {
        let appName: String
        switch bundleIdentifier {
        case "com.tencent.xinWeChat":
            return title.replacingOccurrences(of: #"^语音聊天(?=\s*[-－–—]\s*.+)"#,
                                              with: "语音", options: .regularExpression)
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

    // Reserve space for the icon, padding and gap. Avatar and connection lights
    // are overlays, whereas the mini program symbol is inline.
    static func titleInsets(fontSize: CGFloat, scale: CGFloat, marked: Bool, bare: Bool,
                            progress: Bool) -> CGFloat {
        let chrome: CGFloat = bare ? 41 : capsuleIconSize + 8 + 7 + 8
        return (chrome + 2 + (marked ? fontSize * 1.25 : 0) + (progress ? 35 : 0)) * scale
    }

    static func titleWidth(_ text: String, size: CGFloat) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: .semibold)]).width)
    }

    static func windowWidths(title: String, fontSize: CGFloat, scale: CGFloat, marked: Bool,
                             bare: Bool, progress: Bool, maximum: CGFloat,
                             fixed: Bool) -> (base: CGFloat, preferred: CGFloat) {
        let limit = maximum * scale
        let size = fontSize * scale
        let text = titleWidth(title, size: size)
        let natural = ceil(text + titleInsets(fontSize: fontSize, scale: scale, marked: marked,
                                            bare: bare, progress: progress))
        let base = fixed ? limit : min(limit, max(minimumAdaptiveWidth * scale, natural))
        guard natural > limit, natural <= limit * 1.2, natural - limit <= 2 * size + 1 else {
            return (base, base)
        }
        return (base, natural)
    }

    private static let lineCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 512
        return cache
    }()

    static func balancedTitle(_ title: String, width: CGFloat, size: CGFloat, marked: Bool) -> String {
        guard width > size, !title.contains("\n"), title.utf8.count <= 512 else { return title }
        let key = "\(size):\(floor(width)):\(marked):\(title)" as NSString
        if let saved = lineCache.object(forKey: key) { return saved as String }
        let result = splitTitle(title, width: floor(width), size: size, marked: marked)
        lineCache.setObject(result as NSString, forKey: key)
        return result
    }

    private static func splitTitle(_ title: String, width: CGFloat, size: CGFloat, marked: Bool) -> String {
        let prefixWidth = marked ? size * 1.25 : 0
        let total = titleWidth(title, size: size) + prefixWidth
        guard total > width, total <= width * 2 + size else { return title }
        var best = title
        var score = CGFloat.infinity
        for index in title.indices.dropFirst() {
            let before = title[title.index(before: index)]
            let after = title[index]
            if "+，。！？、：；)]】，.!?:;%".contains(after) || "（【([".contains(before) { continue }
            if before.isASCII && after.isASCII && (before.isLetter || before.isNumber)
                && (after.isLetter || after.isNumber) { continue }
            let first = title[..<index].trimmingCharacters(in: .whitespaces)
            let second = title[index...].trimmingCharacters(in: .whitespaces)
            if first.isEmpty || second.isEmpty { continue }
            let left = titleWidth(first, size: size) + prefixWidth
            if left > width { break }
            let right = titleWidth(second, size: size)
            let difference = abs(left - right)
            if right <= width && difference < score {
                score = difference
                best = first + "\n" + second
            }
        }
        return best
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

    struct Item {
        let id: String
        let width: CGFloat
        let minimum: CGFloat
        let singleWindow: Bool

        var preferredWidth: CGFloat? = nil

        var capacity: CGFloat { max(0, width - minimum) }
    }

    // Reserve the room recoverable from single windows before deciding to fold a group.
    static func singleWindowSavings(_ items: [Item]) -> CGFloat {
        items.reduce(0) { $0 + ($1.singleWindow ? $1.capacity : 0) }
    }

    static func fittedWidths(_ items: [Item], availableWidth: CGFloat, spacing: CGFloat) -> [String: CGFloat] {
        var widths = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.width) })
        var excess = items.reduce(0) { $0 + $1.width }
            + CGFloat(max(0, items.count - 1)) * spacing - availableWidth
        // Only grant whole single-line extensions, never shrink another item to fund one.
        if excess < 0 {
            for item in items {
                guard let preferred = item.preferredWidth, preferred > item.width,
                      preferred - item.width <= -excess + fitTolerance else { continue }
                widths[item.id] = preferred
                excess += preferred - item.width
            }
        }
        for single in [true, false] where excess > fitTolerance {
            let candidates = items.filter { $0.singleWindow == single && $0.capacity > 0 }
            let capacity = candidates.reduce(0) { $0 + $1.capacity }
            guard capacity > 0 else { continue }
            let fraction = min(1, excess / capacity)
            for item in candidates {
                widths[item.id] = item.width - fraction * item.capacity
            }
            excess -= capacity * fraction
        }
        return widths
    }

    static func additionalCollapsedIDs(
        groups: [TaskbarOverflowGroup], precedingItemWidths: [CGFloat],
        availableWidth: CGFloat, spacing: CGFloat, leadingPadding: CGFloat = 0
    ) -> Set<String> {
        guard availableWidth.isFinite else { return [] }
        let itemCount = groups.count + precedingItemWidths.count
        let requiredWidth = leadingPadding + precedingItemWidths.reduce(0, +)
            + groups.reduce(0) { $0 + ($1.isAlreadyCollapsed ? $1.collapsedWidth : $1.expandedWidth) }
            + CGFloat(max(itemCount - 1, 0)) * spacing
        return additionalCollapsedIDs(groups: groups, deficit: requiredWidth - availableWidth)
    }

    static func additionalCollapsedIDs(groups: [TaskbarOverflowGroup], deficit: CGFloat) -> Set<String> {
        guard deficit > fitTolerance else { return [] }
        var remaining = deficit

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
            remaining -= candidate.element.expandedWidth - candidate.element.collapsedWidth
            if remaining <= fitTolerance { break }
        }
        return collapsed
    }
}
