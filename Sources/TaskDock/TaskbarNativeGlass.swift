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
        wantsLayer = true
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
    }

    required init?(coder: NSCoder) { nil }

    // Animate the shared parent so the native material and hosted content
    // always use the same edges. Limit distortion on large window groups.
    func transitionWidth(from oldWidth: CGFloat, to width: CGFloat, duration: TimeInterval) {
        guard let layer, width > 0 else { return }
        let key = "taskDockSharedWidth"
        let live = layer.animation(forKey: key) == nil ? 1 : (layer.presentation()?.transform.m11 ?? 1)
        layer.removeAnimation(forKey: key)
        guard duration > 0, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let scale = min(1.08, max(0.92, oldWidth * live / width))
        let pivot = layer.bounds.width * (0.5 - layer.anchorPoint.x)
        var start = CATransform3DMakeScale(scale, 1, 1)
        start.m41 = pivot * (1 - scale)
        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: start)
        animation.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        animation.duration = duration * MinimalTaskbarSizing.widthPhase
        if scale < 1 {
            animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
                + duration * MinimalTaskbarSizing.iconPhase
            animation.fillMode = .backwards
        }
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        layer.add(animation, forKey: key)
    }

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
    private let glassMask = CALayer()
    private let blurMask = CALayer()
    private let tintLayer = CALayer()
    private var tintOpacity: Double = 0
    private var maskedBounds: CGRect?
    private var maskedCornerRadius: CGFloat?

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
        guard window?.contentView is TaskbarNativeContentView else { return }
        synchronizeGlass()
    }

    func configure(cornerRadius: CGFloat, opacity: Double, tintOpacity: Double = 0,
                   leadingInset: CGFloat = 0, trailingInset: CGFloat = 0) {
        self.leadingInset = leadingInset
        self.trailingInset = trailingInset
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
        synchronizeGlass()
    }

    func updateLiveInsets(leading: CGFloat, trailing: CGFloat) {
        let insetsChanged = leadingInset != leading || trailingInset != trailing
        leadingInset = leading
        trailingInset = trailing
        if window?.contentView is TaskbarNativeContentView {
            if insetsChanged {
                synchronizeGlass()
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
        synchronizeGlass()
    }

    override func layout() {
        super.layout()
        synchronizeGlass()
    }

    func detachGlass() {
        removeWindowObservers()
        glass.removeFromSuperview()
        backdropBlur?.removeFromSuperview()
        tintView.removeFromSuperview()
    }

    private func synchronizeGlass() {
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

        applyPillFrame(CGRect(x: anchorFrame.minX + leadingInset, y: anchorFrame.minY,
            width: max(0, anchorFrame.width - leadingInset - trailingInset), height: anchorFrame.height))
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
