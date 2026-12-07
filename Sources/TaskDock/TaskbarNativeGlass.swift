import AppKit
import ObjectiveC.runtime

/// Private appearance experiment is isolated to our nonactivating taskbar panels.
/// Unsupported systems keep NSPanel's original implementation.
class TaskbarAppearancePanel: NSPanel {
    var permitsExperimentalGlass = false
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

enum TaskbarExperimentalGlass {
    static let clarityKey = "taskdock.customGlassClarityV1"

    static func normalizedClarity(_ value: Double) -> Double {
        value.isFinite ? min(1, max(0, value)) : 1
    }
    private static var appliedManualTint: Double?
    private static var preferenceObserver: NSObjectProtocol?
    private static let systemTintKey = "NSGlassTintAmount"

    /// Override only this process; the saved slider is authoritative even when an
    /// older installation still has the retired follow-system preference.
    static func installPreferenceIsolation() {
        synchronizePreferenceIsolation()
        guard preferenceObserver == nil else { return }
        preferenceObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in synchronizePreferenceIsolation() }
    }

    static func synchronizePreferenceIsolation() {
        guard isSupported else { return }
        let defaults = UserDefaults.standard
        let clarity = (defaults.object(forKey: clarityKey) as? NSNumber)?.doubleValue ?? 1
        let tint = 1 - normalizedClarity(clarity)
        guard appliedManualTint != tint else { return }
        appliedManualTint = tint
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        domain[systemTintKey] = tint
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
        refreshNativeMaterial()
    }

    private static func refreshNativeMaterial() {
        NotificationCenter.default.post(
            name: Notification.Name("NSGlassEffectDiffusionDidChangeNotification"), object: nil)
    }

    static var isSupported: Bool { panelType != nil }
    private static let panelType: NSPanel.Type? = {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27 else { return nil }
        let selector = NSSelectorFromString("_hasActiveAppearance")
        guard let method = class_getInstanceMethod(NSPanel.self, selector),
              let encoding = method_getTypeEncoding(method),
              String(cString: encoding).hasPrefix("B"),
              method_getNumberOfArguments(method) == 2,
              let subclass = objc_allocateClassPair(TaskbarAppearancePanel.self, "TaskDockExperimentalAppearancePanel", 0) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let getter: @convention(block) (AnyObject) -> Bool = { object in
            if let panel = object as? TaskbarAppearancePanel,
               panel.permitsExperimentalGlass { return true }
            return original(object, selector)
        }
        let implementation = imp_implementationWithBlock(getter)
        guard class_addMethod(subclass, selector, implementation, encoding) else {
            imp_removeBlock(implementation)
            objc_disposeClassPair(subclass)
            return nil
        }
        objc_registerClassPair(subclass)
        return subclass as? NSPanel.Type
    }()

    static func makePanel() -> NSPanel {
        (panelType ?? TaskbarAppearancePanel.self).init(contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    }
}


/// Glass is a native sibling beneath the hosting view, never an offscreen SwiftUI image.
final class TaskbarNativeContentView: NSView {
    let hosting: NSView
    weak var glassAnchor: TaskbarGlassAnchorView?

    init(hosting: NSView) {
        self.hosting = hosting
        super.init(frame: hosting.frame)
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
    }

    required init?(coder: NSCoder) { nil }

    func attachGlass(_ glass: NSView) {
        guard glass.superview !== self else { return }
        addSubview(glass, positioned: .below, relativeTo: hosting)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        glassAnchor?.synchronizeAfterWindowGeometryChange()
    }

    override func layout() {
        super.layout()
        glassAnchor?.synchronizeAfterWindowGeometryChange()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

private final class GlassTintOverlayView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// SwiftUI only places this invisible anchor. AppKit owns the actual glass rendering.
final class TaskbarGlassAnchorView: NSView {
    private var glass: NSView
    private let backdropBlur: NSVisualEffectView?
    private let tintView: GlassTintOverlayView
    private var appliedCornerRadius: CGFloat?
    private var leadingInset: CGFloat = 0
    private var trailingInset: CGFloat = 0
    private var animatesWidthChanges = false
    private let glassMask = CALayer()
    private let blurMask = CALayer()
    private let tintLayer = CALayer()
    private var tintOpacity: Double = 0
    private var maskedBounds: CGRect?
    private var maskedCornerRadius: CGFloat?

    // Screen-X anchored pill bounds for smooth 120Hz width transitions across panel resizes.
    private var currentScreenMinX: CGFloat?
    private var currentScreenMaxX: CGFloat?
    private var animStartScreenMinX: CGFloat = 0
    private var animStartScreenMaxX: CGFloat = 0
    private var animTargetScreenMinX: CGFloat = 0
    private var animTargetScreenMaxX: CGFloat = 0
    private var animStartTime: CFTimeInterval?
    private var widthDisplayLink: AnyObject?
    private var widthTimer: Timer?
    private weak var lastWindow: NSWindow?
    private var lastAnchorHeight: CGFloat = 0
    private var lastAnchorY: CGFloat = 0
    private var windowResizeObserver: NSObjectProtocol?
    private var windowMoveObserver: NSObjectProtocol?

    private static func makeGlass() -> NSView {
        if #available(macOS 26, *) {
            let effect = NSGlassEffectView(frame: .zero)
            effect.style = .clear
            return effect
        } else {
            let effect = NSVisualEffectView(frame: .zero)
            effect.material = .popover
            effect.state = .active
            effect.blendingMode = .behindWindow
            effect.wantsLayer = true
            effect.layer?.masksToBounds = true
            return effect
        }
    }

    private static func makeBackdropBlur() -> NSVisualEffectView? {
        guard #available(macOS 26, *) else { return nil }
        let effect = NSVisualEffectView(frame: .zero)
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.appearance = TaskDockAppearance.fixed
        effect.alphaValue = 0.7
        effect.wantsLayer = true
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        return effect
    }

    override init(frame: NSRect) {
        glass = Self.makeGlass()
        backdropBlur = Self.makeBackdropBlur()
        tintView = GlassTintOverlayView(frame: .zero)
        tintView.wantsLayer = true
        tintView.layer?.masksToBounds = false
        glassMask.backgroundColor = NSColor.black.cgColor
        glassMask.cornerCurve = .continuous
        blurMask.backgroundColor = NSColor.black.cgColor
        blurMask.cornerCurve = .continuous
        tintLayer.cornerCurve = .continuous
        tintView.layer?.addSublayer(tintLayer)
        super.init(frame: frame)
    }

    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { nil }
    deinit {
        stopWidthAnimation()
        removeWindowObservers()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func removeWindowObservers() {
        if let windowResizeObserver {
            NotificationCenter.default.removeObserver(windowResizeObserver)
            self.windowResizeObserver = nil
        }
        if let windowMoveObserver {
            NotificationCenter.default.removeObserver(windowMoveObserver)
            self.windowMoveObserver = nil
        }
    }

    private func installWindowObservers(for window: NSWindow?) {
        removeWindowObservers()
        guard let window else { return }
        windowResizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: .main
        ) { [weak self] _ in
            self?.synchronizeAfterWindowGeometryChange()
        }
        windowMoveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: window, queue: .main
        ) { [weak self] _ in
            self?.synchronizeAfterWindowGeometryChange()
        }
    }

    func synchronizeAfterWindowGeometryChange() {
        guard let window, let root = window.contentView as? TaskbarNativeContentView else { return }
        guard animatesWidthChanges else {
            synchronizeGlass(fromLiveWave: false)
            return
        }
        let anchorFrame = convert(bounds, to: root)
        let hidden = isHiddenOrHasHiddenAncestor || bounds.isEmpty
        lastAnchorY = anchorFrame.minY
        lastAnchorHeight = anchorFrame.height

        if let backdropBlur, backdropBlur.isHidden != hidden { backdropBlur.isHidden = hidden }
        if glass.isHidden != hidden { glass.isHidden = hidden }
        if tintView.isHidden != hidden { tintView.isHidden = hidden }

        guard !hidden else { return }

        if animStartTime != nil {
            tickWidthAnimation(now: CACurrentMediaTime())
        } else {
            let windowMinX = window.frame.minX
            let targetScreenMinX = windowMinX + anchorFrame.minX + leadingInset
            let targetScreenMaxX = windowMinX + anchorFrame.maxX - trailingInset
            currentScreenMinX = targetScreenMinX
            currentScreenMaxX = targetScreenMaxX
            applyScreenBounds(
                minX: targetScreenMinX,
                maxX: targetScreenMaxX,
                windowMinX: windowMinX,
                rootWidth: root.bounds.width
            )
        }
    }

    func configure(cornerRadius: CGFloat, opacity: Double, tintOpacity: Double = 0,
                   leadingInset: CGFloat = 0, trailingInset: CGFloat = 0,
                   animatesWidthChanges: Bool = false) {
        self.leadingInset = leadingInset
        self.trailingInset = trailingInset
        self.animatesWidthChanges = animatesWidthChanges
        if !animatesWidthChanges {
            stopWidthAnimation()
        }
        if self.tintOpacity != tintOpacity {
            self.tintOpacity = tintOpacity
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tintLayer.backgroundColor = NSColor.black.withAlphaComponent(CGFloat(min(1, max(0, tintOpacity)))).cgColor
            tintLayer.isHidden = tintOpacity <= 0.001
            CATransaction.commit()
        }
        if appliedCornerRadius != cornerRadius {
            appliedCornerRadius = cornerRadius
            if #available(macOS 26, *), let effect = glass as? NSGlassEffectView {
                effect.cornerRadius = cornerRadius
            } else {
                glass.layer?.cornerRadius = cornerRadius
            }
            backdropBlur?.layer?.cornerRadius = cornerRadius
        }
        let alpha = CGFloat(min(1, max(0, opacity)))
        if glass.alphaValue != alpha { glass.alphaValue = alpha }
        synchronizeGlass(fromLiveWave: false)
    }

    func updateLiveInsets(leading: CGFloat, trailing: CGFloat) {
        let insetsChanged = leadingInset != leading || trailingInset != trailing
        leadingInset = leading
        trailingInset = trailing
        if window?.contentView is TaskbarNativeContentView {
            if insetsChanged || animStartTime != nil {
                synchronizeGlass(fromLiveWave: true)
            }
        } else if insetsChanged {
            let visible = CGRect(x: leadingInset, y: 0,
                width: max(0, bounds.width - leadingInset - trailingInset), height: bounds.height)
            updateMask(canvasSize: bounds.size, visible: visible)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installWindowObservers(for: window)
        if let root = window?.contentView as? TaskbarNativeContentView {
            root.glassAnchor = self
        }
        synchronizeGlass(fromLiveWave: false)
    }

    override func layout() {
        super.layout()
        synchronizeGlass(fromLiveWave: false)
    }

    func detachGlass() {
        stopWidthAnimation()
        removeWindowObservers()
        currentScreenMinX = nil
        currentScreenMaxX = nil
        glass.removeFromSuperview()
        backdropBlur?.removeFromSuperview()
        tintView.removeFromSuperview()
    }

    private func synchronizeGlass(fromLiveWave: Bool) {
        guard let window, let root = window.contentView as? TaskbarNativeContentView else {
            detachGlass()
            return
        }
        if root.glassAnchor !== self { root.glassAnchor = self }
        let anchorFrame = convert(bounds, to: root)
        let hidden = isHiddenOrHasHiddenAncestor || bounds.isEmpty

        if let backdropBlur {
            root.attachGlass(backdropBlur)
            if backdropBlur.isHidden != hidden { backdropBlur.isHidden = hidden }
        }
        root.attachGlass(glass)
        if glass.isHidden != hidden { glass.isHidden = hidden }
        root.attachGlass(tintView)
        if tintView.isHidden != hidden { tintView.isHidden = hidden }

        if !animatesWidthChanges || hidden {
            stopWidthAnimation()
            currentScreenMinX = nil
            currentScreenMaxX = nil
            let visible = CGRect(
                x: anchorFrame.minX + leadingInset,
                y: anchorFrame.minY,
                width: max(0, anchorFrame.width - leadingInset - trailingInset),
                height: anchorFrame.height
            )
            applyPillFrame(visible)
            return
        }

        let targetLocalMinX = anchorFrame.minX + leadingInset
        let targetLocalMaxX = anchorFrame.maxX - trailingInset
        let windowMinX = window.frame.minX
        let targetScreenMinX = windowMinX + targetLocalMinX
        let targetScreenMaxX = windowMinX + targetLocalMaxX

        let geometryReset = lastWindow !== window
            || abs(lastAnchorHeight - anchorFrame.height) >= 0.5
            || abs(lastAnchorY - anchorFrame.minY) >= 0.5
        lastWindow = window
        lastAnchorHeight = anchorFrame.height
        lastAnchorY = anchorFrame.minY

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if geometryReset || reduceMotion || currentScreenMinX == nil || currentScreenMaxX == nil {
            stopWidthAnimation()
            currentScreenMinX = targetScreenMinX
            currentScreenMaxX = targetScreenMaxX
            applyScreenBounds(minX: targetScreenMinX, maxX: targetScreenMaxX,
                windowMinX: windowMinX, rootWidth: root.bounds.width)
            return
        }

        if fromLiveWave {
            if animStartTime != nil {
                animTargetScreenMinX = targetScreenMinX
                animTargetScreenMaxX = targetScreenMaxX
                tickWidthAnimation(now: CACurrentMediaTime())
            } else {
                currentScreenMinX = targetScreenMinX
                currentScreenMaxX = targetScreenMaxX
                applyScreenBounds(minX: targetScreenMinX, maxX: targetScreenMaxX,
                    windowMinX: windowMinX, rootWidth: root.bounds.width)
            }
            return
        }

        // Layout/configure update: animate smoothly if screen-space pill bounds changed.
        let referenceMinX = animStartTime != nil ? animTargetScreenMinX : (currentScreenMinX ?? targetScreenMinX)
        let referenceMaxX = animStartTime != nil ? animTargetScreenMaxX : (currentScreenMaxX ?? targetScreenMaxX)
        let changed = abs(targetScreenMinX - referenceMinX) >= 0.5 || abs(targetScreenMaxX - referenceMaxX) >= 0.5
        if changed {
            let now = CACurrentMediaTime()
            if animStartTime != nil {
                // Capture current live interpolated edge before retargeting.
                let live = interpolatedScreenRange(at: now)
                currentScreenMinX = live.minX
                currentScreenMaxX = live.maxX
            }
            animStartScreenMinX = currentScreenMinX ?? targetScreenMinX
            animStartScreenMaxX = currentScreenMaxX ?? targetScreenMaxX
            animTargetScreenMinX = targetScreenMinX
            animTargetScreenMaxX = targetScreenMaxX
            animStartTime = now
            startWidthAnimation()
            tickWidthAnimation(now: now)
        } else if animStartTime != nil {
            tickWidthAnimation(now: CACurrentMediaTime())
        } else {
            currentScreenMinX = targetScreenMinX
            currentScreenMaxX = targetScreenMaxX
            applyScreenBounds(
                minX: targetScreenMinX,
                maxX: targetScreenMaxX,
                windowMinX: windowMinX,
                rootWidth: root.bounds.width
            )
        }
    }

    private func interpolatedScreenRange(at now: CFTimeInterval) -> (minX: CGFloat, maxX: CGFloat, finished: Bool) {
        guard let start = animStartTime else {
            return (animTargetScreenMinX, animTargetScreenMaxX, true)
        }
        let duration = max(0.01, MinimalTaskbarSizing.widthAnimationDuration)
        let raw = min(1, max(0, CGFloat((now - start) / duration)))
        // Crisp ease-out quartic: reaches ~80% in the first 35ms so the glass pill
        // hugs disappearing task capsules immediately with zero trailing lag.
        let eased = 1 - pow(1 - raw, 4)
        let minX = animStartScreenMinX + (animTargetScreenMinX - animStartScreenMinX) * eased
        let maxX = animStartScreenMaxX + (animTargetScreenMaxX - animStartScreenMaxX) * eased
        return (minX, maxX, raw >= 1)
    }

    private func startWidthAnimation() {
        guard widthDisplayLink == nil && widthTimer == nil else { return }
        if #available(macOS 14, *) {
            let link = displayLink(target: self, selector: #selector(widthDisplayTick))
            link.add(to: .main, forMode: .common)
            widthDisplayLink = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                self?.tickWidthAnimation(now: CACurrentMediaTime())
            }
            widthTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func stopWidthAnimation() {
        if #available(macOS 14, *) {
            (widthDisplayLink as? CADisplayLink)?.invalidate()
        }
        widthDisplayLink = nil
        widthTimer?.invalidate()
        widthTimer = nil
        animStartTime = nil
    }

    @available(macOS 14, *)
    @objc private func widthDisplayTick() {
        tickWidthAnimation(now: CACurrentMediaTime())
    }

    private func tickWidthAnimation(now: CFTimeInterval) {
        guard let window, let root = window.contentView as? TaskbarNativeContentView else {
            stopWidthAnimation()
            return
        }
        let result = interpolatedScreenRange(at: now)
        currentScreenMinX = result.minX
        currentScreenMaxX = result.maxX
        applyScreenBounds(
            minX: result.minX,
            maxX: result.maxX,
            windowMinX: window.frame.minX,
            rootWidth: root.bounds.width
        )
        if result.finished {
            stopWidthAnimation()
        }
    }

    private func applyScreenBounds(minX: CGFloat, maxX: CGFloat, windowMinX: CGFloat, rootWidth: CGFloat) {
        let localMinX = max(0, min(rootWidth, minX - windowMinX))
        let localMaxX = max(localMinX, min(rootWidth, maxX - windowMinX))
        let visible = CGRect(
            x: localMinX,
            y: lastAnchorY,
            width: max(0, localMaxX - localMinX),
            height: lastAnchorHeight
        )
        applyPillFrame(visible)
    }

    /// Size NSGlassEffectView directly to the visible pill rect so macOS Liquid Glass
    /// renders its full 360° specular rim and corner refraction on both ends, while
    /// keeping NSVisualEffectView (`backdropBlur`) and `tintView` at full root width
    /// with GPU-only CALayer masking/frames to avoid WindowServer blur reallocations.
    private func applyPillFrame(_ visible: CGRect) {
        let radius = min(appliedCornerRadius ?? 0, visible.width / 2, visible.height / 2)
        let rootWidth = window?.contentView?.bounds.width ?? visible.maxX
        let fullContainer = CGRect(x: 0, y: visible.minY, width: max(rootWidth, visible.maxX), height: visible.height)
        let localVisible = CGRect(x: visible.minX, y: 0, width: visible.width, height: visible.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if glass.layer?.mask != nil { glass.layer?.mask = nil }
        maskedBounds = nil
        if let backdropBlur {
            if backdropBlur.frame != fullContainer { backdropBlur.frame = fullContainer }
            blurMask.frame = localVisible
            blurMask.cornerRadius = radius
            if backdropBlur.layer?.mask !== blurMask {
                backdropBlur.layer?.mask = blurMask
            }
        }
        if glass.frame != visible { glass.frame = visible }
        if #available(macOS 26, *), let effect = glass as? NSGlassEffectView {
            if effect.cornerRadius != radius { effect.cornerRadius = radius }
        } else if glass.layer?.cornerRadius != radius {
            glass.layer?.cornerRadius = radius
        }
        if tintView.frame != fullContainer { tintView.frame = fullContainer }
        if tintLayer.frame != localVisible { tintLayer.frame = localVisible }
        if tintLayer.cornerRadius != radius { tintLayer.cornerRadius = radius }
        CATransaction.commit()
    }

    // The visible pill can grow without resizing either native effect view on
    // every display frame. Clip both effects to the same animated outline.
    private func updateMask(canvasSize: CGSize, visible: CGRect) {
        let canvas = CGRect(origin: .zero, size: canvasSize)
        let radius = min(appliedCornerRadius ?? 0, visible.width / 2, visible.height / 2)
        if visible == canvas {
            if maskedBounds != nil {
                glass.layer?.mask = nil
                backdropBlur?.layer?.mask = nil
                maskedBounds = nil
            }
            if tintLayer.frame != canvas || tintLayer.cornerRadius != radius {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                tintLayer.frame = canvas
                tintLayer.cornerRadius = radius
                CATransaction.commit()
            }
            return
        }
        let changed = maskedBounds != visible || maskedCornerRadius != radius
        guard changed else { return }
        maskedBounds = visible
        maskedCornerRadius = radius
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glassMask.frame = visible
        glassMask.cornerRadius = radius
        blurMask.frame = visible
        blurMask.cornerRadius = radius
        tintLayer.frame = visible
        tintLayer.cornerRadius = radius
        if glass.layer?.mask !== glassMask {
            glass.wantsLayer = true
            glass.layer?.mask = glassMask
        }
        if let backdropBlur, backdropBlur.layer?.mask !== blurMask {
            backdropBlur.layer?.mask = blurMask
        }
        CATransaction.commit()
    }
}
