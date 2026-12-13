import AppKit
import CoreGraphics

enum ChromeBuiltInAvatars {
    static func load(from archive: URL) -> [Int: Data] {
        guard let data = try? Data(contentsOf: archive, options: .mappedIfSafe), data.count >= 18 else { return [:] }

        func read<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> Int {
            data.withUnsafeBytes { Int(T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: type))) }
        }

        // Chromium DataPack v5: a header, then 6-byte resource ID/offset entries and a sentinel.
        guard read(UInt32.self, at: 0) == 5 else { return [:] }
        let count = read(UInt16.self, at: 8)
        guard 12 + (count + 1) * 6 <= data.count else { return [:] }

        // Chromium declares modern profile avatars 27...55 consecutively. In the
        // installed pack these are the single 29-image run of 96×96 PNGs.
        // Use the run instead of resource IDs, which can shift between builds.
        let avatarIndices = 27...55
        let pngSignature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        var run: [Range<Int>] = []
        var matchingRuns: [[Range<Int>]] = []
        var previousID = -2
        for index in 0..<count {
            let offset = 12 + index * 6
            let id = read(UInt16.self, at: offset)
            let start = read(UInt32.self, at: offset + 2)
            let end = read(UInt32.self, at: offset + 8)
            let isAvatarSize = start >= 12 + (count + 1) * 6 && end <= data.count && end - start >= 24
                && data[start..<(start + 8)].elementsEqual(pngSignature)
                && read(UInt32.self, at: start + 16) == Int(UInt32(96).bigEndian)
                && read(UInt32.self, at: start + 20) == Int(UInt32(96).bigEndian)
            if !isAvatarSize || id != previousID + 1 {
                if run.count == avatarIndices.count { matchingRuns.append(run) }
                run.removeAll(keepingCapacity: true)
            }
            if isAvatarSize { run.append(start..<end) }
            previousID = id
        }
        if run.count == avatarIndices.count { matchingRuns.append(run) }
        guard matchingRuns.count == 1, let ranges = matchingRuns.first else { return [:] }
        return Dictionary(uniqueKeysWithValues: zip(avatarIndices, ranges.map(data.subdata(in:))))
    }

    static func placeholder(fill: UInt32?, stroke: UInt32?) -> Data? {
        guard let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        func color(_ value: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        let circle = CGRect(x: 0, y: 0, width: 64, height: 64)
        context.addEllipse(in: circle)
        context.clip()
        context.setFillColor(color(fill ?? 0xd3e3fd))
        context.fill(circle)
        context.setFillColor(color(stroke ?? 0x0b57d0))
        context.fillEllipse(in: CGRect(x: 22, y: 30, width: 20, height: 20))
        context.fillEllipse(in: CGRect(x: 11, y: 0, width: 42, height: 26))
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
