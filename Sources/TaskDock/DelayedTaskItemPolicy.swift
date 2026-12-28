import Foundation

enum DelayedTaskItemPolicy {
    static let duration: TimeInterval = 10

    private static let mediaTitles: Set<String> = [
        "图片", "视频", "图片和视频", "图片预览", "视频播放", "图片查看器", "视频播放器",
        "相片和影片", "圖片和影片", "圖片預覽",
        "image preview", "video player", "images and videos"
    ]

    static func pendingWindows(_ qualifyingIDs: Set<String>, previouslySeen: Set<String>,
                               pending: [String: Date], now: Date) -> [String: Date] {
        var next = pending.filter { id, firstSeen in
            qualifyingIDs.contains(id) && now.timeIntervalSince(firstSeen) < duration
        }
        for id in qualifyingIDs.subtracting(previouslySeen) {
            next[id] = now
        }
        return next
    }

    enum Viewer: Equatable {
        case media
        case history(String)
    }

    static func viewer(for raw: String) -> Viewer? {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = title.lowercased()
        if mediaTitles.contains(lower) { return .media }
        if ["聊天记录", "聊天記錄", "chat history"].contains(lower) { return .history(title) }
        let groupLabels = ["群聊天记录", "群聊记录", "群聊的聊天记录", "群組聊天記錄", "群聊天記錄", "group chat history"]
        let separators = CharacterSet(charactersIn: " -－–—:：|·")
        for label in groupLabels + ["聊天记录", "聊天記錄", "chat history"] {
            if lower == label { return .history(title) }
            if lower.hasPrefix(label) {
                let rest = title.dropFirst(label.count)
                if let first = rest.unicodeScalars.first, separators.contains(first) || "（(「“".unicodeScalars.contains(first) {
                    let name = String(rest).trimmingCharacters(in: separators)
                    return .history(name.isEmpty ? title : name)
                }
            }
            if lower.hasSuffix(label) && (groupLabels.contains(label) || lower.dropLast(label.count).last.map({ "-－–—:：|· ".contains($0) }) == true) {
                let name = String(title.dropLast(label.count)).trimmingCharacters(in: separators)
                return .history(name.isEmpty ? title : name)
            }
        }
        for suffix in ["的聊天记录", "的聊天記錄", " - chat history"] where lower.hasSuffix(suffix) {
            var name = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if !suffix.hasPrefix(" "), name.hasPrefix("与") || name.hasPrefix("與") {
                name = String(name.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            for (left, right) in [("\"", "\""), ("“", "”"), ("「", "」")] {
                if name.count > 2 && name.hasPrefix(left) && name.hasSuffix(right) {
                    name = String(name.dropFirst().dropLast())
                    break
                }
            }
            return .history(name.isEmpty ? title : name)
        }
        return nil
    }

    static func matchesWeChatViewer(title: String) -> Bool {
        viewer(for: title) != nil
    }
}
