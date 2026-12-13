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

/// Reads UU Remote's native toolbar and statistics overlay without opening either.
final class UURemoteWindowTitleReader {
    struct Session {
        let name: String?
        let metrics: UURemoteConnectionMetrics
    }

    private var cache: [Int: (session: Session?, fetchedAt: TimeInterval)] = [:]
    private let sessionCacheTTL: TimeInterval = 3
    private let inactiveCacheTTL: TimeInterval = 8

    func session(in window: AXUIElement) -> Session? {
        let key = Int(CFHash(window))
        let now = ProcessInfo.processInfo.systemUptime
        if let entry = cache[key],
           now - entry.fetchedAt < (entry.session == nil ? inactiveCacheTTL : sessionCacheTTL) {
            return entry.session
        }
        let result = readSession(in: window)
        cache[key] = (result, now)
        if cache.count > 16 {
            cache = cache.filter { now - $0.value.fetchedAt < inactiveCacheTTL * 2 }
        }
        return result
    }

    private func readSession(in window: AXUIElement) -> Session? {
        var deadline = ProcessInfo.processInfo.systemUptime + 0.04
        var remaining = 32

        func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }

        AXUIElementSetMessagingTimeout(window, 0.012)
        let top = (attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(16)
        var markers = false
        var deviceName: String?
        var readings: [String] = []
        var containers: [AXUIElement] = []

        func read(_ child: AXUIElement, depth: Int) {
            guard remaining > 0, ProcessInfo.processInfo.systemUptime < deadline else { return }
            remaining -= 1
            AXUIElementSetMessagingTimeout(child, 0.012)
            let role = attribute(child, kAXRoleAttribute) as? String ?? ""
            if role == kAXImageRole {
                let description = (attribute(child, kAXDescriptionAttribute) as? String ?? "").lowercased()
                if description.hasPrefix("control icon") || description.contains("window tab plus") {
                    markers = true
                }
            } else if [kAXStaticTextRole, kAXTextAreaRole, "AXUnknown"].contains(role) {
                let keys = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]
                guard let text = keys.lazy.compactMap({ key in
                    (attribute(child, key) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }).first(where: { !$0.isEmpty && $0.count <= 320 }) else { return }

                if let host = UURemoteWindowPolicy.deviceName(fromDisplayLabel: text), depth == 0 {
                    deviceName = host
                    return
                }
                // A network overlay may be exposed as one text element or split label/value elements.
                guard role == kAXStaticTextRole || UURemoteConnectionMetrics.isMetricLabel(text) else { return }
                readings.append(text)
                if depth == 0, deviceName == nil, !text.contains("\n"),
                   !UURemoteConnectionMetrics.isMetricLabel(text),
                   text.range(of: #"^(控制中心|当前|显示屏.*|display.*|\d{2}:\d{2}(?::\d{2})?)$"#,
                              options: [.regularExpression, .caseInsensitive]) == nil,
                   text.range(of: #"^[\d.:% ％–—-]+$"#, options: .regularExpression) == nil {
                    deviceName = text
                }
            } else if depth < 2 && [kAXToolbarRole, kAXGroupRole, "AXPopover"].contains(role) {
                if depth == 0 { containers.append(child) }
                else if let children = attribute(child, kAXChildrenAttribute) as? [AXUIElement] {
                    for item in children.prefix(10) { read(item, depth: depth + 1) }
                }
            }
        }

        for child in top { read(child, depth: 0) }
        guard markers else { return nil }
        deadline = ProcessInfo.processInfo.systemUptime + 0.025
        for container in containers {
            if let children = attribute(container, kAXChildrenAttribute) as? [AXUIElement] {
                for child in children.prefix(10) { read(child, depth: 1) }
            }
        }
        return Session(name: deviceName ?? "远程会话", metrics: .parse(readings))
    }
}
