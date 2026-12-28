import CoreGraphics

@main
struct WindowMenuLayoutSelfTest {
    static func main() {
        let original = CGRect(x: 100, y: 218, width: 340, height: 232)
        let main = WindowMenuLayout.workArea(visible: CGRect(x: 0, y: 0, width: 1680, height: 1020),
                                             desktopTop: 1050, barTop: 65)
        precondition(main == CGRect(x: 0, y: 30, width: 1680, height: 955))
        let other = WindowMenuLayout.workArea(visible: CGRect(x: -1491, y: 80, width: 1491, height: 1100),
                                              desktopTop: 1050, barTop: nil)
        precondition(other == CGRect(x: -1491, y: -130, width: 1491, height: 1100))
        for area in [main, other] {
            let left = WindowMenuLayout.left.target(window: original, available: area)
            let right = WindowMenuLayout.right.target(window: original, available: area)
            precondition(left.maxX == right.minX && left.union(right) == area)
            precondition(abs(left.width - right.width) <= 1)
            precondition(WindowMenuLayout.maximize.target(window: original, available: area) == area)
            let center = WindowMenuLayout.center.target(window: original, available: area)
            precondition(center.size == original.size && abs(area.midX - center.midX) < 1
                         && abs(area.midY - center.midY) < 1)
            precondition(WindowMenuLayout.center.target(window: area.insetBy(dx: -50, dy: -50), available: area) == area)
        }
        let visible = CGRect(x: 0, y: 95, width: 1680, height: 925)
        precondition(WindowMenuLayout.workArea(visible: visible, desktopTop: 1050, barTop: 65).height == 925)
        let tiled = WindowMenuPlacement(original: original, arranged: main, layout: .maximize)
        let grab = CGPoint(x: 1260, y: 46)
        let drop = CGPoint(x: 1080, y: 216)
        let clamped = main.offsetBy(dx: -186, dy: 65)
        precondition(tiled.draggedFrame(from: grab, to: drop, current: clamped, available: main)
                     == CGRect(x: 825, y: 200, width: 340, height: 232))
        precondition(tiled.draggedFrame(from: grab, to: drop, current: main, available: main) == nil)
        precondition(tiled.draggedFrame(from: grab, to: drop, current: clamped.insetBy(dx: 12, dy: 0), available: main) == nil)
        precondition(tiled.draggedFrame(from: grab, to: grab, current: clamped, available: main) == nil)
        precondition(tiled.draggedFrame(from: grab, to: CGPoint(x: 1260, y: 700),
                                        current: main.offsetBy(dx: 0, dy: 65), available: main)?.size == original.size)
        precondition(!WindowMenuPlacement(original: original, arranged: main, layout: .center).canStart(at: grab))
        let across = tiled.draggedFrame(from: grab, to: CGPoint(x: -1450, y: 920),
                                         current: main.offsetBy(dx: -2710, dy: 874), available: other)
        precondition(across?.minX == other.minX && across?.maxY == other.maxY)
        print("WindowMenuLayout OK")
    }
}
