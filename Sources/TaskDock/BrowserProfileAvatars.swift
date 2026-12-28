import AppKit
import SwiftUI

struct BrowserProfileAvatar: Equatable {
    let name: String
    let imageData: Data
}

enum BrowserProfileKind: String, Hashable, CaseIterable {
    case edge = "com.microsoft.edgemac"
    case chrome = "com.google.Chrome"

    var appName: String {
        switch self {
        case .edge: return "Microsoft Edge"
        case .chrome: return "Google Chrome"
        }
    }

    var supportDirectory: String {
        switch self {
        case .edge: return "Microsoft Edge"
        case .chrome: return "Google/Chrome"
        }
    }

    func avatarResources(in application: URL) -> URL {
        switch self {
        case .edge: return EdgeBuiltInAvatars.frameworkURL(in: application)
        case .chrome:
            return application.appendingPathComponent(
                "Contents/Frameworks/Google Chrome Framework.framework/Versions/Current/Resources/chrome_200_percent.pak"
            ).resolvingSymlinksInPath()
        }
    }

    func builtInAvatars(from resources: URL) -> [Int: Data] {
        switch self {
        case .edge: return EdgeBuiltInAvatars.load(from: resources)
        case .chrome: return ChromeBuiltInAvatars.load(from: resources)
        }
    }
}

enum BrowserProfileAvatarCatalog {
    static func profileKey(in rawTitle: String, browser: BrowserProfileKind) -> String? {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let marker = " - \(browser.appName)"
        guard let separator = title.range(of: marker, options: [.backwards, .caseInsensitive]),
              separator.lowerBound > title.startIndex else { return nil }
        let suffix = title[separator.upperBound...]
        guard suffix.hasPrefix(" - ") else { return nil }
        let name = suffix.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : key(for: name)
    }

    static func load(from directory: URL, browser: BrowserProfileKind, builtInAvatars: [Int: Data]) -> [String: BrowserProfileAvatar] {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("Local State")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = root["profile"] as? [String: Any],
              let entries = profile["info_cache"] as? [String: [String: Any]] else { return [:] }
        let visibleProfiles = entries.filter {
            $0.value["is_omitted"] as? Bool != true && $0.value["is_ephemeral"] as? Bool != true
        }
        guard visibleProfiles.count > 1 else { return [:] }
        var avatars: [String: BrowserProfileAvatar] = [:]
        var seen = Set<String>()
        var ambiguous = Set<String>()
        for (folder, entry) in visibleProfiles {
            guard let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { continue }
            var keys: Set<String> = [key(for: name)]
            if browser == .chrome {
                // Chrome may expose the account name alone or followed by the local profile name.
                let accountName = ["gaia_given_name", "gaia_name"].compactMap {
                    (entry[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }.first { !$0.isEmpty }
                if let accountName {
                    keys.insert(key(for: accountName))
                    keys.insert(key(for: "\(accountName) (\(name))"))
                }
            }
            for profileKey in keys where !seen.insert(profileKey).inserted {
                ambiguous.insert(profileKey)
            }
            let iconPrefix = "chrome://theme/IDR_PROFILE_AVATAR_"
            let icon = (entry["avatar_icon"] as? String) ?? ""
            let index = icon.hasPrefix(iconPrefix) ? Int(icon.dropFirst(iconPrefix.count)) : nil
            let usesAccountPhoto = entry["use_gaia_picture"] as? Bool == true
                || (browser == .chrome && entry["is_using_default_avatar"] as? Bool == true)
            let photo = usesAccountPhoto ? readPhoto(in: directory, folder: folder, entry: entry) : nil
            let placeholder = browser == .chrome && (index == 26 || icon.hasSuffix("IDR_PROFILE_AVATAR_PLACEHOLDER_LARGE"))
                ? ChromeBuiltInAvatars.placeholder(
                    fill: (entry["default_avatar_fill_color"] as? NSNumber)?.uint32Value,
                    stroke: (entry["default_avatar_stroke_color"] as? NSNumber)?.uint32Value) : nil
            guard let image = photo ?? placeholder ?? index.flatMap({ builtInAvatars[$0] }) else { continue }
            for profileKey in keys {
                avatars[profileKey] = BrowserProfileAvatar(name: name, imageData: image)
            }
        }
        for profileKey in ambiguous { avatars.removeValue(forKey: profileKey) }
        return avatars
    }

    private static func key(for name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func readPhoto(in directory: URL, folder: String, entry: [String: Any]) -> Data? {
        guard let filename = entry["gaia_picture_file_name"] as? String,
              [folder, filename].allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") })
        else { return nil }
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        let photo = root.appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(filename).resolvingSymlinksInPath().standardizedFileURL
        guard photo.pathComponents.dropLast(2).elementsEqual(root.pathComponents),
              let metadata = try? photo.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              metadata.isRegularFile == true,
              let size = metadata.fileSize, (1...2_000_000).contains(size) else { return nil }
        return try? Data(contentsOf: photo)
    }
}

@MainActor
final class BrowserProfileAvatarStore: ObservableObject {
    @Published private var avatars: [BrowserProfileKind: [String: BrowserProfileAvatar]] = [:]

    func refreshWhileVisible(_ browsers: Set<BrowserProfileKind>) async {
        var resourceURLs: [BrowserProfileKind: URL] = [:]
        var builtIns: [BrowserProfileKind: [Int: Data]] = [:]
        let home = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        while !Task.isCancelled {
            var snapshots: [BrowserProfileKind: [String: BrowserProfileAvatar]] = [:]
            for browser in BrowserProfileKind.allCases where browsers.contains(browser) {
                let directory = home.appendingPathComponent(browser.supportDirectory, isDirectory: true)
                let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.rawValue)
                    .map(browser.avatarResources(in:))
                let resources = url == resourceURLs[browser] ? builtIns[browser] : nil
                let loaded = await Task.detached(priority: .utility) {
                    let icons = resources ?? url.map(browser.builtInAvatars(from:)) ?? [:]
                    return (icons, BrowserProfileAvatarCatalog.load(from: directory, browser: browser, builtInAvatars: icons))
                }.value
                guard !Task.isCancelled else { return }
                resourceURLs[browser] = url
                builtIns[browser] = loaded.0
                snapshots[browser] = loaded.1
            }
            if snapshots != avatars { avatars = snapshots }
            guard !browsers.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 30_000_000_000)
        }
    }

    func avatar(for window: WindowModel) -> BrowserProfileAvatar? {
        guard let bundleIdentifier = window.bundleIdentifier,
              let browser = BrowserProfileKind(rawValue: bundleIdentifier),
              let profiles = avatars[browser], !profiles.isEmpty,
              let profile = BrowserProfileAvatarCatalog.profileKey(in: window.rawTitle, browser: browser) else { return nil }
        return profiles[profile]
    }
}

struct BrowserProfileAvatarBadge: View, Equatable {
    let avatar: BrowserProfileAvatar
    let size: CGFloat

    var body: some View {
        if let image = NSImage(data: avatar.imageData), image.isValid {
            Image(nsImage: image).resizable().scaledToFill()
                .taskBadgeSurface(size)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func taskBadgeSurface(_ size: CGFloat) -> some View {
        frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: TaskbarItemSizing.badgeBorder(size)))
            .allowsHitTesting(false)
    }

    func taskCornerBadge<Badge: View>(iconSize: CGFloat, @ViewBuilder content: (CGFloat) -> Badge) -> some View {
        overlay(alignment: .bottomTrailing) {
            content(iconSize * TaskbarItemSizing.cornerBadgeScale)
        }
    }

    func browserProfileAvatar(_ avatar: BrowserProfileAvatar?, iconSize: CGFloat) -> some View {
        taskCornerBadge(iconSize: iconSize) { size in
            if let avatar {
                BrowserProfileAvatarBadge(avatar: avatar, size: size)
                    .equatable()
            }
        }
    }
}
