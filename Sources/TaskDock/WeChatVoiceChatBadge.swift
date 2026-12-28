import AppKit

enum WeChatVoiceChatPolicy {
    static let badgeColor = NSColor(srgbRed: 1, green: 104/255, blue: 20/255, alpha: 1)
    static let bundleIdentifier = "com.tencent.xinWeChat"

    static func matches(_ window: WindowModel) -> Bool {
        matches(bundleIdentifier: window.bundleIdentifier, title: window.rawTitle)
    }

    static func matches(bundleIdentifier: String?, title: String) -> Bool {
        guard bundleIdentifier == Self.bundleIdentifier else { return false }
        return title.trimmingCharacters(in: .whitespacesAndNewlines).range(
            of: #"^语音聊天\s*[-－–—]\s*.+$"#,
            options: .regularExpression
        ) != nil
    }

    static func iconWithBadge(_ base: NSImage) -> CGImage? {
        let pixels = 256
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        base.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
                  from: .zero, operation: .sourceOver, fraction: 1)

        let diameter = CGFloat(pixels) * TaskbarItemSizing.cornerBadgeScale
        let badge = NSRect(x: CGFloat(pixels) - diameter, y: 0, width: diameter, height: diameter)
        WeChatWindowBadge.voice.image.draw(in: badge)
        let border = TaskbarItemSizing.badgeBorder(diameter)
        let ring = NSBezierPath(ovalIn: badge.insetBy(dx: border / 2, dy: border / 2))
        ring.lineWidth = border
        NSColor.white.setStroke()
        ring.stroke()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.cgImage
    }
}
