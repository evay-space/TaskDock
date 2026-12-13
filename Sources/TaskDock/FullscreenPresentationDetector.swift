import AppKit
import ApplicationServices
import CoreGraphics

/// Full-screen video can use a borderless window instead of AXFullScreen.
/// Window-server bounds cover both cases without treating an ordinary zoomed
/// window (which stops at the menu bar) or a floating HUD overlay (such as
/// ChatGPT Computer Use's layer-3 border window) as full screen.
enum FullscreenPresentationDetector {
    private static let mainMenuWindowLayer = Int(CGWindowLevelForKey(.mainMenuWindow))

    static func isCoveringTaskbarScreen(excludingPID: pid_t, screen: NSScreen?) -> Bool {
        guard let screen,
              let frontmost = NSWorkspace.shared.frontmostApplication,
              frontmost.processIdentifier != excludingPID,
              !isScreenCaptureOverlay(bundleIdentifier: frontmost.bundleIdentifier),
              let displayNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return false
        }
        let frontmostPID = frontmost.processIdentifier
        let displayFrame = CGDisplayBounds(CGDirectDisplayID(displayNumber.uint32Value))
        guard displayFrame.width > 0, displayFrame.height > 0,
              let entries = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
              ) as? [[String: Any]] else { return false }

        struct CandidateWindow {
            let frame: CGRect
            let layer: Int
        }

        let candidates = entries.compactMap { entry -> CandidateWindow? in
            guard (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == frontmostPID,
                  let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer >= 0,
                  (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0.5,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let windowFrame = CGRect(dictionaryRepresentation: bounds),
                  coversDisplay(windowFrame, displayFrame, allowingTopInset: true) else { return nil }
            return CandidateWindow(frame: windowFrame, layer: layer)
        }
        guard !candidates.isEmpty else { return false }

        // Dedicated presentation / shielding windows above the menu bar (e.g. Keynote,
        // PowerPoint slideshow, full-screen games) cover the entire display directly.
        if candidates.contains(where: { $0.layer >= mainMenuWindowLayer && coversDisplay($0.frame, displayFrame) }) {
            return true
        }

        // Ignore floating auxiliary overlays (layer 1..<mainMenuWindowLayer, such as
        // ChatGPT Computer Use's full-screen layer-3 HUD border) unless AX confirms
        // a real full-screen window on this display.
        if AXIsProcessTrusted() {
            let app = AXUIElementCreateApplication(frontmostPID)
            var axCandidates: [AXUIElement] = []
            for attr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
                var value: CFTypeRef?
                if AXUIElementCopyAttributeValue(app, attr as CFString, &value) == .success,
                   let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                    let element = value as! AXUIElement
                    if !axCandidates.contains(where: { CFEqual($0, element) }) {
                        axCandidates.append(element)
                    }
                }
            }
            var listRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &listRef) == .success,
               let allWindows = listRef as? [AXUIElement] {
                for element in allWindows where !axCandidates.contains(where: { CFEqual($0, element) }) {
                    axCandidates.append(element)
                }
            }

            if !axCandidates.isEmpty {
                for window in axCandidates {
                    guard let axFrame = axWindowFrame(window) else { continue }
                    var fullscreenRef: CFTypeRef?
                    let isAXFullScreen = AXUIElementCopyAttributeValue(
                        window, "AXFullScreen" as CFString, &fullscreenRef
                    ) == .success && (fullscreenRef as? Bool == true)

                    var subroleRef: CFTypeRef?
                    let subrole = AXUIElementCopyAttributeValue(
                        window, kAXSubroleAttribute as CFString, &subroleRef
                    ) == .success ? (subroleRef as? String) : nil

                    guard isAXFullScreen || subrole == kAXStandardWindowSubrole else { continue }
                    if coversDisplay(axFrame, displayFrame, allowingTopInset: isAXFullScreen) {
                        return true
                    }
                }
                return false
            }
        }

        // Fallback for non-AX full-screen apps (e.g. pure Metal/SDL games): require
        // a normal-layer window covering the display while the menu bar is hidden.
        let menuBarVisible = isMenuBarVisible(on: displayFrame, in: entries)
        return !menuBarVisible && candidates.contains(where: { $0.layer == 0 && coversDisplay($0.frame, displayFrame) })
    }

    private static func axWindowFrame(_ window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              let posRef, CFGetTypeID(posRef) == AXValueGetTypeID(),
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let sizeRef, CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posRef as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeRef as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func isMenuBarVisible(on display: CGRect, in entries: [[String: Any]]) -> Bool {
        entries.contains { entry in
            guard let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer == mainMenuWindowLayer,
                  (entry[kCGWindowOwnerName as String] as? String) == "Window Server",
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
            return abs(frame.minX - display.minX) <= 4
                && abs(frame.minY - display.minY) <= 4
                && abs(frame.width - display.width) <= 8
                && frame.height >= 16 && frame.height <= 64
        }
    }

    static func isScreenCaptureOverlay(bundleIdentifier: String?) -> Bool {
        switch bundleIdentifier?.lowercased() {
        case "com.apple.screencaptureui", "com.apple.screenshot", "cn.better365.ishotpro", "cn.better365.ishot":
            return true
        default:
            return false
        }
    }

    static func coversDisplay(_ window: CGRect, _ display: CGRect, allowingTopInset: Bool = false) -> Bool {
        let tolerance: CGFloat = 4
        let topInset = window.minY - display.minY
        return abs(window.minX - display.minX) <= tolerance
            && topInset >= -tolerance && topInset <= (allowingTopInset ? 64 : tolerance)
            && abs(window.maxX - display.maxX) <= tolerance
            && abs(window.maxY - display.maxY) <= tolerance
    }
}
