import SwiftUI

struct PunkBadge: Equatable {
    let title: String
    let detail: String
    var progress: Double? = nil
    var isComplete = false
    var symbol = "questionmark.circle"
    var tint: Color = .orange
}

private extension PunkSyncCounts {
    var summary: String {
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(needBytes), countStyle: .file)
        let deletes = needDeletes > 0 ? " · 待删除 \(needDeletes) 项" : ""
        return "\(percent)% · 剩余 \(needItems) 项 · \(bytes)\(deletes)"
    }
}

private final class PunkReader {
    struct Connections: Decodable {
        struct Peer: Decodable { let connected: Bool; let inBytesTotal, outBytesTotal: Int }
        let connections: [String:Peer]
    }
    struct Status: Decodable { let state: String; let errors: Int }
    struct Identity: Decodable { let myID: String }
    private var localDeviceID: String?
    private var last: (date: Date, peerID: String, connection: Connections.Peer)?
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()
    deinit { session.invalidateAndCancel() }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    func read() async throws -> PunkBadge? {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Syncthing/config.xml")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let xml = try XMLDocument(contentsOf: file, options: .nodeLoadExternalEntitiesNever)
        guard try xml.nodes(forXPath: "/configuration/gui/address").first?.stringValue == "127.0.0.1:8384",
              let key = try xml.nodes(forXPath: "/configuration/gui/apikey").first?.stringValue,
              let ehID = try xml.nodes(forXPath: "/configuration/device[@name='EggHead']/@id").first?.stringValue
        else { return nil }
        let folderIDs = Set(try xml.nodes(forXPath: "/configuration/folder[@id='PUNK']/device/@id")
            .compactMap(\.stringValue))
        guard folderIDs.contains(ehID) else { return nil }
        func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
            try Task.checkCancellation()
            var url = URLComponents()
            url.scheme = "http"
            url.host = "127.0.0.1"
            url.port = 8384
            url.path = "/rest/" + path
            url.queryItems = query.isEmpty ? nil : query
            guard let endpoint = url.url else { throw URLError(.badURL) }
            var request = URLRequest(url: endpoint, timeoutInterval: 3)
            request.setValue(key, forHTTPHeaderField: "X-API-Key")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            return try JSONDecoder().decode(T.self, from: data)
        }
        if localDeviceID.map(folderIDs.contains) != true {
            let identity: Identity = try await get("system/status")
            localDeviceID = identity.myID
        }
        guard let localDeviceID, let devices = PunkSyncDevices(localID: localDeviceID, ehID: ehID, folderIDs: folderIDs)
        else { return nil }
        let connections: Connections = try await get("system/connections")
        guard let peer = connections.connections[devices.peerID], peer.connected else {
            last = nil
            return PunkBadge(title: "\(devices.peerTitle)离线",
                             detail: "PUNK · \(devices.localTitle)未连接到\(devices.peerTitle)",
                             symbol: "wifi.slash", tint: .secondary)
        }
        let now = Date()
        var speed = ""
        if let last, last.peerID == devices.peerID {
            let interval = max(1, now.timeIntervalSince(last.date))
            func rate(_ delta: Int) -> String {
                ByteCountFormatter.string(fromByteCount: Int64(max(0, Double(delta)/interval)), countStyle: .file) + "/s"
            }
            speed = "\n本机连接速度 ↑ \(rate(peer.outBytesTotal - last.connection.outBytesTotal))  ↓ \(rate(peer.inBytesTotal - last.connection.inBytesTotal))"
        }
        last = (now, devices.peerID, peer)
        let folder = URLQueryItem(name: "folder", value: "PUNK")
        let status: Status = try await get("db/status", query: [folder])
        let local: PunkSyncCounts = try await get("db/completion", query: [folder])
        let remote: PunkSyncCounts = try await get("db/completion", query: [
            folder, URLQueryItem(name: "device", value: devices.peerID)
        ])
        let detail = "PUNK\n\(devices.localTitle) \(local.summary)\n\(devices.peerTitle) \(remote.summary)" + speed
        if status.errors > 0 || status.state == "error" {
            return PunkBadge(title: "同步异常", detail: detail + "\n错误数 \(status.errors)", symbol: "exclamationmark.triangle.fill", tint: .red)
        }
        if local.pending || remote.pending {
            let showLocal = local.shouldDisplayInstead(of: remote)
            let target = showLocal ? local : remote
            return PunkBadge(title: showLocal ? devices.localTitle : devices.peerTitle, detail: detail,
                             progress: target.progress,
                             symbol: "arrow.triangle.2.circlepath", tint: .primary)
        }
        if status.state != "idle" {
            return PunkBadge(title: "检查中", detail: detail + "\n" + status.state,
                             symbol: "magnifyingglass", tint: .primary)
        }
        return PunkBadge(title: "已同步", detail: detail, isComplete: true, symbol: "checkmark.circle.fill", tint: .green)
    }
}

@MainActor final class PunkProgress: ObservableObject {
    static let shared = PunkProgress()
    static let width: CGFloat = 128
    @Published private(set) var badge: PunkBadge?
    var visibilityChanged: (() -> Void)?
    private var polling: Task<Void, Never>?
    private init() {}

    func setEnabled(_ enabled: Bool) {
        guard enabled else {
            polling?.cancel()
            polling = nil
            if badge != nil {
                badge = nil
                visibilityChanged?()
            }
            return
        }
        guard polling == nil else { return }
        polling = Task {
            let reader = PunkReader()
            var finished: Date?
            while !Task.isCancelled {
                var next: PunkBadge?
                do { next = try await reader.read() }
                catch { next = PunkBadge(title: "状态未知", detail: "无法读取本地 Syncthing 状态") }
                guard !Task.isCancelled else { return }
                if next?.isComplete == true {
                    if finished == nil { finished = Date() }
                    if let finished, Date().timeIntervalSince(finished) >= 5 { next = nil }
                } else { finished = nil }
                let changed = (badge == nil) != (next == nil)
                if badge != next { badge = next }
                if changed { visibilityChanged?() }
                try? await Task.sleep(nanoseconds: next == nil ? 5_000_000_000 : 1_000_000_000)
            }
        }
    }
}
