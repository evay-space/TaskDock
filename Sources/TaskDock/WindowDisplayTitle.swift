import Foundation

enum UURemoteWindowPolicy {
    static let bundleIdentifier = "com.netease.uuremote"

    private static let nonDeviceTitles: Set<String> = [
        "uu远程", "网易uu远程", "uuremote", "主窗口", "登录", "设置", "偏好设置", "关于"
    ]

    static func deviceName(from rawTitle: String) -> String? {
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        title = title.replacingOccurrences(
            of: #"^(?:网易\s*)?(?:UU远程|UURemote|正在控制|远程控制)\s*[-–—:|·]?\s*"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        title = title.replacingOccurrences(
            of: #"\s*[-–—|·]\s*(?:网易\s*)?(?:UU远程|UURemote)\s*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !nonDeviceTitles.contains(title.lowercased()) else { return nil }
        return title
    }

    static func isConnectedDeviceWindow(bundleIdentifier: String?, title: String, applicationName: String) -> Bool {
        guard bundleIdentifier == Self.bundleIdentifier else { return false }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != applicationName else { return false }
        return !nonDeviceTitles.contains(trimmed.lowercased())
    }
}

/// Presentation only: raw AX titles remain available for identifying windows.
enum WindowDisplayTitle {
    static func noteTitle(from body: String) -> String? {
        let firstLine = body.components(separatedBy: .newlines).first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return firstLine.isEmpty ? nil : firstLine
    }

    static func resolve(rawTitle: String, applicationName: String,
                        bundleIdentifier: String?, selectedNoteTitle: String? = nil,
                        uuRemoteDeviceName: String? = nil) -> String {
        var title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if bundleIdentifier == "com.apple.Notes" {
            if let selectedNoteTitle, !selectedNoteTitle.isEmpty { return selectedNoteTitle }
            // Collection windows append the note count. Keep just the collection name.
            title = title.replacingOccurrences(
                of: #"\s*(?:[-–—·]\s*)?\d+\s*(?:个备忘录|条备忘录|notes?)\s*$"#,
                with: "", options: [.regularExpression, .caseInsensitive])
        } else if bundleIdentifier == "com.microsoft.edgemac" {
            // Strip only Edge's trailing performance annotation, never arbitrary page text.
            title = title.replacingOccurrences(
                of: #"\s*[-–—|·]\s*(?:内存使用量高|内存使用量|内存占用高|High memory usage|Memory usage)(?:\s*[:：\-–—]\s*|\s+)?(?:\d+(?:[.,]\d+)?\s*[KMGT]i?B)?(?:[ \t]*(?:\.{3}|…))?(?=\s*[-–—]\s*[^\r\n]+$|$)"#,
                with: "", options: [.regularExpression, .caseInsensitive])
        } else if bundleIdentifier == UURemoteWindowPolicy.bundleIdentifier {
            if let uuRemoteDeviceName, !uuRemoteDeviceName.isEmpty {
                return uuRemoteDeviceName
            }
            if let deviceName = UURemoteWindowPolicy.deviceName(from: title) {
                return deviceName
            }
        }
        return title.isEmpty ? applicationName : title
    }
}
