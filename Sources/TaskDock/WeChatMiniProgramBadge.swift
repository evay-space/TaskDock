import SwiftUI

enum WeChatMiniProgramPolicy {
    static func matches(bundle: String?, title: String, identifier: String?) -> Bool {
        guard let bundle, !title.isEmpty else { return false }
        if bundle == "com.tencent.flue.WeApp" { return true }
        guard bundle == "com.tencent.xinWeChat" || bundle == "com.tencent.flue.WeChatAppEx" else { return false }
        if title.hasPrefix("语音聊天") || title.hasPrefix("视频聊天") { return false }
        let key = identifier?.lowercased() ?? ""
        if ["miniprogram", "mini_program", "miniapp", "weapp", "appbrand"].contains(where: key.contains) {
            return true
        }
        return title.range(of: #"^(微信)?小程序\s*[-－—:：]\s*.+|.+\s+[-－—]\s*(微信)?小程序$"#,
                           options: .regularExpression) != nil
    }
}

extension WindowModel {
    private var weChatViewer: DelayedTaskItemPolicy.Viewer? {
        guard bundleIdentifier == WeChatVoiceChatPolicy.bundleIdentifier else { return nil }
        return DelayedTaskItemPolicy.viewer(for: rawTitle)
    }

    var taskbarDisplayTitle: String {
        if case let .history(name) = weChatViewer { return name }
        let display = TaskbarItemSizing.displayTitle(title, bundleIdentifier: bundleIdentifier)
        if isSettingsWindow, display.unicodeScalars.first?.value == 0x2699 {
            return String(display.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return display
    }

    var weChatBadge: WeChatWindowBadge? {
        guard !isSettingsWindow else { return nil }
        if WeChatVoiceChatPolicy.matches(self) { return .voice }
        switch weChatViewer {
        case .media: return .photo
        case .history: return .history
        case nil: return isWeChatMiniProgram ? .miniProgram : nil
        }
    }
}

enum TaskWindowTitle {
    static func title(_ value: String, settings: Bool, size: CGFloat, symbolColor: Color = .primary) -> Text {
        guard settings else { return Text(value) }
        return Text(Image(systemName: "gearshape.fill"))
            .font(.system(size: size * 0.87, weight: .medium))
            .baselineOffset(size * 0.04)
            .foregroundColor(symbolColor) + Text("\u{202F}") + Text(value)
    }

    @ViewBuilder
    static func taskTitle(_ value: String, settings: Bool, badge: WeChatWindowBadge?, size: CGFloat,
                          shadow: Color, radius: CGFloat) -> some View {
        if settings {
            title(value, settings: true, size: size)
                .background {
                    title(value, settings: true, size: size, symbolColor: .clear)
                        .foregroundColor(shadow)
                        .blur(radius: radius)
                        .accessibilityHidden(true)
                }
        } else {
            let label = value.hasSuffix("+") ? String(value.dropLast()) + "\u{2060}+" : value
            HStack(alignment: .firstTextBaseline, spacing: size * 0.18) {
                if let badge {
                    WeChatCornerBadge(kind: badge, size: size)
                        .alignmentGuide(.firstTextBaseline) { $0.height * 0.88 }
                }
                Text(label).shadow(color: shadow, radius: radius)
            }
        }
    }
}

enum WeChatWindowBadge: CaseIterable {
    case miniProgram, voice, photo, history

    var label: String {
        switch self {
        case .miniProgram: return "微信小程序"
        case .voice: return "微信语音通话"
        case .photo: return "图片和视频"
        case .history: return "聊天记录"
        }
    }

    private var color: NSColor {
        switch self {
        case .miniProgram: return NSColor(srgbRed: 0.02, green: 0.68, blue: 0.33, alpha: 1)
        case .voice: return WeChatVoiceChatPolicy.badgeColor
        case .history, .photo: return NSColor(srgbRed: 0.35, green: 0.38, blue: 0.42, alpha: 1)
        }
    }

    // Draw once per kind, independent of hover scale and task title size.
    private static let images = Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.drawBadge()) })
    var image: NSImage { Self.images[self]! }

    private func drawBadge() -> NSImage {
        let size: CGFloat = 64
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            NSColor.white.setFill()
            NSColor.white.setStroke()
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = 4
            switch self {
            case .voice:
                NSBezierPath(roundedRect: NSRect(x: 25, y: 25, width: 14, height: 26),
                             xRadius: 7, yRadius: 7).fill()
                path.appendArc(withCenter: NSPoint(x: 32, y: 33), radius: 15, startAngle: 180, endAngle: 360)
                path.move(to: NSPoint(x: 32, y: 18))
                path.line(to: NSPoint(x: 32, y: 11))
                path.lineWidth = 4.8
            case .miniProgram:
                path.move(to: NSPoint(x: 21, y: 37))
                path.curve(to: NSPoint(x: 32, y: 22), controlPoint1: NSPoint(x: 2, y: 29),
                           controlPoint2: NSPoint(x: 21, y: 6))
                path.curve(to: NSPoint(x: 32, y: 42), controlPoint1: NSPoint(x: 34, y: 26),
                           controlPoint2: NSPoint(x: 30, y: 38))
                path.curve(to: NSPoint(x: 43, y: 27), controlPoint1: NSPoint(x: 43, y: 58),
                           controlPoint2: NSPoint(x: 62, y: 35))
                path.lineWidth = 6.5
            case .photo:
                path.appendRoundedRect(NSRect(x: 14, y: 18, width: 36, height: 28), xRadius: 4, yRadius: 4)
                path.move(to: NSPoint(x: 15, y: 24))
                path.line(to: NSPoint(x: 25, y: 34))
                path.line(to: NSPoint(x: 39, y: 19))
                NSBezierPath(ovalIn: NSRect(x: 35, y: 32, width: 8, height: 8)).fill()
            case .history:
                // A chat bubble with a clock, simplified for a small corner badge.
                path.move(to: NSPoint(x: 48, y: 37))
                path.curve(to: NSPoint(x: 18, y: 25), controlPoint1: NSPoint(x: 42, y: 62),
                           controlPoint2: NSPoint(x: -1, y: 43))
                path.line(to: NSPoint(x: 16, y: 16))
                path.line(to: NSPoint(x: 26, y: 21))
                path.move(to: NSPoint(x: 53, y: 24))
                path.appendOval(in: NSRect(x: 31, y: 13, width: 22, height: 22))
                path.move(to: NSPoint(x: 42, y: 30))
                path.line(to: NSPoint(x: 42, y: 24))
                path.line(to: NSPoint(x: 46, y: 22))
            }
            path.stroke()
            return true
        }
        image.accessibilityDescription = label
        return image
    }
}

struct WeChatCornerBadge: View {
    let kind: WeChatWindowBadge
    let size: CGFloat

    var body: some View {
        Image(nsImage: kind.image)
            .resizable()
            .interpolation(.high)
            .taskBadgeSurface(size)
            .accessibilityLabel(kind.label)
    }
}

extension View {
    func weChatCornerBadge(_ badge: WeChatWindowBadge?, iconSize: CGFloat) -> some View {
        taskCornerBadge(iconSize: iconSize) { size in
            if let badge {
                WeChatCornerBadge(kind: badge, size: size)
            }
        }
    }
}
