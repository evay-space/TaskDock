import AppKit
import Combine
import SQLite3

enum SMSCodeReader {
    static func code(in message: String) -> String? {
        let marker = #"(?:验证码|驗證碼|校验码|动态码|动态密码|一次性密码|登录码|verification code|security code|one.time code|\bOTP\b)"#
        let digits = #"(?<![0-9])([0-9]{4,8})(?![0-9])"#
        for pattern in [marker + #"[^0-9]{0,20}"# + digits, digits + #"[^0-9]{0,25}"# + marker] {
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = re.firstMatch(in: message, range: NSRange(message.startIndex..., in: message)),
                  let range = Range(match.range(at: 1), in: message) else { continue }
            return String(message[range])
        }
        return nil
    }

    // Read only the NSString payload of Messages' legacy typed stream.
    static func body(_ data: Data) -> String? {
        guard let marker = data.range(of: Data([0x01, 0x2b])), marker.upperBound < data.count else { return nil }
        var offset = marker.upperBound
        var length = Int(data[offset])
        offset += 1
        if length == 0x81 {
            guard offset + 2 <= data.count else { return nil }
            length = Int(data[offset]) + 256 * Int(data[offset + 1])
            offset += 2
        }
        guard length > 0, offset + length <= data.count else { return nil }
        return String(data: data[offset..<(offset + length)], encoding: .utf8)
    }

    static func scan(path: String, after cursor: Int64?) -> (Int64, String?)? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // Start at the high-water mark. Never replay older codes on launch.
        let sql = cursor == nil ? "SELECT IFNULL(MAX(ROWID),0) FROM message" :
            """
            SELECT ROWID, text, attributedBody FROM message
            WHERE ROWID > ? AND is_from_me = 0 AND service = 'SMS'
            AND date >= ? ORDER BY ROWID DESC LIMIT 32
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        if let cursor {
            sqlite3_bind_int64(statement, 1, cursor)
            sqlite3_bind_int64(statement, 2, Int64((Date.timeIntervalSinceReferenceDate - 120) * 1e9))
        }
        var high = cursor ?? 0
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return (high,nil) }
            guard result == SQLITE_ROW else { return nil }
            high = max(high, sqlite3_column_int64(statement, 0))
            if cursor == nil { return (high,nil) }
            var message = sqlite3_column_text(statement, 1).map { String(cString: $0) }
            if message?.isEmpty != false, let bytes = sqlite3_column_blob(statement, 2) {
                message = body(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 2))))
            }
            if let message, let value = code(in: message) { return (high,value) }
        }
    }
}

@MainActor
final class SMSCodeStore: ObservableObject {
    static let appID = "com.apple.MobileSMS"
    func width(fontSize: CGFloat, iconSize: CGFloat) -> CGFloat {
        guard let code else { return 0 }
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
        let digits = ("0" as NSString).size(withAttributes: [.font: font]).width * CGFloat(code.count)
        // Buttons, three gaps and horizontal padding match the SMS row.
        return ceil(iconSize + digits + 22 + 20 + 3 * 5 + 2 * 7)
    }
    static let appIcon = NSWorkspace.shared.icon(forFile: NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: appID)?.path ?? "/System/Applications/Messages.app")
    @Published private(set) var code: String?
    @Published private(set) var unavailable = false
    var onVisibilityChange: (() -> Void)?
    private var monitor: Task<Void, Never>?
    private var expiry: Date?

    func setEnabled(_ enabled: Bool) {
        monitor?.cancel()
        monitor = nil
        dismiss()
        unavailable = false
        guard enabled else { return }
        let path = NSHomeDirectory() + "/Library/Messages/chat.db"
        monitor = Task { [weak self] in
            var cursor: Int64?
            while !Task.isCancelled {
                let previous = cursor
                let result = await Task.detached(priority: .utility) {
                    SMSCodeReader.scan(path: path, after: previous)
                }.value
                guard !Task.isCancelled, let self else { return }
                if self.unavailable != (result == nil) { self.unavailable = result == nil }
                if let (high, value) = result {
                    cursor = high
                    if let value {
                        self.present(value)
                    }
                }
                if let expiry = self.expiry, expiry <= Date() { self.dismiss() }
                try? await Task.sleep(nanoseconds: result == nil ? 10_000_000_000 : 2_000_000_000)
            }
        }
    }

    private func present(_ value: String) {
        let widthChanged = code?.count != value.count
        expiry = Date().addingTimeInterval(90)
        code = value
        if widthChanged { onVisibilityChange?() }
    }

    #if DEBUG
    func preview() {
        guard let sample = SMSCodeReader.code(in: "【TaskDock 测试】验证码：268531，请勿泄露。") else { return }
        present(sample)
        let deadline = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            if self?.expiry == deadline { self?.dismiss() }
        }
    }
    #endif

    func dismiss() {
        expiry = nil
        guard code != nil else { return }
        code = nil
        onVisibilityChange?()
    }

    func copy() {
        guard let code else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.setString(code, forType: .string)
        dismiss()
    }
}
