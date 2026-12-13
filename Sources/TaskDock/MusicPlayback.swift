import AppKit
import Carbon
import ImageIO
import UniformTypeIdentifiers
import SwiftUI

enum MusicPlayer: String, CaseIterable {
    case music = "com.apple.Music"
    case spotify = "com.spotify.client"
    case netease = "com.netease.163music"
    case qq = "com.tencent.QQMusicMac"
    case kugou = "com.kugou.mac.Music"
    case kuwo = "com.wenyu.kwplayermac"
    case soda = "com.soda.music"
    case migu = "com.migu.migumobilemusic"

    var name: String {
        switch self {
        case .music: return "音乐"
        case .spotify: return "Spotify"
        case .netease: return "网易云音乐"
        case .qq: return "QQ音乐"
        case .kugou: return "酷狗音乐"
        case .kuwo: return "酷我音乐"
        case .soda: return "汽水音乐"
        case .migu: return "咪咕音乐"
        }
    }
    var usesAppleEvents: Bool { self == .music || self == .spotify }

    static func matching(_ app: NSRunningApplication) -> Self? {
        if let bundleID = app.bundleIdentifier, let exact = Self(rawValue: bundleID) { return exact }
        guard app.activationPolicy == .regular, let name = app.localizedName else { return nil }
        return allCases.first { !$0.usesAppleEvents && $0.name == name }
    }
    var notificationNames: [String] {
        switch self {
        case .music: return ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo"]
        case .spotify: return ["com.spotify.client.PlaybackStateChanged"]
        default: return []
        }
    }

    var runningApp: NSRunningApplication? {
        if let exact = NSRunningApplication.runningApplications(withBundleIdentifier: rawValue).first(where: { !$0.isTerminated }) {
            return exact
        }
        guard !usesAppleEvents else { return nil }
        return NSWorkspace.shared.runningApplications.first { !$0.isTerminated && Self.matching($0) == self }
    }
}

enum MusicTransport: String, CaseIterable {
    case previous = "Prev"
    case toggle = "PlPs"
    case next = "Next"

    func label(isPlaying: Bool) -> String {
        switch self {
        case .previous: return "上一首"
        case .toggle: return isPlaying ? "暂停" : "播放"
        case .next: return "下一首"
        }
    }

    func symbol(isPlaying: Bool) -> String {
        switch self {
        case .previous: return "backward.end.fill"
        case .toggle: return isPlaying ? "pause.fill" : "play.fill"
        case .next: return "forward.end.fill"
        }
    }
}

struct MusicPlayback: Equatable {
    let player: MusicPlayer
    let title: String
    let artist: String
    let isPlaying: Bool
    var availableControls = Set(MusicTransport.allCases)
    var artwork: Data?

    static let width: CGFloat = 172
}

@MainActor
final class MusicPlaybackStore: ObservableObject {
    @Published private(set) var playback: MusicPlayback?
    var onVisibilityChange: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var snapshots: [MusicPlayer: MusicPlayback] = [:]
    private var order: [MusicPlayer] = []
    private var refreshTokens: [MusicPlayer: UUID] = [:]
    private var artworkURLs: [MusicPlayer: URL] = [:]
    private var artworkTasks: [MusicPlayer: Task<Void, Never>] = [:]
    private let domesticPlayers = DomesticMusicMonitor()
    private let eventQueue = DispatchQueue(label: "com.taskdock.music-control", qos: .userInitiated)
    private var isMonitoring = false

    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        let center = DistributedNotificationCenter.default()
        for player in MusicPlayer.allCases where player.usesAppleEvents {
            for name in player.notificationNames {
                observers.append(center.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] note in
                    let info = note.userInfo
                    MainActor.assumeIsolated { self?.receive(info, from: player) }
                })
            }
            refresh(player)
        }
        domesticPlayers.onChange = { [weak self] player, status in
            guard let self else { return }
            if let status {
                self.record(player, isPlaying: status.isPlaying, title: status.title,
                    artist: status.artist, controls: status.controls, artworkURL: status.artworkURL)
            } else {
                self.remove(player)
            }
        }
        domesticPlayers.start()
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let player = MusicPlayer.matching(app) else { return }
            MainActor.assumeIsolated { self?.remove(player) }
        })
    }

    func stop() {
        let hadPlayback = playback != nil
        isMonitoring = false
        domesticPlayers.stop()
        observers.forEach(DistributedNotificationCenter.default().removeObserver)
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        workspaceObservers.removeAll()
        refreshTokens.removeAll()
        artworkTasks.values.forEach { $0.cancel() }
        artworkTasks.removeAll()
        artworkURLs.removeAll()
        snapshots.removeAll()
        order.removeAll()
        playback = nil
        if hadPlayback { onVisibilityChange?() }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isMonitoring else { return }
        if enabled { start() } else { stop() }
    }

    func perform(_ command: MusicTransport, for player: MusicPlayer) {
        guard playback?.player == player, playback?.availableControls.contains(command) == true,
              let app = player.runningApp else { return }
        if !player.usesAppleEvents {
            domesticPlayers.perform(command, player: player, pid: app.processIdentifier)
            return
        }
        let pid = app.processIdentifier
        eventQueue.async { [weak self] in
            let succeeded = MusicAppleEvents.send(command, to: pid)
            DispatchQueue.main.async { [weak self] in
                if succeeded { self?.refresh(player) }
                else { NSSound.beep() }
            }
        }
    }

    private func receive(_ info: [AnyHashable: Any]?, from player: MusicPlayer) {
        guard isMonitoring, let info, let state = (info["Player State"] as? String)?.lowercased(),
              player.runningApp != nil else { return }
        switch state {
        case "playing", "paused":
            refreshTokens[player] = nil
            let oldTitle = snapshots[player]?.title
            let oldArtist = snapshots[player]?.artist
            record(player, isPlaying: state == "playing",
                title: info["Name"] as? String ?? info["Track Name"] as? String,
                artist: info["Artist"] as? String,
                artworkURL: (info["Artwork URL"] as? String).flatMap(URL.init(string:)))
            if player == .music && (oldTitle != snapshots[player]?.title || oldArtist != snapshots[player]?.artist) {
                refresh(player)
            }
        case "stopped":
            remove(player)
        default:
            break
        }
    }

    private func refresh(_ player: MusicPlayer) {
        guard let app = player.runningApp else { return }
        let pid = app.processIdentifier
        let token = UUID()
        refreshTokens[player] = token
        eventQueue.async { [weak self] in
            let status = MusicAppleEvents.status(for: pid, player: player)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.refreshTokens[player] == token else { return }
                self.refreshTokens[player] = nil
                guard let status, player.runningApp?.processIdentifier == pid else { return }
                if status.stopped { self.remove(player) }
                else {
                    self.record(player, isPlaying: status.playing, title: status.title, artist: status.artist,
                        artwork: status.artwork, artworkURL: status.artworkURL)
                }
            }
        }
    }

    private func record(_ player: MusicPlayer, isPlaying: Bool, title: String?, artist: String?,
                        controls: Set<MusicTransport> = Set(MusicTransport.allCases),
                        artwork: Data? = nil, artworkURL: URL? = nil) {
        let previous = snapshots[player]
        // A player that was already paused stays an ordinary app item.
        guard isPlaying || previous != nil else { return }
        let name = title.flatMap { $0.isEmpty ? nil : $0 } ?? previous?.title ?? player.name
        let sameTitle = previous?.title == name
        let performer = artist ?? (sameTitle ? previous?.artist : nil) ?? ""
        let sameTrack = sameTitle && previous?.artist == performer
        if !sameTrack { resetArtwork(for: player) }
        snapshots[player] = MusicPlayback(player: player, title: name, artist: performer, isPlaying: isPlaying,
            availableControls: controls, artwork: artwork ?? (sameTrack ? previous?.artwork : nil))
        if let artworkURL, artwork == nil { loadArtwork(from: artworkURL, for: player) }
        if isPlaying && (previous?.isPlaying != true || previous?.title != name) {
            order.removeAll { $0 == player }
            order.append(player)
        }
        selectPlayback()
    }

    private func resetArtwork(for player: MusicPlayer) {
        artworkTasks.removeValue(forKey: player)?.cancel()
        artworkURLs[player] = nil
    }

    private func loadArtwork(from url: URL, for player: MusicPlayer) {
        guard MusicArtwork.isProviderURL(url, for: player), artworkURLs[player] != url else { return }
        resetArtwork(for: player)
        artworkURLs[player] = url
        artworkTasks[player] = Task { [weak self] in
            let artwork = await MusicArtwork.fetch(url, for: player)
            guard let self, !Task.isCancelled, self.artworkURLs[player] == url else { return }
            self.artworkTasks[player] = nil
            guard let artwork, var track = self.snapshots[player] else { return }
            track.artwork = artwork
            self.snapshots[player] = track
            self.selectPlayback()
        }
    }

    private func remove(_ player: MusicPlayer) {
        resetArtwork(for: player)
        refreshTokens[player] = nil
        snapshots[player] = nil
        order.removeAll { $0 == player }
        selectPlayback()
    }

    private func selectPlayback() {
        let active = order.reversed().compactMap { snapshots[$0] }
        let next = active.first(where: \.isPlaying) ?? active.first
        guard next != playback else { return }
        let visibilityChanged = (next == nil) != (playback == nil)
        playback = next
        if visibilityChanged { onVisibilityChange?() }
    }
}

private enum MusicAppleEvents {
    struct Status {
        let stopped: Bool
        let playing: Bool
        var title: String?
        var artist: String?
        var artwork: Data?
        var artworkURL: URL?
    }

    static func send(_ command: MusicTransport, to pid: pid_t) -> Bool {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        guard let descriptor = target.aeDesc,
              AEDeterminePermissionToAutomateTarget(descriptor, code("hook"), code(command.rawValue), true) == noErr
        else { return false }
        let event = NSAppleEventDescriptor(eventClass: code("hook"),
            eventID: code(command.rawValue), targetDescriptor: target, returnID: -1, transactionID: 0)
        guard let reply = try? event.sendEvent(options: [.waitForReply], timeout: 3) else { return false }
        return reply.paramDescriptor(forKeyword: code("errn"))?.int32Value ?? 0 == 0
    }

    static func status(for pid: pid_t, player: MusicPlayer) -> Status? {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        guard let descriptor = target.aeDesc,
              AEDeterminePermissionToAutomateTarget(descriptor, code("core"), code("getd"), false) == noErr,
              let state = property("pPlS", target: target)?.enumCodeValue else { return nil }
        switch state {
        case code("kPSS"): return Status(stopped: true, playing: false)
        case code("kPSP"), code("kPSp"):
            let track = propertySpecifier("pTrk")
            var status = Status(stopped: false, playing: state == code("kPSP"),
                title: property("pnam", of: track, target: target)?.stringValue,
                artist: property("pArt", of: track, target: target)?.stringValue)
            if player == .music {
                let firstArtwork = objectSpecifier("cArt", form: "indx", selection: .init(int32: 1), of: track)
                if let raw = property("pRaw", of: firstArtwork, target: target)?.data {
                    status.artwork = MusicArtwork.thumbnail(raw)
                }
            } else if player == .spotify {
                status.artworkURL = property("aUrl", of: track, target: target)?.stringValue.flatMap(URL.init(string:))
            }
            return status
        default: return nil
        }
    }

    private static func property(_ name: String, of container: NSAppleEventDescriptor = .null(),
                                 target: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        let event = NSAppleEventDescriptor(eventClass: code("core"), eventID: code("getd"),
            targetDescriptor: target, returnID: -1, transactionID: 0)
        event.setParam(propertySpecifier(name, of: container), forKeyword: code("----"))
        guard let reply = try? event.sendEvent(options: [.waitForReply], timeout: 1) else { return nil }
        return reply.paramDescriptor(forKeyword: code("----"))
    }

    private static func propertySpecifier(_ name: String,
                                          of container: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor {
        objectSpecifier("prop", form: "prop", selection: .init(typeCode: code(name)), of: container)
    }

    private static func objectSpecifier(_ type: String, form: String, selection: NSAppleEventDescriptor,
                                        of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(.init(typeCode: code(type)), forKeyword: code("want"))
        record.setDescriptor(.init(enumCode: code(form)), forKeyword: code("form"))
        record.setDescriptor(selection, forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj ")) ?? record
    }

    private static func code(_ value: String) -> UInt32 {
        value.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}

enum MusicArtwork {
    private static let maximumBytes = 3_000_000

    static func isProviderURL(_ url: URL, for player: MusicPlayer) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, let host = url.host?.lowercased() else { return false }
        switch player {
        case .music: return false
        case .spotify: return host == "i.scdn.co"
        case .netease: return host.hasSuffix(".music.126.net")
        case .qq: return host == "y.gtimg.cn" || host == "imgcache.qq.com"
        case .kugou: return host == "imge.kugou.com" || host == "imgessl.kugou.com"
        case .kuwo: return host.hasSuffix(".kuwo.cn")
        case .soda: return host.hasSuffix(".musicpic.byteimg.com")
        case .migu: return host == "music.migu.cn" || host == "cdnmusic.migu.cn"
        }
    }

    static func fetch(_ url: URL, for player: MusicPlayer) async -> Data? {
        guard isProviderURL(url, for: player) else { return nil }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 5
        let session = URLSession(configuration: configuration, delegate: DirectDownload(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (bytes, response) = try? await session.bytes(from: url),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.expectedContentLength <= maximumBytes else { return nil }
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < maximumBytes, !Task.isCancelled else { return nil }
                data.append(byte)
            }
        } catch { return nil }
        return thumbnail(data)
    }

    static func thumbnail(_ data: Data) -> Data? {
        guard !data.isEmpty, data.count <= maximumBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 96
              ] as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    private final class DirectDownload: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
