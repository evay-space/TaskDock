import ApplicationServices
import Foundation

/// Reads only the selected note editor in this window; skips the sidebar/list.
final class NotesWindowTitleReader {
    func title(in window: AXUIElement) -> String? {
        let deadline = Date().addingTimeInterval(0.08)
        var remaining = 40
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            guard Date() < deadline else { return nil }
            AXUIElementSetMessagingTimeout(element, 0.025)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value
        }
        func visit(_ element: AXUIElement, depth: Int) -> String? {
            guard depth <= 8, remaining > 0, Date() < deadline else { return nil }
            remaining -= 1
            let role = attribute(element, kAXRoleAttribute) as? String ?? ""
            if role == kAXTextAreaRole {
                // Distinguish the note editor from search fields and other text areas.
                let identifier = attribute(element, kAXIdentifierAttribute) as? String ?? ""
                guard identifier.hasPrefix("Note[") else { return nil }
                return (attribute(element, kAXValueAttribute) as? String)
                    .flatMap(WindowDisplayTitle.noteTitle(from:))
            }
            guard ![kAXTableRole, kAXOutlineRole, kAXToolbarRole, kAXRowRole].contains(role),
                  let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
            // The editor is normally the rightmost child in Notes' split view.
            for child in children.reversed() {
                if let title = visit(child, depth: depth + 1) { return title }
            }
            return nil
        }
        return visit(window, depth: 0)
    }
}

/// Reads the connected remote device name from UU远程's custom top-bar AX children
/// (UU远程 leaves NSWindow.title empty on both its home and remote control windows).
final class UURemoteWindowTitleReader {
    private var cache: [Int: (name: String?, fetchedAt: Date)] = [:]
    private let cacheTTL: TimeInterval = 8.0

    func connectedDeviceName(in window: AXUIElement) -> String? {
        let key = Int(CFHash(window))
        let now = Date()
        if let entry = cache[key], now.timeIntervalSince(entry.fetchedAt) < cacheTTL {
            return entry.name
        }
        let result = readDeviceName(in: window)
        cache[key] = (result, now)
        if cache.count > 16 {
            cache = cache.filter { now.timeIntervalSince($0.value.fetchedAt) < cacheTTL * 2 }
        }
        return result
    }

    private func readDeviceName(in window: AXUIElement) -> String? {
        let deadline = Date().addingTimeInterval(0.025)
        AXUIElementSetMessagingTimeout(window, 0.02)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else { return nil }

        var hasControlMarker = false
        var firstDeviceCandidate: String?
        for child in children.prefix(12) {
            guard Date() < deadline else { break }
            AXUIElementSetMessagingTimeout(child, 0.015)
            var roleRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success,
                  let role = roleRef as? String else { continue }
            if role == kAXImageRole {
                if !hasControlMarker {
                    var descRef: CFTypeRef?
                    if AXUIElementCopyAttributeValue(child, kAXDescriptionAttribute as CFString, &descRef) == .success,
                       let desc = descRef as? String,
                       desc.hasPrefix("control icon") || desc.contains("window tab plus") {
                        hasControlMarker = true
                    }
                }
            } else if role == kAXStaticTextRole, firstDeviceCandidate == nil {
                var valRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(child, kAXValueAttribute as CFString, &valRef) == .success,
                   let text = (valRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty,
                   !text.contains("\n"),
                   text != "控制中心",
                   !text.hasPrefix("显示屏"),
                   !text.lowercased().hasPrefix("display"),
                   text.range(of: #"^\d{2}:\d{2}(:\d{2})?$"#, options: .regularExpression) == nil {
                    firstDeviceCandidate = text
                }
            }
            if hasControlMarker, let firstDeviceCandidate {
                return firstDeviceCandidate
            }
        }
        return hasControlMarker ? firstDeviceCandidate : nil
    }
}
