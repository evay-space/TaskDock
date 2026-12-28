import Foundation
import SQLite3

@main
struct SMSAndTaskTitlesTests {
    static func main() {
        let path = NSTemporaryDirectory() + UUID().uuidString
        var db: OpaquePointer?
        precondition(sqlite3_open(path, &db) == SQLITE_OK)
        defer {
            sqlite3_close(db)
            try? FileManager.default.removeItem(atPath: path)
        }
        func execute(_ sql: String) { precondition(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK) }
        execute("CREATE TABLE message(text TEXT, attributedBody BLOB, service TEXT, is_from_me INTEGER, date INTEGER)")
        let now = Int64(Date.timeIntervalSinceReferenceDate * 1e9)
        execute("INSERT INTO message VALUES ('验证码 123456',NULL,'SMS',0,\(now))")
        let initial = SMSCodeReader.scan(path: path, after: nil)!
        precondition(initial.0 == 1 && initial.1 == nil)
        execute("INSERT INTO message VALUES ('验证码：001234',NULL,'SMS',0,\(now))")
        execute("INSERT INTO message VALUES ('验证码：111111',NULL,'SMS',1,\(now))")
        execute("INSERT INTO message VALUES ('验证码：222222',NULL,'iMessage',0,\(now))")
        execute("INSERT INTO message VALUES ('验证码：333333',NULL,'SMS',0,0)")
        let first = SMSCodeReader.scan(path: path, after: initial.0)!
        precondition(first.1 == "001234")
        precondition(SMSCodeReader.scan(path: path, after: first.0)?.1 == nil)
        let body = Array("4567 is your verification code".utf8)
        let blob = ([1,43,UInt8(body.count)] + body).map { String(format:"%02x",$0) }.joined()
        execute("INSERT INTO message VALUES (NULL,X'\(blob)','SMS',0,\(now))")
        precondition(SMSCodeReader.scan(path: path, after: first.0)?.1 == "4567")
        precondition(SMSCodeReader.code(in:"订单号 123456") == nil)
        precondition(SMSCodeReader.code(in:"验证码 1234567890") == nil)
        for title in ["群聊天记录", "群聊记录", "群聊天记录 - 测试", "测试的聊天记录", "测试 - 群聊天记录", "聊天记录：测试"] {
            precondition(DelayedTaskItemPolicy.matchesWeChatViewer(title:title))
        }
        precondition(!DelayedTaskItemPolicy.matchesWeChatViewer(title:"微信"))
        let start = Date()
        let pending = DelayedTaskItemPolicy.pendingWindows(["a"],previouslySeen:[],pending:[:],now:start)
        precondition(pending["a"] == start)
        precondition(DelayedTaskItemPolicy.pendingWindows(["a"],previouslySeen:["a"],pending:pending,now:start.addingTimeInterval(9))["a"] != nil)
        precondition(DelayedTaskItemPolicy.pendingWindows(["a"],previouslySeen:["a"],pending:pending,now:start.addingTimeInterval(10)).isEmpty)
        for title in ["测试 设置", "偏好设置", "Settings – General", "测试 - Preferences"] {
            precondition(WindowDisplayTitle.isSettings(title,app:"测试",bundle:nil))
        }
        precondition(!WindowDisplayTitle.isSettings("如何设置通知",app:"测试",bundle:nil))
        print("SMS, viewer delay and settings titles passed")
    }
}
