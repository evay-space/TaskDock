import CoreGraphics

enum WindowMenuLayout: CaseIterable {
    case left, maximize, right, center

    var label: String {
        switch self {
        case .left: return "左半屏"
        case .maximize: return "最大化"
        case .right: return "右半屏"
        case .center: return "居中"
        }
    }

    var symbol: String {
        switch self {
        case .left: return "rectangle.lefthalf.filled"
        case .maximize: return "arrow.up.left.and.arrow.down.right"
        case .right: return "rectangle.righthalf.filled"
        case .center: return "rectangle.center.inset.filled"
        }
    }

    func target(window: CGRect, available: CGRect) -> CGRect {
        let half = floor(available.width / 2)
        switch self {
        case .left:
            return CGRect(x: available.minX, y: available.minY, width: half, height: available.height)
        case .right:
            return CGRect(x: available.minX + half, y: available.minY,
                          width: available.width - half, height: available.height)
        case .maximize:
            return available
        case .center:
            let width = min(window.width, available.width)
            let height = min(window.height, available.height)
            return CGRect(x: floor(available.midX - width / 2), y: floor(available.midY - height / 2),
                          width: width, height: height)
        }
    }

    static func workArea(visible: CGRect, desktopTop: CGFloat, barTop: CGFloat?) -> CGRect {
        let bottom = max(visible.minY, barTop ?? visible.minY)
        return CGRect(x: visible.minX, y: desktopTop - visible.maxY,
                      width: visible.width, height: max(0, visible.maxY - bottom))
    }
}

/// Only a move of a TaskDock-arranged window should undo its tiled size.
struct WindowMenuPlacement {
    let original: CGRect
    let arranged: CGRect
    let layout: WindowMenuLayout

    func canStart(at point: CGPoint) -> Bool {
        layout != .center && arranged.size != original.size &&
            arranged.contains(point) && point.y - arranged.minY <= 96
    }

    func draggedFrame(from start: CGPoint, to end: CGPoint, current: CGRect, available: CGRect) -> CGRect? {
        guard canStart(at: start), !available.isEmpty,
              abs(current.width - arranged.width) <= 1, abs(current.height - arranged.height) <= 1 else { return nil }
        let dx = current.minX - arranged.minX
        let dy = current.minY - arranged.minY
        // macOS can clamp a full-height window to the screen or nudge it at an edge.
        // Require motion in the drag direction, not equal pointer and window travel.
        func follows(_ movement: CGFloat, _ pointer: CGFloat) -> Bool {
            abs(pointer) >= 6 && abs(movement) >= 6 && movement.sign == pointer.sign
                && abs(movement) <= abs(pointer) + 16
        }
        guard follows(dx, end.x - start.x) || follows(dy, end.y - start.y) else { return nil }
        let width = min(original.width, available.width)
        let height = min(original.height, available.height)
        let x = end.x - (start.x - arranged.minX) / arranged.width * width
        let y = end.y - min(start.y - arranged.minY, height)
        return CGRect(x: min(max(x.rounded(), available.minX), available.maxX - width),
                      y: min(max(y.rounded(), available.minY), available.maxY - height),
                      width: width, height: height)
    }
}
