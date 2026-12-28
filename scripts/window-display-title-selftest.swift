import Foundation
@main struct WindowDisplayTitleSelfTest {
    static func main() {
        func title(_ raw: String, _ app: String = "com.microsoft.edgemac", note: String? = nil) -> String {
            WindowDisplayTitle.resolve(rawTitle: raw, applicationName: "备忘录", bundleIdentifier: app, selectedNoteTitle: note)
        }
        precondition(WindowDisplayTitle.isSettings("通用", app: "示例", bundle: nil, identifier: "ExamplePreferencesWindow"))
        precondition(WindowDisplayTitle.isSettings("外观", app: "示例", bundle: nil, toolbarLabels: ["通用", "外观", "高级"]))
        precondition(WindowDisplayTitle.isSettings("个人资料", app: "Edge", bundle: nil, document: "edge://settings/profiles"))
        precondition(WindowDisplayTitle.isSettings("General", app: "Example", bundle: nil, identifier: "SettingsWindowController"))
        precondition(WindowDisplayTitle.isSettings("隐私", app: "系统设置", bundle: "com.apple.systempreferences"))
        precondition(WindowDisplayTitle.isSettings("示例偏好设置 — 高级", app: "示例", bundle: nil))
        precondition(!WindowDisplayTitle.isSettings("通用", app: "示例", bundle: nil))
        precondition(!WindowDisplayTitle.isSettings("设置", app: "访达", bundle: "com.apple.finder", document: "file:///Desktop/Settings"))
        precondition(!WindowDisplayTitle.isSettings("如何设置通知", app: "示例", bundle: nil))
        precondition(title("iCloud全部 – 23个备忘录", "com.apple.Notes", note: "项目安排") == "项目安排")
        precondition(title("iCloud全部 – 23个备忘录", "com.apple.Notes") == "iCloud全部")
        precondition(title("All iCloud – 23 notes", "com.apple.Notes") == "All iCloud")
        precondition(title("独立备忘录", "com.apple.Notes") == "独立备忘录")
        precondition(WindowDisplayTitle.noteTitle(from: "标题\n正文保留在备忘录中") == "标题")
        precondition(WindowDisplayTitle.noteTitle(from: "\n正文不能代替标题") == nil)
        for raw in ["店铺运营详情页 - 内存使用量高 - 1.0 GB", "店铺运营详情页 — 内存使用量高 — 1.0 GB…"] {
            precondition(title(raw) == "店铺运营详情页", raw)
        }
        precondition(title("店铺运营详情页 - High memory usage: 1.0 GB - Microsoft Edge") == "店铺运营详情页 - Microsoft Edge")
        precondition(title("商品列表 - 内存使用量高 - 835 MB - evay") == "商品列表 - evay")
        precondition(title("内存使用量高的原因 - Microsoft Edge") == "内存使用量高的原因 - Microsoft Edge")
        precondition(title("教程 - Memory usage in Swift") == "教程 - Memory usage in Swift")
        precondition(title("教程 - 内存使用量高 - 1.0 GB", "com.apple.Safari") == "教程 - 内存使用量高 - 1.0 GB")
        let uu = UURemoteWindowPolicy.bundleIdentifier
        let remoteTitle = WindowDisplayTitle.resolve(rawTitle: "正在控制 - EH机",
            applicationName: "UU远程", bundleIdentifier: uu)
        precondition(remoteTitle == "EH机")
        precondition(UURemoteWindowPolicy.isConnectedDeviceWindow(
            bundleIdentifier: uu, title: remoteTitle, applicationName: "UU远程"))
        for title in ["UU远程", "主界面", "登录", "设置"] {
            precondition(!UURemoteWindowPolicy.isConnectedDeviceWindow(
                bundleIdentifier: uu, title: title, applicationName: "UU远程"))
        }
        precondition(UURemoteWindowPolicy.deviceName(fromDisplayLabel: "显示屏1 (Built-in Display) 测试主机") == "测试主机")
        precondition(UURemoteWindowPolicy.deviceName(fromDisplayLabel: "Display 2 (External Monitor) Test Host") == "Test Host")
        precondition(UURemoteWindowPolicy.deviceName(fromDisplayLabel: "显示屏1 (Built-in Display)") == nil)
        print("WINDOW_DISPLAY_TITLE_OK")
    }
}
