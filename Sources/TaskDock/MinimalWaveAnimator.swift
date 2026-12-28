import AppKit
import SwiftUI

enum DockIconIndicatorState: Equatable {
    case none
    case runningNoWindow
    case hasWindow
    case focused

    static func resolve(_ windows: [WindowModel], running: Bool = true,
                        focused: (WindowModel) -> Bool) -> Self {
        var state: Self = running || !windows.isEmpty ? .runningNoWindow : .none
        for window in windows where !window.isMinimized && !window.isAppHidden && !window.id.hasSuffix("-hidden-app") {
            if focused(window) { return .focused }
            state = .hasWindow
        }
        return state
    }

    func size(scale: CGFloat) -> CGSize {
        switch self {
        case .none:
            return .zero
        case .runningNoWindow:
            let d = 2.7 * scale
            return CGSize(width: d, height: d)
        case .hasWindow:
            return CGSize(width: 8.2 * scale, height: 2.4 * scale)
        case .focused:
            return CGSize(width: 12.5 * scale, height: 3.2 * scale)
        }
    }

    func color(isDark: Bool) -> NSColor {
        switch self {
        case .none:
            return .clear
        case .runningNoWindow:
            return isDark
                ? NSColor(calibratedWhite: 0.72, alpha: 0.90)
                : NSColor(calibratedWhite: 0.38, alpha: 0.80)
        case .hasWindow:
            return NSColor.white.withAlphaComponent(0.96)
        case .focused:
            let base = NSColor.systemBlue
            let effect = FocusIndicatorEffect.current
            switch effect {
            case .plain:
                if isDark {
                    return (base.blended(withFraction: 0.06, of: .white) ?? base).withAlphaComponent(0.98)
                } else {
                    return (base.blended(withFraction: 0.04, of: NSColor(calibratedWhite: 0.22, alpha: 1)) ?? base)
                        .withAlphaComponent(0.98)
                }
            case .dropShadow:
                return isDark
                    ? (base.blended(withFraction: 0.10, of: .white) ?? base).withAlphaComponent(0.98)
                    : base
            case .ambientGlow:
                return isDark
                    ? (base.blended(withFraction: 0.16, of: .white) ?? base).withAlphaComponent(1.0)
                    : base
            case .liquidGlass:
                return isDark
                    ? (base.blended(withFraction: 0.06, of: .white) ?? base).withAlphaComponent(0.98)
                    : (base.blended(withFraction: 0.04, of: .black) ?? base).withAlphaComponent(0.98)
            case .softGradient:
                return base
            case .mutedBlue:
                var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
                guard let rgb = base.usingColorSpace(.sRGB) else { return base }
                rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
                return isDark
                    ? NSColor(hue: h, saturation: s * 0.56, brightness: min(1.0, b * 0.94), alpha: 0.96)
                    : NSColor(hue: h, saturation: s * 0.62, brightness: b * 0.86, alpha: 0.94)
            }
        }
    }

    private static let gradientLayerName = "focusGradient"

    private func applyFocusVisualEffect(to layer: CALayer, targetBounds: CGRect, targetRadius: CGFloat,
                                        scale: CGFloat, isDark: Bool) {
        layer.masksToBounds = false
        guard self == .focused else {
            layer.shadowOpacity = 0
            layer.shadowRadius = 0
            layer.shadowOffset = .zero
            layer.borderWidth = 0
            layer.borderColor = nil
            layer.sublayers?.removeAll(where: { $0.name == Self.gradientLayerName })
            return
        }

        let effect = FocusIndicatorEffect.current
        let base = NSColor.systemBlue

        if effect != .softGradient {
            layer.sublayers?.removeAll(where: { $0.name == Self.gradientLayerName })
        }

        switch effect {
        case .plain, .mutedBlue:
            layer.shadowOpacity = 0
            layer.shadowRadius = 0
            layer.shadowOffset = .zero
            layer.borderWidth = 0
            layer.borderColor = nil

        case .dropShadow:
            layer.borderWidth = 0
            layer.borderColor = nil
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOffset = CGSize(width: 0, height: -0.6 * scale)
            layer.shadowRadius = 2.6 * scale
            layer.shadowOpacity = isDark ? 0.65 : 0.35

        case .ambientGlow:
            layer.borderWidth = 0
            layer.borderColor = nil
            let glow = isDark
                ? (base.blended(withFraction: 0.18, of: .white) ?? base)
                : base
            layer.shadowColor = glow.cgColor
            layer.shadowOffset = .zero
            layer.shadowRadius = (isDark ? 4.5 : 3.0) * scale
            layer.shadowOpacity = isDark ? 0.80 : 0.45

        case .liquidGlass:
            layer.borderWidth = 0.55 * scale
            layer.borderColor = NSColor(calibratedWhite: 1.0, alpha: isDark ? 0.42 : 0.48).cgColor
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOffset = CGSize(width: 0, height: -0.5 * scale)
            layer.shadowRadius = 2.2 * scale
            layer.shadowOpacity = isDark ? 0.55 : 0.28

        case .softGradient:
            layer.borderWidth = 0
            layer.borderColor = nil
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOffset = CGSize(width: 0, height: -0.5 * scale)
            layer.shadowRadius = 2.4 * scale
            layer.shadowOpacity = isDark ? 0.55 : 0.28

            let grad: CAGradientLayer
            if let existing = layer.sublayers?.first(where: { $0.name == Self.gradientLayerName }) as? CAGradientLayer {
                grad = existing
            } else {
                grad = CAGradientLayer()
                grad.name = Self.gradientLayerName
                grad.masksToBounds = true
                layer.addSublayer(grad)
            }
            let topColor = (base.blended(withFraction: isDark ? 0.34 : 0.24, of: .white) ?? base).cgColor
            let bottomColor = (base.blended(withFraction: isDark ? 0.14 : 0.18, of: .black) ?? base).cgColor
            grad.colors = [topColor, bottomColor]
            // AppKit layer-backed coordinate system has y=0 at bottom, y=1 at top
            grad.startPoint = CGPoint(x: 0.5, y: 1.0)
            grad.endPoint = CGPoint(x: 0.5, y: 0.0)
            grad.frame = targetBounds
            grad.cornerRadius = targetRadius
        }
    }

    func apply(to layer: CALayer, scale: CGFloat, isDark: Bool, animated: Bool = false) {
        let s = size(scale: scale)
        let targetBounds = CGRect(origin: .zero, size: s)
        let targetRadius = s.height / 2
        let targetColor = color(isDark: isDark).cgColor

        let fromBounds = layer.presentation()?.bounds ?? layer.bounds
        let fromRadius = layer.presentation()?.cornerRadius ?? layer.cornerRadius
        let fromColor = layer.presentation()?.backgroundColor ?? layer.backgroundColor

        if layer.bounds != targetBounds { layer.bounds = targetBounds }
        if layer.cornerRadius != targetRadius { layer.cornerRadius = targetRadius }
        layer.backgroundColor = targetColor
        applyFocusVisualEffect(to: layer, targetBounds: targetBounds, targetRadius: targetRadius, scale: scale, isDark: isDark)

        guard animated else {
            layer.removeAnimation(forKey: "indicatorBounds")
            layer.removeAnimation(forKey: "indicatorCorner")
            layer.removeAnimation(forKey: "indicatorColor")
            return
        }

        if fromBounds != targetBounds {
            let spring = CASpringAnimation(keyPath: "bounds")
            spring.fromValue = NSValue(rect: fromBounds)
            spring.toValue = NSValue(rect: targetBounds)
            spring.stiffness = 220
            spring.damping = 22
            spring.mass = 1.0
            spring.duration = spring.settlingDuration
            layer.add(spring, forKey: "indicatorBounds")
            if let grad = layer.sublayers?.first(where: { $0.name == Self.gradientLayerName }) {
                let gradSpring = CASpringAnimation(keyPath: "bounds")
                gradSpring.fromValue = NSValue(rect: fromBounds)
                gradSpring.toValue = NSValue(rect: targetBounds)
                gradSpring.stiffness = 220
                gradSpring.damping = 22
                gradSpring.mass = 1.0
                gradSpring.duration = gradSpring.settlingDuration
                grad.add(gradSpring, forKey: "indicatorBounds")
            }
        }
        if abs(fromRadius - targetRadius) > 0.01 {
            let cornerAnim = CABasicAnimation(keyPath: "cornerRadius")
            cornerAnim.fromValue = fromRadius
            cornerAnim.toValue = targetRadius
            cornerAnim.duration = 0.30
            cornerAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(cornerAnim, forKey: "indicatorCorner")
        }
        if let fromColor, fromColor != targetColor {
            let colorAnim = CABasicAnimation(keyPath: "backgroundColor")
            colorAnim.fromValue = fromColor
            colorAnim.toValue = targetColor
            colorAnim.duration = 0.30
            colorAnim.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(colorAnim, forKey: "indicatorColor")
        }
    }
}

struct MinimalCanvasSlotDescriptor {
    let slot: Int
    let item: FavoriteShelfItem
    let isControl: Bool
    let indicatorState: DockIconIndicatorState
    let badgeLabel: String?
    var shortcutLabel: String? = nil
    let isDimmed: Bool
    let isHidden: Bool
    var showsIndicatorWhenHidden: Bool = false
    var showsVoiceBadge: Bool = false
    let extraOffsetX: CGFloat
}

struct MinimalCanvasSeparatorDescriptor {
    let id: String
    let isControl: Bool
    let restingCenterX: CGFloat
    let rightSlot: Int
    let leftSlot: Int?
    let usesDownloadOffset: Bool
}

struct MinimalWaveLayoutSpec {
    var slotCenters: [CGFloat?] = []
    var iconWidths: [CGFloat] = []
    var slotWidths: [CGFloat] = []
    var slotTitles: [Int: String] = [:]
    var stationaryTaskBounds: [Int: ClosedRange<CGFloat>] = [:]
    var separatorDistances: [Int: CGFloat] = [:]
    var trailingReservations: [Int: CGFloat] = [:]
    var yieldingTaskSlots: Set<Int> = []
    var fixedScaleSlots: Set<Int> = []
    var outerVirtualSlots: Set<Int> = []
    var minimalSlotWidth: CGFloat = 30
    var taskbarContentScale: CGFloat = 1
    var taskbarPanelScale: CGFloat = 1
    var peakScale: CGFloat = 1
    var clearance: CGFloat = 0
    var inset: CGFloat = 6
    var origin: CGFloat = 0
    var scrollWidth: CGFloat = 0
    var canvasWidth: CGFloat = 0
    var showsControls: Bool = false
    var showsInlineControls: Bool = true
    var recentSlot: Int = 0
    var trashSlot: Int = 1
    var lastFolderSlot: Int? = nil
    var lastFolderCenter: CGFloat? = nil
    var downloadsWidth: CGFloat = 0
    var downloadTasksEmpty: Bool = true
    var recentSeparatorSpacing: CGFloat = 0
    var taskbarItemSpacing: CGFloat = 2
    var draggedSlot: Int? = nil
    var draggedIconMotion: MinimalIconMotion? = nil
    var isReordering = false
    var isSettlingReorder = false
    var contextMenuOpen: Bool = false
    var suppressRecentHint: Bool = false
    var taskbarBaseHeight: CGFloat = 44
    var taskbarVisualLift: CGFloat = 0
    var favoriteIconRestOffset: CGFloat = 0
    var calendarIconDate: Date = Date()
    var capsuleIDs: Set<String> = []
    var animateCollapse = false
    var canvasSlots: [MinimalCanvasSlotDescriptor] = []
    var canvasSeparators: [MinimalCanvasSeparatorDescriptor] = []
}

enum MinimalWaveTargetRole: Hashable {
    case icon(slot: Int)
    case indicator(slot: Int)
    case task(slot: Int)
    case separator(rightSlot: Int, leftSlot: Int?, usesDownloadOffset: Bool)
    case downloads
    case controlsContainer
}

@MainActor
final class MinimalWaveTransformController: ObservableObject {
    private final class WeakView {
        weak var view: MinimalWaveTransformView?
        init(_ view: MinimalWaveTransformView) { self.view = view }
    }

    var spec = MinimalWaveLayoutSpec()
    var onMotion: ((TimeInterval) -> Void)?
    var onResizeTaskbarHeight: ((CGFloat) -> Void)?
    private(set) var isResizingHeight = false
    weak var glassAnchor: TaskbarGlassAnchorView?
    weak var hintHost: MinimalWaveHintHostView?
    weak var canvasView: MinimalDockCanvasView?

    func setResizingHeight(_ resizing: Bool) {
        guard isResizingHeight != resizing else { return }
        isResizingHeight = resizing
        if resizing {
            apply(frame: MinimalIconWaveFrame(), notifyMotion: false)
        }
    }

    func containsMagnifiedIcon(at pointInCanvas: CGPoint) -> Bool {
        canvasView?.containsMagnifiedIcon(at: pointInCanvas) ?? false
    }

    private(set) var lastGlassLeading: CGFloat?
    private(set) var lastGlassTrailing: CGFloat?
    private var targets: [ObjectIdentifier: (role: MinimalWaveTargetRole, box: WeakView)] = [:]
    private var currentFrame = MinimalIconWaveFrame()
    private var lastSlotMotions: [MinimalIconMotion] = []
    private var lastSeparatorOffsets: [Int: CGFloat] = [:]
    private var lastDownloadShift: CGFloat = 0
    private var lastFolderControlYield: CGFloat = 0
    private var lastTransitionID: Int = 0
    private var transitionFromMotions: [MinimalIconMotion] = []
    private var transitionFromSeparatorOffsets: [Int: CGFloat] = [:]
    private var transitionFromDownloadShift: CGFloat = 0
    private var transitionFromFolderControlYield: CGFloat = 0

    func register(_ view: MinimalWaveTransformView, role: MinimalWaveTargetRole) {
        targets[ObjectIdentifier(view)] = (role, WeakView(view))
        applyCurrentFrameToView(view, role: role)
    }

    func unregister(_ view: MinimalWaveTransformView) {
        targets.removeValue(forKey: ObjectIdentifier(view))
    }

    func updateSpec(_ newSpec: MinimalWaveLayoutSpec) {
        spec = newSpec
        canvasView?.configure(spec: newSpec)
        apply(frame: currentFrame, notifyMotion: false)
    }

    func currentMotion(at slot: Int?) -> MinimalIconMotion {
        guard let slot, lastSlotMotions.indices.contains(slot) else { return MinimalIconMotion() }
        return lastSlotMotions[slot]
    }

    func apply(frame: MinimalIconWaveFrame, notifyMotion: Bool = true) {
        let effectiveFrame = isResizingHeight ? MinimalIconWaveFrame() : frame
        let hadActiveMotion = currentFrame.hover != nil || currentFrame.eased < 1 || currentFrame.progress > 0
        if effectiveFrame.transitionID != lastTransitionID {
            lastTransitionID = effectiveFrame.transitionID
            transitionFromMotions = lastSlotMotions
            transitionFromSeparatorOffsets = lastSeparatorOffsets
            transitionFromDownloadShift = lastDownloadShift
            transitionFromFolderControlYield = lastFolderControlYield
        }
        currentFrame = effectiveFrame
        let isActiveMotion = effectiveFrame.hover != nil || effectiveFrame.eased < 1 || effectiveFrame.progress > 0
        if notifyMotion && (hadActiveMotion || isActiveMotion) {
            onMotion?(0.25)
        }

        let s = spec
        let eased = effectiveFrame.eased
        // Target wave is evaluated for the live hover pointer (nil when exiting).
        let targetWave: LinkedFavoriteWave? = effectiveFrame.hover.flatMap { hover in
            guard s.peakScale > 1, !s.slotCenters.isEmpty else { return nil }
            return FavoriteMagnificationLayout.linkedIconWave(
                centers: s.slotCenters,
                widths: s.iconWidths,
                hoveredIndex: hover.slot,
                pointerX: hover.pointerX,
                slotWidth: s.minimalSlotWidth,
                sizeScale: s.taskbarContentScale,
                peakScale: s.peakScale,
                leftClearance: s.clearance,
                rightClearance: s.showsControls ? s.clearance : 0,
                lastSlotWidth: s.showsControls ? MinimalTaskbarSizing.iconSlotWidth * s.taskbarPanelScale : nil,
                itemSlotWidths: s.slotWidths,
                separatorDistances: s.separatorDistances,
                fixedScaleSlots: s.fixedScaleSlots,
                leadingVirtualFalloffMultiplier: hover.virtualFalloff,
                trailingVirtualFalloffMultiplier: hover.virtualFalloff,
                trailingReservations: s.trailingReservations,
                yieldingTaskSlots: s.yieldingTaskSlots
            )
        }

        let useSnapshot = eased < 1 && !transitionFromMotions.isEmpty
        let slotMotions: [MinimalIconMotion] = s.slotCenters.indices.map { slot in
            let targetScale: CGFloat
            let targetOffset: CGFloat
            if let targetWave, targetWave.influences.indices.contains(slot) {
                targetScale = targetWave.scales[slot]
                targetOffset = targetWave.offsets[slot]
            } else {
                targetScale = 1
                targetOffset = 0
            }
            let scale: CGFloat
            let offset: CGFloat
            if useSnapshot, transitionFromMotions.indices.contains(slot) {
                let from = transitionFromMotions[slot]
                scale = FavoriteMagnificationLayout.interpolate(from.scale, targetScale, progress: eased)
                offset = FavoriteMagnificationLayout.interpolate(from.horizontalOffset, targetOffset, progress: eased)
            } else {
                scale = targetScale
                offset = targetOffset
            }
            return MinimalIconMotion(
                horizontalOffset: offset,
                lift: FavoriteMagnificationLayout.centerLift(
                    for: scale,
                    iconHeight: s.iconWidths[slot],
                    sizeScale: s.taskbarContentScale
                ),
                scale: scale
            )
        }
        lastSlotMotions = slotMotions

        let targetDownloadShift = targetWave?.trailingTaskShift ?? 0
        let downloadShift = useSnapshot
            ? FavoriteMagnificationLayout.interpolate(transitionFromDownloadShift, targetDownloadShift, progress: eased)
            : targetDownloadShift
        lastDownloadShift = downloadShift

        var separatorOffsets: [Int: CGFloat] = [:]
        var allSeparatorKeys = Set(targetWave?.separatorOffsets.keys ?? [:].keys)
        if useSnapshot {
            allSeparatorKeys.formUnion(transitionFromSeparatorOffsets.keys)
        }
        for key in allSeparatorKeys {
            let targetVal = targetWave?.separatorOffsets[key] ?? 0
            if useSnapshot {
                let fromVal = transitionFromSeparatorOffsets[key] ?? 0
                separatorOffsets[key] = FavoriteMagnificationLayout.interpolate(fromVal, targetVal, progress: eased)
            } else {
                separatorOffsets[key] = targetVal
            }
        }
        lastSeparatorOffsets = separatorOffsets

        let trailingOverflow = targetWave?.trailingOverflow ?? 0
        let tailClearance = max(0, s.clearance - trailingOverflow * (useSnapshot ? eased : 1))
        var folderReveal: CGFloat = 0
        var targetFolderControlYield: CGFloat = 0
        if !s.showsInlineControls, let folderSlot = s.lastFolderSlot,
           let center = s.lastFolderCenter, s.draggedSlot == nil,
           slotMotions.indices.contains(folderSlot) {
            let folderMotion = slotMotions[folderSlot]
            let width = MinimalTaskbarSizing.folderIconSize * s.taskbarContentScale
            let offset = folderMotion.horizontalOffset
            folderReveal = FavoriteMagnificationLayout.trailingReveal(
                center: s.origin + center, iconWidth: width,
                scale: folderMotion.scale, offset: offset,
                viewportEnd: s.scrollWidth, clearance: tailClearance
            )
            if s.showsControls, folderMotion.scale > 1, s.origin + center < s.scrollWidth,
               slotMotions.indices.contains(s.trashSlot) {
                let edge = s.origin + center + offset + width * folderMotion.scale / 2
                let trash = slotMotions[s.trashSlot]
                let firstControlInset = s.downloadTasksEmpty
                    ? s.recentSeparatorSpacing + (MinimalTaskbarSizing.iconSlotWidth - FavoriteMagnificationLayout.iconSize * trash.scale) * s.taskbarPanelScale / 2
                        + trash.horizontalOffset
                    : downloadShift
                let controlStart = s.scrollWidth + s.taskbarItemSpacing + firstControlInset
                targetFolderControlYield = min(tailClearance, max(folderReveal, edge + s.taskbarItemSpacing - controlStart))
            }
        }
        let folderControlYield = useSnapshot
            ? FavoriteMagnificationLayout.interpolate(transitionFromFolderControlYield, targetFolderControlYield, progress: eased)
            : targetFolderControlYield
        lastFolderControlYield = folderControlYield

        let visibleScrollEnd = s.showsInlineControls ? s.canvasWidth : s.scrollWidth + folderReveal
        var leftEdge = CGFloat.infinity
        var rightEdge: CGFloat = 0
        func includeEdges(_ left: CGFloat, _ right: CGFloat, clippedAt limit: CGFloat) {
            let lower = max(0, left)
            let upper = min(limit, right)
            guard lower <= upper else { return }
            leftEdge = min(leftEdge, lower)
            rightEdge = max(rightEdge, upper)
        }
        for index in s.slotCenters.indices {
            if s.outerVirtualSlots.contains(index) { continue }
            let point = slotMotions[index]
            let isControl = index >= s.trashSlot
            let limit = isControl ? s.canvasWidth : visibleScrollEnd
            let shift = point.horizontalOffset + (isControl ? folderControlYield : 0)
            if let center = s.slotCenters[index] {
                let halfWidth = s.iconWidths[index] * point.scale / 2
                includeEdges(center + shift - halfWidth, center + shift + halfWidth, clippedAt: limit)
            } else if let bounds = s.stationaryTaskBounds[index] {
                includeEdges(s.origin + bounds.lowerBound + shift, s.origin + bounds.upperBound + shift, clippedAt: limit)
            }
        }
        if s.showsControls, !s.downloadTasksEmpty {
            let start = (s.showsInlineControls ? s.origin + s.scrollWidth - s.clearance - 2 * s.inset : s.scrollWidth)
                + s.taskbarItemSpacing + downloadShift + folderControlYield
            includeEdges(start, start + s.downloadsWidth - s.taskbarItemSpacing, clippedAt: s.canvasWidth)
        }
        let rawInsets = leftEdge.isFinite
            ? FavoriteMagnificationLayout.edgeInsets(for: leftEdge...rightEdge, canvasWidth: s.canvasWidth, margin: s.inset)
            : CGSize(width: s.clearance, height: s.clearance)
        let glassLeading = (rawInsets.width * 2).rounded() / 2
        let glassTrailing = (rawInsets.height * 2).rounded() / 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        var deadKeys: [ObjectIdentifier] = []
        for (key, entry) in targets {
            guard let view = entry.box.view else {
                deadKeys.append(key)
                continue
            }
            applyTransform(to: view, role: entry.role, slotMotions: slotMotions,
                separatorOffsets: separatorOffsets, downloadShift: downloadShift,
                folderControlYield: folderControlYield)
        }
        for key in deadKeys { targets.removeValue(forKey: key) }

        canvasView?.render(
            spec: s,
            slotMotions: slotMotions,
            separatorOffsets: separatorOffsets,
            downloadShift: downloadShift,
            folderControlYield: folderControlYield,
            visibleScrollEnd: visibleScrollEnd
        )

        lastGlassLeading = glassLeading
        lastGlassTrailing = glassTrailing
        glassAnchor?.updateLiveInsets(leading: glassLeading, trailing: glassTrailing)

        // Update hover name bubble directly in AppKit (zero SwiftUI re-render).
        if let hintHost {
            if s.draggedSlot == nil, !s.contextMenuOpen, let hovered = effectiveFrame.hover,
               s.slotTitles[hovered.slot] != nil {
                // Match the visually displaced icon under the cursor so magnification
                // never shows a neighbor's bubble (e.g. Trash while hovering Applications).
                var displaySlot = hovered.slot
                var bestEdgeDist = CGFloat.greatestFiniteMagnitude
                var bestCenterDist = CGFloat.greatestFiniteMagnitude
                for candidate in s.slotTitles.keys {
                    guard s.slotCenters.indices.contains(candidate),
                          let c = s.slotCenters[candidate] else { continue }
                    let cm = slotMotions.indices.contains(candidate) ? slotMotions[candidate] : MinimalIconMotion()
                    let visualCenter = c + cm.horizontalOffset + (candidate >= s.trashSlot ? folderControlYield : 0)
                    let visualHalf = s.iconWidths[candidate] * cm.scale / 2
                    let centerDist = abs(hovered.pointerX - visualCenter)
                    let edgeDist = max(0, centerDist - visualHalf)
                    if edgeDist < bestEdgeDist - 0.001
                        || (abs(edgeDist - bestEdgeDist) <= 0.001 && centerDist < bestCenterDist) {
                        bestEdgeDist = edgeDist
                        bestCenterDist = centerDist
                        displaySlot = candidate
                    }
                }
                if s.slotCenters.indices.contains(displaySlot),
                   let centerX = s.slotCenters[displaySlot],
                   let title = s.slotTitles[displaySlot], !title.isEmpty,
                   !(displaySlot == s.recentSlot && s.suppressRecentHint) {
                    let m = slotMotions.indices.contains(displaySlot) ? slotMotions[displaySlot] : MinimalIconMotion()
                    let isControl = displaySlot >= s.trashSlot
                    let iconCenterX = centerX + m.horizontalOffset + (isControl ? folderControlYield : 0)
                    let iconHeight = s.iconWidths[displaySlot] * m.scale
                    let iconBottomY = FavoriteMagnificationLayout.iconBottomInset * s.taskbarContentScale
                        - FavoriteMagnificationLayout.lift(for: m.scale) * s.taskbarContentScale
                        + s.taskbarVisualLift
                    let iconTopY = iconBottomY + iconHeight
                    hintHost.show(title: title, iconCenterX: iconCenterX, iconTopY: iconTopY,
                        panelScale: s.taskbarPanelScale, canvasWidth: s.canvasWidth)
                } else {
                    hintHost.hide()
                }
            } else {
                hintHost.hide()
            }
        }

        CATransaction.commit()

        if eased >= 1 {
            transitionFromMotions = []
            transitionFromSeparatorOffsets = [:]
            transitionFromDownloadShift = 0
            transitionFromFolderControlYield = 0
        }
    }

    private func applyCurrentFrameToView(_ view: MinimalWaveTransformView, role: MinimalWaveTargetRole) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        applyTransform(to: view, role: role, slotMotions: lastSlotMotions,
            separatorOffsets: lastSeparatorOffsets, downloadShift: lastDownloadShift,
            folderControlYield: lastFolderControlYield)
        CATransaction.commit()
    }

    private func applyTransform(
        to view: MinimalWaveTransformView,
        role: MinimalWaveTargetRole,
        slotMotions: [MinimalIconMotion],
        separatorOffsets: [Int: CGFloat],
        downloadShift: CGFloat,
        folderControlYield: CGFloat
    ) {
        let s = spec
        switch role {
        case .icon(let slot):
            guard slotMotions.indices.contains(slot) else {
                view.applyTransform(dx: 0, lift: 0, scaleX: 1, scaleY: 1)
                return
            }
            let motion = s.draggedSlot == slot ? (s.draggedIconMotion ?? slotMotions[slot]) : slotMotions[slot]
            view.applyTransform(dx: motion.horizontalOffset, lift: motion.lift, scaleX: motion.scale, scaleY: motion.scale)

        case .indicator(let slot):
            guard slotMotions.indices.contains(slot) else {
                view.applyTransform(dx: 0, lift: 0, scaleX: 1, scaleY: 1)
                return
            }
            let m = slotMotions[slot]
            let dx = (s.draggedSlot == slot) ? 0 : m.horizontalOffset
            let lift = -FavoriteMagnificationLayout.lift(for: m.scale) * s.taskbarContentScale
            let indScale = FavoriteMagnificationLayout.indicatorScale(for: m.scale)
            view.applyTransform(dx: dx, lift: lift, scaleX: indScale, scaleY: indScale)

        case .task(let slot):
            guard slotMotions.indices.contains(slot) else {
                view.applyTransform(dx: 0, lift: 0, scaleX: 1, scaleY: 1)
                return
            }
            let m = slotMotions[slot]
            let dx = (s.draggedSlot == slot) ? 0 : m.horizontalOffset
            view.applyTransform(dx: dx, lift: 0, scaleX: 1, scaleY: 1)

        case .separator(let rightSlot, let leftSlot, let usesDownloadOffset):
            let right = slotMotions.indices.contains(rightSlot) ? slotMotions[rightSlot] : MinimalIconMotion()
            let left = leftSlot.flatMap { slotMotions.indices.contains($0) ? slotMotions[$0] : nil } ?? MinimalIconMotion()
            let rightWidth = s.iconWidths.indices.contains(rightSlot) ? s.iconWidths[rightSlot] : 0
            let rightEdgeOffset = right.horizontalOffset - rightWidth * (right.scale - 1) / 2
            let leftEdgeOffset: CGFloat
            if let leftSlot, s.iconWidths.indices.contains(leftSlot) {
                leftEdgeOffset = left.horizontalOffset + s.iconWidths[leftSlot] * (left.scale - 1) / 2
            } else if usesDownloadOffset {
                leftEdgeOffset = downloadShift
            } else {
                leftEdgeOffset = rightEdgeOffset
            }
            let offset = separatorOffsets[rightSlot] ?? (leftEdgeOffset + rightEdgeOffset) / 2
            view.applyTransform(dx: offset, lift: 0, scaleX: 1, scaleY: 1)

        case .downloads:
            view.applyTransform(dx: downloadShift, lift: 0, scaleX: 1, scaleY: 1)

        case .controlsContainer:
            view.applyTransform(dx: folderControlYield, lift: 0, scaleX: 1, scaleY: 1)
        }
    }
}

final class MinimalWaveTransformView: NSView {
    private let hostingView: NSHostingView<AnyView>
    var passesThroughHitTest = true
    private var lastDX: CGFloat = 0
    private var lastLift: CGFloat = 0
    private var lastScaleX: CGFloat = 1
    private var lastScaleY: CGFloat = 1
    private var lastBoundsSize: CGSize = .zero

    init(rootView: AnyView, passesThroughHitTest: Bool = true) {
        self.hostingView = NSHostingView(rootView: rootView)
        self.passesThroughHitTest = passesThroughHitTest
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.masksToBounds = false
        addSubview(hostingView)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? {
        passesThroughHitTest ? nil : super.hitTest(point)
    }

    override var intrinsicContentSize: NSSize {
        hostingView.intrinsicContentSize
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hostingView.frame != bounds { hostingView.frame = bounds }
        if bounds.size != lastBoundsSize {
            hostingView.layoutSubtreeIfNeeded()
            lastBoundsSize = bounds.size
            reapplyLayerTransform()
        }
        CATransaction.commit()
    }

    func updateContent(_ rootView: AnyView) {
        hostingView.rootView = rootView
        invalidateIntrinsicContentSize()
    }

    func applyTransform(dx: CGFloat, lift: CGFloat, scaleX: CGFloat, scaleY: CGFloat) {
        guard dx != lastDX || lift != lastLift || scaleX != lastScaleX || scaleY != lastScaleY else { return }
        lastDX = dx
        lastLift = lift
        lastScaleX = scaleX
        lastScaleY = scaleY
        reapplyLayerTransform()
    }

    private func reapplyLayerTransform() {
        guard let layer, !bounds.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let z: CGFloat = lastScaleX > 1.001 ? lastScaleX : 0
        layer.zPosition = z
        if let host = superview, host.subviews.count == 1 {
            host.layer?.zPosition = z
        }
        if lastDX == 0 && lastLift == 0 && lastScaleX == 1 && lastScaleY == 1 {
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
            return
        }
        let cx = bounds.midX
        let cy = bounds.midY
        let ySign: CGFloat = layer.isGeometryFlipped ? -1 : 1
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx + lastDX, cy + ySign * lastLift, 0)
        t = CATransform3DScale(t, lastScaleX, lastScaleY, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        layer.transform = t
        CATransaction.commit()
    }
}

struct MinimalWaveLayerBox<Content: View>: NSViewRepresentable {
    @Environment(\.taskFillDeferred) private var taskFillDeferred
    let controller: MinimalWaveTransformController
    let role: MinimalWaveTargetRole
    var passesThroughHitTest: Bool = true
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> MinimalWaveTransformView {
        let view = MinimalWaveTransformView(rootView: AnyView(content().environment(\.taskFillDeferred, taskFillDeferred)), passesThroughHitTest: passesThroughHitTest)
        controller.register(view, role: role)
        return view
    }

    func updateNSView(_ view: MinimalWaveTransformView, context: Context) {
        view.passesThroughHitTest = passesThroughHitTest
        view.updateContent(AnyView(content().environment(\.taskFillDeferred, taskFillDeferred)))
        controller.register(view, role: role)
    }

    static func dismantleNSView(_ view: MinimalWaveTransformView, coordinator: ()) {
        view.layer?.transform = CATransform3DIdentity
        view.layer?.zPosition = 0
        if let host = view.superview, host.subviews.count == 1 {
            host.layer?.zPosition = 0
        }
    }
}

final class MinimalWaveHintHostView: NSView {
    private var bubbleView: FloatingBubbleHintView?
    private var isShown = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(title: String, iconCenterX: CGFloat, iconTopY: CGFloat,
              panelScale: CGFloat, canvasWidth: CGFloat) {
        let fontSize = SmallBubbleMetrics.fontSize
        let width = SmallBubbleMetrics.width(for: title, sizeScale: panelScale)
        let height = SmallBubbleMetrics.height
        let placement = SmallBubbleMetrics.placement(
            width: width,
            iconCenter: iconCenterX,
            horizontalBounds: 8...max(8, canvasWidth - 8)
        )
        let bubble: FloatingBubbleHintView
        if let existing = bubbleView {
            bubble = existing
            bubble.update(title: title, width: width, fontSize: fontSize, arrowX: placement.arrow)
        } else {
            let created = FloatingBubbleHintView(title: title, width: width, fontSize: fontSize, arrowX: placement.arrow)
            addSubview(created)
            bubbleView = created
            bubble = created
        }
        let y = iconTopY + SmallBubbleMetrics.iconGap
        let frame = NSRect(x: placement.left, y: y, width: width, height: height)
        if bubble.frame != frame { bubble.frame = frame }
        if bubble.isHidden { bubble.isHidden = false }
        isShown = true
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        bubbleView?.isHidden = true
    }
}

struct MinimalWaveHintOverlay: NSViewRepresentable {
    let controller: MinimalWaveTransformController

    func makeNSView(context: Context) -> MinimalWaveHintHostView {
        let view = MinimalWaveHintHostView(frame: .zero)
        controller.hintHost = view
        return view
    }

    func updateNSView(_ view: MinimalWaveHintHostView, context: Context) {
        controller.hintHost = view
    }

    static func dismantleNSView(_ view: MinimalWaveHintHostView, coordinator: ()) {
        view.hide()
    }
}

/// Shared CALayer styling, badge, and press-flash helpers used by both
/// Win10 mode (FavoriteDockVisualView) and Dock mode (MinimalDockCanvasView)
/// so visual tweaks only need to be made in one place.
enum DockIconLayerShared {
    static func makeIconLayer(contents: CGImage?, backingScale: CGFloat) -> CALayer {
        let icon = CALayer()
        icon.contents = contents
        icon.contentsGravity = .resizeAspect
        icon.magnificationFilter = .linear
        icon.minificationFilter = .trilinear
        icon.anchorPoint = CGPoint(x: 0.5, y: 0)
        icon.contentsScale = backingScale
        return icon
    }

    static func makeIndicatorLayer(color: CGColor? = nil) -> CALayer {
        let indicator = CALayer()
        indicator.zPosition = 0.5
        if let color { indicator.backgroundColor = color }
        return indicator
    }

    static func makeBadgeLayer() -> CALayer {
        let badge = CALayer()
        badge.zPosition = FavoriteShelfBadgeMetrics.zPosition
        badge.backgroundColor = favoriteShelfBadgeColor.cgColor
        badge.masksToBounds = true
        badge.opacity = 0
        let text = CATextLayer()
        text.alignmentMode = .center
        text.foregroundColor = NSColor.white.cgColor
        badge.addSublayer(text)
        return badge
    }

    static func configureBadgeLayer(_ badge: CALayer, label: String?, sizeScale: CGFloat, backingScale: CGFloat) {
        guard let label, !label.isEmpty, let text = badge.sublayers?.first as? CATextLayer else { return }
        let height = FavoriteShelfBadgeMetrics.height * sizeScale
        let width = FavoriteShelfBadgeMetrics.width(for: label) * sizeScale
        badge.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        badge.cornerRadius = height / 2
        text.contentsScale = backingScale
        text.font = NSFont.systemFont(ofSize: FavoriteShelfBadgeMetrics.fontSize * sizeScale, weight: .semibold)
        text.fontSize = FavoriteShelfBadgeMetrics.fontSize * sizeScale
        text.string = label
        text.frame = CGRect(x: 1, y: 1.5 * sizeScale, width: width - 2, height: height - 2 * sizeScale)
    }

    static func ensurePressOverlay(on icon: CALayer, existing: CALayer?) -> CALayer {
        if let existing { return existing }
        let overlay = CALayer()
        overlay.backgroundColor = NSColor.black.cgColor
        overlay.opacity = 0
        let mask = CALayer()
        mask.contentsGravity = .resizeAspect
        overlay.mask = mask
        icon.addSublayer(overlay)
        return overlay
    }

    static func showPressOverlay(_ overlay: CALayer, on icon: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.removeAllAnimations()
        overlay.frame = icon.bounds
        overlay.mask?.frame = overlay.bounds
        overlay.mask?.contents = icon.contents
        overlay.opacity = Float(FavoriteShelfInteractionMetrics.pressedOpacity)
        CATransaction.commit()
    }

    static func clearPressOverlay(_ overlay: CALayer) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.removeAllAnimations()
        overlay.opacity = 0
        CATransaction.commit()
    }

    static func schedulePressClear(startedAt: CFTimeInterval, perform: @escaping () -> Void) {
        let remaining = max(0, FavoriteShelfInteractionMetrics.minimumPressFlashDuration
            - (CACurrentMediaTime() - startedAt))
        if remaining <= 0.001 {
            perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: perform)
        }
    }
}

/// Shared macOS-Dock-style separator vertical drag resizer used by both
/// Win10 mode (FavoriteDockVisualView) and Dock mode (MinimalDockCanvasView).
@MainActor
final class DockSeparatorHeightResizer {
    static let hitHalfWidth: CGFloat = 4.5

    private weak var hostView: NSView?
    private var localMonitor: Any?
    private var globalDragMonitor: Any?
    private var globalUpMonitor: Any?
    private var isHoveringSeparator = false
    private(set) var isDragging = false
    private var dragStartScreenY: CGFloat = 0
    private var dragStartHeight: CGFloat = 0

    var separatorPositions: () -> [CGFloat] = { [] }
    var activeBarHeight: () -> CGFloat = { 44 }
    var currentHeight: () -> CGFloat = { 44 }
    var onHeightChanged: ((CGFloat) -> Void)?
    var onDragStateChanged: ((Bool) -> Void)?

    deinit {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalDragMonitor { NSEvent.removeMonitor(globalDragMonitor) }
        if let globalUpMonitor { NSEvent.removeMonitor(globalUpMonitor) }
    }

    func attach(to view: NSView?) {
        detach()
        guard let view, view.window != nil else { return }
        hostView = view
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .mouseExited, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            self?.handleLocalEvent(event) ?? event
        }
        globalDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDragProgress() }
        }
        globalUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.endDrag() }
        }
    }

    func detach() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let globalDragMonitor { NSEvent.removeMonitor(globalDragMonitor); self.globalDragMonitor = nil }
        if let globalUpMonitor { NSEvent.removeMonitor(globalUpMonitor); self.globalUpMonitor = nil }
        if isDragging { endDrag() }
        if isHoveringSeparator {
            isHoveringSeparator = false
            NSCursor.arrow.set()
        }
        hostView = nil
    }

    private func isOverSeparator(windowPoint: NSPoint, eventWindow: NSWindow?) -> Bool {
        guard let view = hostView, let window = view.window,
              eventWindow === window, !view.isHiddenOrHasHiddenAncestor else { return false }
        let point = view.convert(windowPoint, from: nil)
        guard point.y >= 0, point.y <= activeBarHeight() else { return false }
        return separatorPositions().contains { abs(point.x - $0) <= Self.hitHalfWidth }
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        switch event.type {
        case .mouseMoved:
            if isDragging {
                NSCursor.resizeUpDown.set()
                return event
            }
            if isOverSeparator(windowPoint: event.locationInWindow, eventWindow: event.window) {
                isHoveringSeparator = true
                NSCursor.resizeUpDown.set()
            } else if isHoveringSeparator {
                isHoveringSeparator = false
                NSCursor.arrow.set()
            }
            return event

        case .mouseExited:
            if !isDragging, isHoveringSeparator, let view = hostView, let window = view.window {
                let pointInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
                if !isOverSeparator(windowPoint: pointInWindow, eventWindow: window) {
                    isHoveringSeparator = false
                    NSCursor.arrow.set()
                }
            }
            return event

        case .leftMouseDown:
            guard !event.modifierFlags.contains(.control),
                  isOverSeparator(windowPoint: event.locationInWindow, eventWindow: event.window) else {
                return event
            }
            isDragging = true
            isHoveringSeparator = true
            dragStartScreenY = NSEvent.mouseLocation.y
            dragStartHeight = currentHeight()
            NSCursor.resizeUpDown.set()
            onDragStateChanged?(true)
            return nil

        case .leftMouseDragged:
            guard isDragging else { return event }
            handleDragProgress()
            return nil

        case .leftMouseUp:
            guard isDragging else { return event }
            endDrag()
            return nil

        default:
            return event
        }
    }

    private func handleDragProgress() {
        guard isDragging else { return }
        NSCursor.resizeUpDown.set()
        let deltaY = NSEvent.mouseLocation.y - dragStartScreenY
        let proposed = dragStartHeight + deltaY
        let clamped = min(max(proposed, SettingsStore.taskbarHeightRange.lowerBound),
                          SettingsStore.taskbarHeightRange.upperBound)
        onHeightChanged?(clamped)
    }

    private func endDrag() {
        guard isDragging else { return }
        isDragging = false
        onDragStateChanged?(false)
        if let view = hostView, let window = view.window {
            let pointInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            if isOverSeparator(windowPoint: pointInWindow, eventWindow: window) {
                isHoveringSeparator = true
                NSCursor.resizeUpDown.set()
                return
            }
        }
        isHoveringSeparator = false
        NSCursor.arrow.set()
    }
}

/// Single-NSView pure CALayer renderer for Minimal mode icons, indicators, badges,
/// and separators — matching Taskbar mode's FavoriteDockVisualView 1-to-1.
final class MinimalDockCanvasView: NSView {
    private let scrollClipLayer = CALayer()
    private var iconLayers: [String: CALayer] = [:]
    private var indicatorLayers: [String: CALayer] = [:]
    private var badgeLayers: [String: CALayer] = [:]
    private var shortcutLayers: [String: CALayer] = [:]
    private var pressOverlayLayers: [String: CALayer] = [:]
    private var separatorLayers: [String: CALayer] = [:]
    private var iconIsControl: [String: Bool] = [:]
    private var separatorIsControl: [String: Bool] = [:]
    private var badgeCache: [String: String?] = [:]
    private var shortcutCache: [String: String?] = [:]
    private var lastContentScale: CGFloat = 0
    private var lastPanelScale: CGFloat = 0
    private var lastBaseHeight: CGFloat = 44
    private var lastTrashIsFull: Bool?
    private var lastCalendarDayKey: String?
    private var currentSlots: [MinimalCanvasSlotDescriptor] = []
    private let separatorResizer = DockSeparatorHeightResizer()
    weak var waveController: MinimalWaveTransformController?
    private var mouseDownMonitor: Any?
    private var mouseUpMonitor: Any?
    private var globalMouseUpMonitor: Any?
    private var consumedMouseUpObserver: NSObjectProtocol?
    private var pressedItemID: String?
    private var pressHoldItemID: String?
    private var pressStartedAt: CFTimeInterval = 0
    private var dimmedItemIDs: Set<String> = []
    private var pressGeneration = 0
    private var focusEffectObserver: NSObjectProtocol?

    deinit {
        if let mouseDownMonitor { NSEvent.removeMonitor(mouseDownMonitor) }
        if let mouseUpMonitor { NSEvent.removeMonitor(mouseUpMonitor) }
        if let globalMouseUpMonitor { NSEvent.removeMonitor(globalMouseUpMonitor) }
        if let consumedMouseUpObserver { NotificationCenter.default.removeObserver(consumedMouseUpObserver) }
        if let focusEffectObserver { NotificationCenter.default.removeObserver(focusEffectObserver) }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        scrollClipLayer.masksToBounds = false
        scrollClipLayer.anchorPoint = .zero
        layer?.addSublayer(scrollClipLayer)
        focusEffectObserver = NotificationCenter.default.addObserver(
            forName: FocusIndicatorEffect.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateIndicatorColors()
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
        if window == nil { finishPress() }
        guard window != nil else { return }
        separatorResizer.separatorPositions = { [weak self] in
            guard let self else { return [] }
            return self.separatorLayers.values.map { $0.position.x }
        }
        separatorResizer.activeBarHeight = { [weak self] in self?.lastBaseHeight ?? 44 }
        separatorResizer.currentHeight = { [weak self] in self?.lastBaseHeight ?? 44 }
        separatorResizer.onHeightChanged = { [weak self] height in
            self?.waveController?.onResizeTaskbarHeight?(height)
        }
        separatorResizer.onDragStateChanged = { [weak self] dragging in
            self?.waveController?.setResizingHeight(dragging)
        }
        separatorResizer.attach(to: self)
        consumedMouseUpObserver = NotificationCenter.default.addObserver(
            forName: .taskDockConsumedLeftMouseUp, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishPress() }
        }
        mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            if let id = self.itemID(at: point) {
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

    private func itemID(at pointInCanvas: CGPoint) -> String? {
        guard bounds.contains(pointInCanvas), pointInCanvas.y >= 0 else { return nil }
        let minHalf = 15 * lastContentScale
        var bottomCandidate: (id: String, scale: CGFloat, distance: CGFloat)?
        for desc in currentSlots.reversed() where !desc.isHidden {
            let id = desc.item.id
            guard let icon = iconLayers[id], icon.opacity > 0.01 else { continue }
            let scale = icon.transform.m11
            let halfWidth = max(minHalf, icon.bounds.width * scale / 2)
            let halfHeight = max(minHalf, icon.bounds.height * scale / 2)
            let centerY = icon.position.y + icon.bounds.height * scale / 2
            let horizontalDistance = abs(pointInCanvas.x - icon.position.x)
            guard horizontalDistance <= halfWidth else { continue }
            if abs(pointInCanvas.y - centerY) <= halfHeight {
                return id
            }
            if pointInCanvas.y < centerY - halfHeight,
               pointInCanvas.y <= SettingsStore.layoutReferenceTaskbarHeight * lastContentScale {
                if let previous = bottomCandidate {
                    guard scale > previous.scale + 0.001
                        || (abs(scale - previous.scale) <= 0.001 && horizontalDistance < previous.distance) else { continue }
                }
                bottomCandidate = (id, scale, horizontalDistance)
            }
        }
        return bottomCandidate?.id
    }

    private func beginPress(for id: String) {
        guard let icon = iconLayers[id] else { return }
        finishPress()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (otherID, overlay) in pressOverlayLayers where otherID != id && !dimmedItemIDs.contains(otherID) {
            overlay.removeAllAnimations()
            overlay.opacity = 0
        }
        CATransaction.commit()
        pressedItemID = id
        pressHoldItemID = id
        pressStartedAt = CACurrentMediaTime()
        pressGeneration += 1
        let overlay = DockIconLayerShared.ensurePressOverlay(on: icon, existing: pressOverlayLayers[id])
        pressOverlayLayers[id] = overlay
        DockIconLayerShared.showPressOverlay(overlay, on: icon)
    }

    private func finishPress() {
        guard let id = pressedItemID else { return }
        pressedItemID = nil
        pressGeneration += 1
        // The menu owns its own dimming. Always retire the transient press as well.
        let generation = pressGeneration
        DockIconLayerShared.schedulePressClear(startedAt: pressStartedAt) { [weak self] in
            guard let self, self.pressGeneration == generation else { return }
            if self.pressHoldItemID == id { self.pressHoldItemID = nil }
            guard !self.dimmedItemIDs.contains(id),
                  let overlay = self.pressOverlayLayers[id] else { return }
            DockIconLayerShared.clearPressOverlay(overlay)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateIndicatorColors()
    }

    private func updateIndicatorColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let sepColor = favoriteShelfSeparatorColor.cgColor
        let scale = lastContentScale > 0 ? lastContentScale : 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for desc in currentSlots {
            if let indicator = indicatorLayers[desc.item.id] {
                desc.indicatorState.apply(to: indicator, scale: scale, isDark: isDark)
            }
        }
        for sepLayer in separatorLayers.values {
            sepLayer.backgroundColor = sepColor
        }
        CATransaction.commit()
    }

    private var previousCapsuleIDs = Set<String>()

    private func animateReturningIcon(_ icon: CALayer) {
        let duration = MinimalTaskbarSizing.capsuleToIconDuration
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.isAdditive = true
        grow.fromValue = Double(TaskbarItemSizing.capsuleIconSize / FavoriteMagnificationLayout.iconSize) - 1
        grow.toValue = 0
        let iconDuration = MinimalTaskbarSizing.iconScaleDuration(total: duration)
        grow.beginTime = duration - iconDuration
        grow.fillMode = .backwards
        grow.duration = iconDuration
        grow.timingFunction = CAMediaTimingFunction(name: .linear)
        let iconTimeline = CAAnimationGroup()
        iconTimeline.duration = duration
        iconTimeline.animations = [grow]
        icon.add(iconTimeline, forKey: "capsuleToIcon")
    }

    func configure(spec: MinimalWaveLayoutSpec) {
        guard let rootLayer = layer else { return }
        let previousStates = Dictionary(uniqueKeysWithValues: currentSlots.map { ($0.item.id, $0.indicatorState) })
        let previousVoiceBadges = Dictionary(uniqueKeysWithValues: currentSlots.map { ($0.item.id, $0.showsVoiceBadge) })
        let oldCapsules = previousCapsuleIDs
        previousCapsuleIDs = spec.capsuleIDs
        currentSlots = spec.canvasSlots
        dimmedItemIDs = Set(spec.canvasSlots.filter(\.isDimmed).map { $0.item.id })
        let contentScale = spec.taskbarContentScale
        let panelScale = spec.taskbarPanelScale
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let nextCalendarDayKey = CalendarLiveIcon.dayKey(for: spec.calendarIconDate)
        let calendarDayChanged = lastCalendarDayKey != nextCalendarDayKey
        let nextTrashIsFull = spec.canvasSlots.compactMap { $0.item.trashIsFull }.first
        let trashChanged = lastTrashIsFull != nextTrashIsFull
        let sizeChanged = lastContentScale != contentScale || lastPanelScale != panelScale

        let nextSlotIDs = Set(spec.canvasSlots.map { $0.item.id })
        let nextSeparatorIDs = Set(spec.canvasSeparators.map(\.id))

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for id in Array(iconLayers.keys) where !nextSlotIDs.contains(id) {
            previousIconBases.removeValue(forKey: id)
            iconLayers.removeValue(forKey: id)?.removeFromSuperlayer()
            indicatorLayers.removeValue(forKey: id)?.removeFromSuperlayer()
            badgeLayers.removeValue(forKey: id)?.removeFromSuperlayer()
            shortcutLayers.removeValue(forKey: id)?.removeFromSuperlayer()
            pressOverlayLayers.removeValue(forKey: id)
            iconIsControl.removeValue(forKey: id)
            badgeCache.removeValue(forKey: id)
            shortcutCache.removeValue(forKey: id)
        }
        for id in Array(separatorLayers.keys) where !nextSeparatorIDs.contains(id) {
            separatorLayers.removeValue(forKey: id)?.removeFromSuperlayer()
            separatorIsControl.removeValue(forKey: id)
        }

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        for desc in spec.canvasSlots {
            let id = desc.item.id
            let parentLayer = desc.isControl ? rootLayer : scrollClipLayer
            let iconWidth = spec.iconWidths.indices.contains(desc.slot)
                ? spec.iconWidths[desc.slot]
                : FavoriteMagnificationLayout.iconSize * contentScale

            let icon: CALayer
            let isNewIcon: Bool
            if let existing = iconLayers[id] {
                icon = existing
                isNewIcon = false
                if iconIsControl[id] != desc.isControl {
                    icon.removeFromSuperlayer()
                    parentLayer.addSublayer(icon)
                    iconIsControl[id] = desc.isControl
                }
            } else {
                icon = DockIconLayerShared.makeIconLayer(
                    contents: FavoriteDockVisualView.DrawingView.highResolutionIcon(
                        for: desc.item, date: spec.calendarIconDate, showsVoiceBadge: desc.showsVoiceBadge),
                    backingScale: backingScale
                )
                parentLayer.addSublayer(icon)
                iconLayers[id] = icon
                iconIsControl[id] = desc.isControl
                isNewIcon = true
            }
            if !isNewIcon {
                let previousVoiceBadge = previousVoiceBadges[id] ?? false
                if previousVoiceBadge != desc.showsVoiceBadge {
                    icon.contents = FavoriteDockVisualView.DrawingView.highResolutionIcon(
                        for: desc.item, date: spec.calendarIconDate, showsVoiceBadge: desc.showsVoiceBadge)
                } else if trashChanged, desc.item.trashIsFull != nil {
                    icon.contents = FavoriteDockVisualView.DrawingView.highResolutionIcon(
                        for: desc.item, date: spec.calendarIconDate, showsVoiceBadge: desc.showsVoiceBadge)
                } else if calendarDayChanged, let app = desc.item.app, CalendarLiveIcon.isCalendar(app) {
                    icon.contents = FavoriteDockVisualView.DrawingView.highResolutionIcon(
                        for: desc.item, date: spec.calendarIconDate, showsVoiceBadge: desc.showsVoiceBadge)
                }
            }
            let targetBounds = CGRect(x: 0, y: 0, width: iconWidth, height: iconWidth)
            if icon.bounds != targetBounds { icon.bounds = targetBounds }
            if icon.contentsScale != backingScale { icon.contentsScale = backingScale }

            if spec.animateCollapse && oldCapsules.contains(id) && !desc.isHidden {
                animateReturningIcon(icon)
            }

            // Context menu / press dim overlay (same masked overlay as FavoriteDockVisualView).
            if desc.isDimmed || pressedItemID == id || pressHoldItemID == id {
                let overlay: CALayer
                if let existing = pressOverlayLayers[id] {
                    overlay = existing
                } else {
                    overlay = CALayer()
                    overlay.backgroundColor = NSColor.black.cgColor
                    let mask = CALayer()
                    mask.contentsGravity = .resizeAspect
                    overlay.mask = mask
                    icon.addSublayer(overlay)
                    pressOverlayLayers[id] = overlay
                }
                overlay.frame = icon.bounds
                overlay.mask?.frame = overlay.bounds
                overlay.mask?.contents = icon.contents
                overlay.opacity = Float(FavoriteShelfInteractionMetrics.pressedOpacity)
            } else if let overlay = pressOverlayLayers[id], overlay.opacity != 0,
                      overlay.animationKeys() == nil {
                overlay.opacity = 0
            }

            let indicator: CALayer
            if let existing = indicatorLayers[id] {
                indicator = existing
                if indicator.superlayer !== parentLayer {
                    indicator.removeFromSuperlayer()
                    parentLayer.addSublayer(indicator)
                }
            } else {
                indicator = DockIconLayerShared.makeIndicatorLayer(color: desc.indicatorState.color(isDark: isDark).cgColor)
                parentLayer.addSublayer(indicator)
                indicatorLayers[id] = indicator
            }
            let previousState = previousStates[id]
            let shouldAnimateIndicator = !isNewIcon && !sizeChanged
                && previousState != nil
                && previousState != desc.indicatorState
                && previousState != DockIconIndicatorState.none
                && desc.indicatorState != .none
            desc.indicatorState.apply(
                to: indicator,
                scale: contentScale,
                isDark: isDark,
                animated: shouldAnimateIndicator
            )

            let badge: CALayer
            let isNewBadge: Bool
            if let existing = badgeLayers[id] {
                badge = existing
                isNewBadge = false
                if badge.superlayer !== parentLayer {
                    badge.removeFromSuperlayer()
                    parentLayer.addSublayer(badge)
                }
            } else {
                badge = DockIconLayerShared.makeBadgeLayer()
                parentLayer.addSublayer(badge)
                badgeLayers[id] = badge
                isNewBadge = true
            }
            if isNewBadge || sizeChanged || badgeCache[id] != desc.badgeLabel {
                badgeCache[id] = desc.badgeLabel
                DockIconLayerShared.configureBadgeLayer(badge, label: desc.badgeLabel, sizeScale: contentScale, backingScale: backingScale)
            }

            let shortcut: CALayer
            let isNewShortcut: Bool
            if let existing = shortcutLayers[id] {
                shortcut = existing
                isNewShortcut = false
                if shortcut.superlayer !== parentLayer {
                    shortcut.removeFromSuperlayer()
                    parentLayer.addSublayer(shortcut)
                }
            } else {
                shortcut = CALayer()
                shortcut.zPosition = 25
                shortcut.backgroundColor = NSColor.controlAccentColor.cgColor
                shortcut.masksToBounds = true
                shortcut.opacity = 0
                let text = CATextLayer()
                text.alignmentMode = .center
                text.foregroundColor = NSColor.white.cgColor
                shortcut.addSublayer(text)
                parentLayer.addSublayer(shortcut)
                shortcutLayers[id] = shortcut
                isNewShortcut = true
            }
            if isNewShortcut || sizeChanged || shortcutCache[id] != desc.shortcutLabel {
                shortcutCache[id] = desc.shortcutLabel
                configureShortcutBadge(shortcut, label: desc.shortcutLabel, sizeScale: contentScale, backingScale: backingScale)
            }
        }

        let sepWidth = FavoriteShelfSeparator.width * panelScale
        let sepHeight = FavoriteShelfSeparator.height * panelScale
        for sep in spec.canvasSeparators {
            let parentLayer = sep.isControl ? rootLayer : scrollClipLayer
            let sepLayer: CALayer
            if let existing = separatorLayers[sep.id] {
                sepLayer = existing
                if separatorIsControl[sep.id] != sep.isControl {
                    sepLayer.removeFromSuperlayer()
                    parentLayer.addSublayer(sepLayer)
                    separatorIsControl[sep.id] = sep.isControl
                }
            } else {
                sepLayer = CALayer()
                sepLayer.backgroundColor = favoriteShelfSeparatorColor.cgColor
                sepLayer.anchorPoint = CGPoint(x: 0.5, y: 0)
                sepLayer.zPosition = 0
                parentLayer.addSublayer(sepLayer)
                separatorLayers[sep.id] = sepLayer
                separatorIsControl[sep.id] = sep.isControl
            }
            sepLayer.bounds = CGRect(x: 0, y: 0, width: sepWidth, height: sepHeight)
            sepLayer.cornerRadius = sepWidth / 2
        }

        lastContentScale = contentScale
        lastPanelScale = panelScale
        lastBaseHeight = spec.taskbarBaseHeight
        lastTrashIsFull = nextTrashIsFull
        lastCalendarDayKey = nextCalendarDayKey
        CATransaction.commit()
    }

    private func configureShortcutBadge(_ badge: CALayer, label: String?, sizeScale: CGFloat, backingScale: CGFloat) {
        guard let label, !label.isEmpty, let text = badge.sublayers?.first as? CATextLayer else { return }
        let diameter = 14 * sizeScale
        badge.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        badge.cornerRadius = diameter / 2
        badge.backgroundColor = NSColor.controlAccentColor.cgColor
        text.contentsScale = backingScale
        let font = NSFont.systemFont(ofSize: 10 * sizeScale, weight: .bold)
        text.font = font
        text.fontSize = 10 * sizeScale
        text.string = label
        text.frame = CGRect(x: 0, y: 1 * sizeScale, width: diameter, height: diameter - 1 * sizeScale)
    }

    private var previousIconBases: [String: CGFloat] = [:]
    private var previousDraggedMotion: MinimalIconMotion?

    // Keep the shift independent of the hover wave's live layer positions.
    private func animateReorder(_ layer: CALayer, by delta: CGFloat) {
        let currentOffset = layer.presentation().map { $0.position.x - layer.position.x } ?? 0
        animateAdditive(layer, keyPath: "position.x", from: delta + currentOffset)
    }

    private func animateAdditive(_ layer: CALayer, keyPath: String, from value: CGFloat) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = value
        animation.toValue = 0
        animation.isAdditive = true
        animation.duration = FavoriteShelfInteractionMetrics.dragSettleDuration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "minimal-reorder-\(keyPath)")
    }

    func render(
        spec: MinimalWaveLayoutSpec,
        slotMotions: [MinimalIconMotion],
        separatorOffsets: [Int: CGFloat],
        downloadShift: CGFloat,
        folderControlYield: CGFloat,
        visibleScrollEnd: CGFloat
    ) {
        scrollClipLayer.masksToBounds = !spec.showsInlineControls
        scrollClipLayer.frame = CGRect(
            x: 0, y: 0,
            width: spec.showsInlineControls ? bounds.width : visibleScrollEnd,
            height: bounds.height
        )

        let contentScale = spec.taskbarContentScale
        let panelScale = spec.taskbarPanelScale
        let visualLift = spec.taskbarVisualLift

        let releasedDragMotion = spec.isSettlingReorder && spec.draggedIconMotion == nil ? previousDraggedMotion : nil
        previousDraggedMotion = spec.draggedIconMotion
        for desc in spec.canvasSlots {
            let id = desc.item.id
            guard let icon = iconLayers[id],
                  spec.slotCenters.indices.contains(desc.slot),
                  let centerX = spec.slotCenters[desc.slot] else { continue }
            let followsDrag = desc.slot == spec.draggedSlot
            let waveMotion = slotMotions.indices.contains(desc.slot) ? slotMotions[desc.slot] : MinimalIconMotion()
            let motion = followsDrag ? (spec.draggedIconMotion ?? waveMotion) : waveMotion
            let scale = motion.scale
            let base = centerX + desc.extraOffsetX
            let previousBase = previousIconBases.updateValue(base, forKey: id)
            let dx = motion.horizontalOffset + (desc.isControl ? folderControlYield : 0)
            let liftY = -FavoriteMagnificationLayout.lift(for: scale) * contentScale
            let iconBottomY = FavoriteMagnificationLayout.iconBottomInset * contentScale + liftY + visualLift
            let iconPosition = CGPoint(x: base + dx, y: iconBottomY)

            let targetOpacity: Float = desc.isHidden ? 0 : 1
            if spec.isReordering, let previousBase {
                let released = followsDrag ? releasedDragMotion : nil
                let delta = previousBase - base + (released.map { $0.horizontalOffset - dx } ?? 0)
                if (!followsDrag || released != nil) && abs(delta) >= 0.5 {
                    animateReorder(icon, by: delta)
                    if let indicator = indicatorLayers[id] { animateReorder(indicator, by: delta) }
                    if let badge = badgeLayers[id] { animateReorder(badge, by: delta) }
                    if let shortcut = shortcutLayers[id] { animateReorder(shortcut, by: delta) }
                }
                if released != nil {
                    let current = icon.presentation() ?? icon
                    animateAdditive(icon, keyPath: "transform.scale", from: current.transform.m11 - scale)
                    animateAdditive(icon, keyPath: "position.y", from: current.position.y - iconBottomY)
                }
            }
            if icon.position != iconPosition { icon.position = iconPosition }
            if icon.transform.m11 != scale { icon.transform = CATransform3DMakeScale(scale, scale, 1) }
            let z = followsDrag ? 20 + scale : scale
            if icon.zPosition != z { icon.zPosition = z }
            if icon.opacity != targetOpacity { icon.opacity = targetOpacity }

            if let indicator = indicatorLayers[id] {
                let showInd = desc.indicatorState != .none && (!desc.isHidden || desc.showsIndicatorWhenHidden)
                let indOpacity: Float = showInd ? 1 : 0
                if indicator.opacity != indOpacity { indicator.opacity = indOpacity }
                if indOpacity > 0 {
                    let indScale = FavoriteMagnificationLayout.indicatorScale(for: scale)
                    let indPos = CGPoint(
                        x: base + dx,
                        y: FavoriteMagnificationLayout.runningIndicatorCenter * contentScale + liftY + visualLift
                    )
                    if indicator.position != indPos { indicator.position = indPos }
                    if indicator.transform.m11 != indScale { indicator.transform = CATransform3DMakeScale(indScale, indScale, 1) }
                }
            }

            if let badge = badgeLayers[id] {
                let bdgOpacity: Float = desc.badgeLabel != nil && !desc.isHidden ? 1 : 0
                if badge.opacity != bdgOpacity { badge.opacity = bdgOpacity }
                if bdgOpacity > 0 {
                    let bdgPos = FavoriteShelfBadgeMetrics.position(
                        iconBottomCenter: iconPosition, iconWidth: icon.bounds.width, iconScale: scale)
                    let badgeScale = FavoriteShelfBadgeMetrics.scale(for: scale)
                    if badge.position != bdgPos { badge.position = bdgPos }
                    if badge.transform.m11 != badgeScale { badge.transform = CATransform3DMakeScale(badgeScale, badgeScale, 1) }
                }
            }

            if let shortcut = shortcutLayers[id] {
                let scOpacity: Float = desc.shortcutLabel != nil && !desc.isHidden ? 1 : 0
                if shortcut.opacity != scOpacity { shortcut.opacity = scOpacity }
                if scOpacity > 0 {
                    let iconWidth = icon.bounds.width
                    let scPos = CGPoint(
                        x: iconPosition.x + iconWidth * scale * 0.45,
                        y: iconPosition.y + iconWidth * scale * 0.92
                    )
                    let badgeScale = FavoriteShelfBadgeMetrics.scale(for: scale)
                    if shortcut.position != scPos { shortcut.position = scPos }
                    if shortcut.transform.m11 != badgeScale { shortcut.transform = CATransform3DMakeScale(badgeScale, badgeScale, 1) }
                }
            }
        }

        let sepBottomY = FavoriteShelfSeparator.bottomInset * panelScale + visualLift
        for sep in spec.canvasSeparators {
            guard let sepLayer = separatorLayers[sep.id] else { continue }
            let right = slotMotions.indices.contains(sep.rightSlot) ? slotMotions[sep.rightSlot] : MinimalIconMotion()
            let left = sep.leftSlot.flatMap { slotMotions.indices.contains($0) ? slotMotions[$0] : nil } ?? MinimalIconMotion()
            let rightWidth = spec.iconWidths.indices.contains(sep.rightSlot) ? spec.iconWidths[sep.rightSlot] : 0
            let rightEdgeOffset = right.horizontalOffset - rightWidth * (right.scale - 1) / 2
            let leftEdgeOffset: CGFloat
            if let leftSlot = sep.leftSlot, spec.iconWidths.indices.contains(leftSlot) {
                leftEdgeOffset = left.horizontalOffset + spec.iconWidths[leftSlot] * (left.scale - 1) / 2
            } else if sep.usesDownloadOffset {
                leftEdgeOffset = downloadShift
            } else {
                leftEdgeOffset = rightEdgeOffset
            }
            let offset = separatorOffsets[sep.rightSlot] ?? (leftEdgeOffset + rightEdgeOffset) / 2
            sepLayer.position = CGPoint(
                x: sep.restingCenterX + offset + (sep.isControl ? folderControlYield : 0),
                y: sepBottomY
            )
        }
    }

    func containsMagnifiedIcon(at pointInCanvas: CGPoint) -> Bool {
        guard pointInCanvas.y >= 0 else { return false }
        let minHalf = 15 * lastContentScale
        for desc in currentSlots where !desc.isHidden {
            guard let icon = iconLayers[desc.item.id], icon.opacity > 0.01 else { continue }
            let scale = icon.transform.m11
            guard scale > 1.001 else { continue }
            let halfWidth = max(minHalf, icon.bounds.width * scale / 2)
            let topY = icon.position.y + icon.bounds.height * scale
            if abs(pointInCanvas.x - icon.position.x) <= halfWidth,
               pointInCanvas.y <= topY {
                return true
            }
        }
        return false
    }
}

struct MinimalDockCanvasOverlay: NSViewRepresentable {
    let controller: MinimalWaveTransformController

    func makeNSView(context: Context) -> MinimalDockCanvasView {
        let view = MinimalDockCanvasView(frame: .zero)
        view.waveController = controller
        controller.canvasView = view
        view.configure(spec: controller.spec)
        return view
    }

    func updateNSView(_ view: MinimalDockCanvasView, context: Context) {
        view.waveController = controller
        controller.canvasView = view
        view.configure(spec: controller.spec)
    }

    static func dismantleNSView(_ view: MinimalDockCanvasView, coordinator: ()) {
    }
}
