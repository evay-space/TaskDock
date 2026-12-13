import AppKit
import ApplicationServices
import CoreAudio

struct DomesticMusicStatus: Equatable {
    let isPlaying: Bool
    let title: String?
    let artist: String?
    let artworkURL: URL?
    let controls: Set<MusicTransport>
}

@MainActor
final class DomesticMusicMonitor {
    var onChange: ((MusicPlayer, DomesticMusicStatus?) -> Void)?
    private let queue = DispatchQueue(label: "com.taskdock.domestic-music", qos: .utility)
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    private var players: [MusicPlayer: pid_t] = [:]
    private var sessions: [MusicPlayer: DomesticMusicStatus] = [:]
    private var scanID: UUID?

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      MusicPlayer.matching(app)?.usesAppleEvents == false else { return }
                MainActor.assumeIsolated { self?.refreshApplications() }
            })
        }
        refreshApplications()
    }

    func stop() {
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        timer?.invalidate()
        timer = nil
        players.removeAll()
        sessions.removeAll()
        scanID = nil
    }

    private func refreshApplications() {
        var running: [MusicPlayer: pid_t] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard let player = MusicPlayer.matching(app), !player.usesAppleEvents else { continue }
            running[player] = app.processIdentifier
        }
        for player in players.keys where running[player] != players[player] {
            sessions.removeValue(forKey: player)
            onChange?(player, nil)
        }
        players = running
        if running.isEmpty {
            timer?.invalidate()
            timer = nil
            return
        }
        if timer == nil {
            let timer = Timer(timeInterval: 1.75, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scan() }
            }
            timer.tolerance = 0.25
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        scan()
    }

    func perform(_ command: MusicTransport, player: MusicPlayer, pid: pid_t) {
        guard players[player] == pid else { return }
        queue.async { [weak self] in
            let sent = MusicPlayerAccessibility.perform(command, pid: pid, player: player)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.players[player] == pid else { return }
                if sent { self.scan() } else { NSSound.beep() }
            }
        }
    }

    private func scan() {
        guard scanID == nil, !players.isEmpty else { return }
        let token = UUID()
        scanID = token
        let targets = players
        let prior = sessions
        queue.async { [weak self] in
            let output = MusicOutputActivity.playingProcesses()
            let results = targets.compactMap { player, pid -> (MusicPlayer, pid_t, DomesticMusicStatus?)? in
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
                let family = app.bundleIdentifier ?? player.rawValue
                let producingAudio = output?.contains {
                    $0.pid == pid || ($0.bundleID.map { $0 == family || $0.hasPrefix(family + ".") } ?? false)
                } == true
                let previous = prior[player]
                // Most installed players are idle. Read their AX tree only when output is
                // active, the app is in use, or its existing session needs a state update.
                guard producingAudio || app.isActive || previous != nil || output == nil else {
                    return (player, pid, nil)
                }
                let interface = MusicPlayerAccessibility.read(pid: pid, player: player)
                let playing = interface.isPlaying ?? producingAudio
                let status: DomesticMusicStatus?
                if playing || (previous != nil && (!interface.buttons.isEmpty || interface.title != nil)) {
                    let sameTrack = interface.title == nil || interface.title == previous?.title
                    status = DomesticMusicStatus(isPlaying: playing, title: interface.title ?? previous?.title,
                        artist: interface.artist ?? (sameTrack ? previous?.artist : nil),
                        artworkURL: interface.artworkURL ?? (sameTrack ? previous?.artworkURL : nil),
                        controls: Set(interface.buttons.keys))
                } else {
                    status = nil
                }
                return (player, pid, status)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanID == token else { return }
                self.scanID = nil
                for (player, pid, status) in results where self.players[player] == pid {
                    if self.sessions[player] != status {
                        self.sessions[player] = status
                        self.onChange?(player, status)
                    }
                }
            }
        }
    }
}

private enum MusicOutputActivity {
    struct Process {
        let pid: pid_t
        let bundleID: String?
    }

    static func playingProcesses() -> [Process]? {
        guard #available(macOS 14.2, *) else { return nil }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var selector = address(kAudioHardwarePropertyProcessObjectList)
        var bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &selector, 0, nil, &bytes) == noErr else { return nil }
        var objects = Array(repeating: AudioObjectID(0), count: Int(bytes) / MemoryLayout<AudioObjectID>.stride)
        guard !objects.isEmpty else { return [] }
        let result = objects.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &selector, 0, nil, &bytes, $0.baseAddress!)
        }
        guard result == noErr else { return nil }
        return objects.compactMap { object in
            var active: UInt32 = 0
            var activeSize = UInt32(MemoryLayout<UInt32>.size)
            var output = address(kAudioProcessPropertyIsRunningOutput)
            guard AudioObjectGetPropertyData(object, &output, 0, nil, &activeSize, &active) == noErr,
                  active > 0 else { return nil }
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidSelector = address(kAudioProcessPropertyPID)
            guard AudioObjectGetPropertyData(object, &pidSelector, 0, nil, &pidSize, &pid) == noErr else { return nil }
            return Process(pid: pid, bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
    }
}

enum MusicPlayerAccessibility {
    struct Interface {
        var title: String?
        var artist: String?
        var artworkURL: URL?
        var isPlaying: Bool?
        var buttons: [MusicTransport: AXUIElement] = [:]
    }

    static func transport(for label: String) -> (command: MusicTransport, playing: Bool?)? {
        let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let text = normalized.components(separatedBy: CharacterSet(charactersIn: "（(")).first?
            .trimmingCharacters(in: .whitespaces) ?? normalized
        switch text {
        case "上一首", "上一曲", "上一首歌", "previous", "previous track", "previous song": return (.previous, nil)
        case "下一首", "下一曲", "下一首歌", "next", "next track", "next song": return (.next, nil)
        case "暂停", "暂停播放", "pause", "pause playback": return (.toggle, true)
        case "播放", "开始播放", "继续播放", "play", "resume", "resume playback": return (.toggle, false)
        case "播放/暂停", "播放／暂停", "播放或暂停", "play/pause", "play or pause": return (.toggle, nil)
        default: return nil
        }
    }

    static func perform(_ command: MusicTransport, pid: pid_t, player: MusicPlayer) -> Bool {
        if player == .qq, let menuItem = qqMenuItem(for: command, pid: pid),
           AXUIElementPerformAction(menuItem, kAXPressAction as CFString) == .success {
            return true
        }
        let controls = read(pid: pid, player: player).buttons
        guard let button = controls[command] else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    private static func qqMenuItem(for command: MusicTransport, pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID(),
              let menus = attribute(bar as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement],
              let control = menus.first(where: { labels($0).contains("播放控制") }),
              let menu = (attribute(control, kAXChildrenAttribute) as? [AXUIElement])?.first,
              let items = attribute(menu, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        return items.first {
            labels($0).contains { transport(for: $0)?.command == command }
                && (attribute($0, kAXEnabledAttribute) as? Bool) != false
        }
    }

    static func read(pid: pid_t, player: MusicPlayer) -> Interface {
        var result = Interface()
        guard AXIsProcessTrusted() else { return result }
        let deadline = Date().addingTimeInterval(0.18)
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.035)
        let windows = attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
        if player == .qq, let interface = qqControls(windows: windows, deadline: deadline) { return interface }
        var pending = Array(windows.prefix(3)).map { (element: $0, inControls: false, inContent: false) }
        var index = 0
        var unscopedButtons: [MusicTransport: AXUIElement] = [:]
        var unscopedPlaying: Bool?
        while index < pending.count, index < 200, Date() < deadline {
            let (element, scoped, content) = pending[index]
            index += 1
            var attrs: CFArray?
            let keys = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                        kAXHelpAttribute, kAXIdentifierAttribute, kAXValueAttribute,
                        kAXEnabledAttribute, kAXChildrenAttribute]
            guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &attrs) == .success,
                  let values = attrs as? [Any], values.count == keys.count else { continue }
            let role = values[0] as? String ?? ""
            let names = values[1...5].compactMap { $0 as? String }
            let inControls = scoped || names.contains {
                $0.contains("播放控制栏") || $0.contains("播放控制区")
                    || $0.lowercased().contains("playback controls")
            }
            let inContent = content || role == "AXWebArea" || role == kAXListRole ||
                role == kAXTableRole || role == kAXScrollAreaRole
            if role == kAXButtonRole, inControls || !inContent,
               let action = names.lazy.compactMap({ transport(for: $0) }).first {
                if inControls {
                    if action.command == .toggle { result.isPlaying = action.playing }
                    if values[6] as? Bool != false { result.buttons[action.command] = element }
                } else {
                    if action.command == .toggle { unscopedPlaying = action.playing }
                    if values[6] as? Bool != false { unscopedButtons[action.command] = element }
                }
            } else if role == kAXStaticTextRole,
                      inControls || names.contains(where: {
                          let key = $0.lowercased()
                          return key.contains("trackname") || key.contains("songname") || key.contains("songtitle")
                      }) {
                let text = (values[5] as? String) ?? (values[1] as? String)
                if let text, !text.isEmpty, !text.hasPrefix(player.name), text.count <= 180 {
                    if let metadata = songMetadata(in: text) {
                        result.title = metadata.title
                        result.artist = metadata.artist
                    } else if let marker = ["演唱者：", "歌手：", "歌手名：", "Artist: "].first(where: { text.hasPrefix($0) }) {
                        result.artist = String(text.dropFirst(marker.count))
                    } else if result.title == nil {
                        result.title = text
                    }
                }
            } else if inControls && role == kAXImageRole && result.artworkURL == nil {
                result.artworkURL = artworkURL(for: element, labels: names, player: player)
            } else if result.title == nil, role == kAXWindowRole, let title = values[1] as? String,
                      let divider = title.range(of: " - " + player.name, options: [.backwards, .anchored]),
                      !title[..<divider.lowerBound].isEmpty {
                result.title = String(title[..<divider.lowerBound])
            }
            if result.buttons.count == 3, result.title != nil,
               (!inControls || (result.artist != nil && result.artworkURL != nil)) { break }
            if pending.count < 300, let children = values[7] as? [AXUIElement] {
                let next = children.prefix(inControls ? 40 : 26).map { ($0, inControls, inContent) }
                if inControls { pending.insert(contentsOf: next, at: index) }
                else { pending.append(contentsOf: next) }
            }
        }
        // A complete transport row is strong evidence. A single "播放" button
        // elsewhere may play a recommendation rather than control this session.
        if result.buttons.isEmpty, unscopedButtons[.previous] != nil, unscopedButtons[.next] != nil {
            result.buttons = unscopedButtons
            result.isPlaying = unscopedPlaying
        }
        return result
    }

    private static func qqControls(windows: [AXUIElement], deadline: Date) -> Interface? {
        for window in windows.prefix(2) {
            let children = attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
            for panel in children.prefix(20) where Date() < deadline {
                guard labels(panel).contains("播放控制栏") else { continue }
                var interface = Interface()
                let controls = attribute(panel, kAXChildrenAttribute) as? [AXUIElement] ?? []
                for control in controls.prefix(18) where Date() < deadline {
                    let descriptions = labels(control)
                    if let action = descriptions.lazy.compactMap({ transport(for: $0) }).first {
                        if action.command == .toggle { interface.isPlaying = action.playing }
                        if (attribute(control, kAXEnabledAttribute) as? Bool) != false {
                            interface.buttons[action.command] = control
                        }
                    } else if let metadata = descriptions.lazy.compactMap({ songMetadata(in: $0) }).first {
                        interface.title = metadata.title
                        interface.artist = metadata.artist
                    } else if interface.artworkURL == nil && attribute(control, kAXRoleAttribute) as? String == kAXImageRole {
                        interface.artworkURL = artworkURL(for: control, labels: descriptions, player: .qq)
                    }
                }
                return interface
            }
        }
        return nil
    }

    static func songMetadata(in text: String) -> (title: String, artist: String?)? {
        guard text.hasPrefix("歌曲名：") else { return nil }
        let name = text.dropFirst("歌曲名：".count)
        guard let separator = name.range(of: " - 歌手名：", options: .backwards) else {
            return (String(name), nil)
        }
        let artist = name[separator.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (String(name[..<separator.lowerBound]), artist.isEmpty ? nil : artist)
    }

    private static func artworkURL(for element: AXUIElement, labels: [String], player: MusicPlayer) -> URL? {
        guard labels.contains(where: {
            let label = $0.lowercased()
            return label.contains("封面") || label.contains("artwork") || label.contains("cover")
        }) else { return nil }
        let value = attribute(element, kAXURLAttribute)
        let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
        return url.flatMap { MusicArtwork.isProviderURL($0, for: player) ? $0 : nil }
    }

    private static func labels(_ element: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXValueAttribute]
            .compactMap { attribute(element, $0) as? String }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
}
