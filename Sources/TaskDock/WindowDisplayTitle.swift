import Foundation

enum UURemoteWindowPolicy {
    static let bundleIdentifier = "com.netease.uuremote"

    private static let nonDeviceTitles: Set<String> = [
        "uu远程", "网易uu远程", "uuremote", "主窗口", "主界面", "登录", "设置", "偏好设置", "关于"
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

    static func deviceName(fromDisplayLabel label: String) -> String? {
        guard let prefix = label.range(
            of: #"^(?:显示屏|Display)\s*\d+\s*[(（][^）)]+[)）]\s*"#,
            options: [.regularExpression, .caseInsensitive]) else { return nil }
        let name = label[prefix.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    static func isConnectedDeviceWindow(bundleIdentifier: String?, title: String, applicationName: String) -> Bool {
        guard bundleIdentifier == Self.bundleIdentifier else { return false }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare(applicationName) != .orderedSame else { return false }
        return !nonDeviceTitles.contains(trimmed.lowercased())
    }
}

/// Presentation only: raw AX titles remain available for identifying windows.
enum WindowDisplayTitle {
    private static let settingsLabels: Set<String> = [
        "设置", "设定", "設定", "偏好设置", "偏好設定", "系统设置", "系統設定", "选项", "選項",
        "首选项", "偏好设定", "偏好設置", "設置", "首選項", "preferences", "settings", "options",
        "環境設定", "einstellungen", "préférences", "paramètres", "ajustes", "preferencias", "설정"
    ]
    private static let paneLabels: Set<String> = [
        "通用", "常规", "一般", "外观", "外觀", "高级", "進階", "隐私", "隐私与安全性", "隐私与安全",
        "安全性", "安全", "通知", "快捷键", "扩展", "扩展功能", "标签页", "标签", "自动填充", "密码",
        "账户", "帐号", "账号", "帐户", "账户设置", "账号设置", "通用设置", "消息通知", "聊天设置", "文件管理",
        "general", "appearance", "advanced", "privacy", "security", "notifications", "shortcuts",
        "extensions", "tabs", "autofill", "passwords", "accounts", "privacy & security", "profiles"
    ]

    static func isPaneTitle(_ title: String) -> Bool {
        paneLabels.contains(title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func isSettings(_ title: String, app: String, bundle: String?,
                           identifier: String = "", document: String = "", toolbarLabels: [String] = []) -> Bool {
        if bundle == "com.apple.systempreferences" { return true }
        let id = identifier.lowercased()
        if ["preferences", "settings", "prefs", "preferencespanel", "settingspanel"].contains(id)
            || ["preferenceswindow", "settingswindow", "prefswindow", "settingscontroller",
                "preferencescontroller", "settingstoolbar", "preferencestoolbar", "app-settings",
                "swiftui.settings", "com_apple_swiftui_settings"].contains(where: id.contains) { return true }
        let location = document.lowercased()
        if ["chrome://settings", "edge://settings", "brave://settings", "about:preferences",
            "arc://settings", "vivaldi://settings"].contains(where: {
                location == $0 || location.hasPrefix($0 + "/") || location.hasPrefix($0 + "#") || location.hasPrefix($0 + "?")
            }) { return true }
        if location.hasPrefix("file:") || location.hasPrefix("/") { return false }
        let value = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isPaneTitle(value), Set(toolbarLabels.map { $0.lowercased() }.filter(isPaneTitle)).count >= 2 { return true }
        let appName = app.lowercased()
        let parts = value.components(separatedBy: CharacterSet(charactersIn: "-－–—|·:：›>／/•"))
        return parts.contains { part in
            let name = part.trimmingCharacters(in: .whitespaces)
            if settingsLabels.contains(name) { return true }
            if !appName.isEmpty && name.hasPrefix(appName) {
                let suffix = name.dropFirst(appName.count).trimmingCharacters(in: .whitespaces)
                if settingsLabels.contains(suffix) { return true }
            }
            return ["通用设置","常规设置","高级设置","账户设置","账号设置","聊天设置","通知设置","隐私设置",
                    "安全设置","系统偏好设置","应用设置","网络设置","快捷键设置","基本设置","软件设置",
                    "general settings","account settings","app settings","user settings"].contains(name)
        }
    }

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
            if title.caseInsensitiveCompare(applicationName) != .orderedSame,
               let deviceName = UURemoteWindowPolicy.deviceName(from: title) {
                return deviceName
            }
        }
        return title.isEmpty ? applicationName : title
    }
}
