# TaskDock

TaskDock 是 macOS 原生窗口切换工具。**Dock 模式**把图标和窗口任务项放在一条紧凑的底栏里。**Win10 模式**在屏幕底部展开任务栏，方便按标题切换窗口。

[下载已发布版本](https://github.com/evay-space/TaskDock/releases/latest)

## 安装

1. 下载 Apple Silicon 安装包，解压后打开 TaskDock。
2. 在权限提示中点“打开设置”，在“隐私与安全性 → 辅助功能”中允许 TaskDock 读取和切换窗口。
3. 在设置中选择显示模式，也可从菜单栏切回系统 Dock。

TaskDock 无需屏幕录制权限。使用 Apple Development 签名的安装包可能触发 macOS 的首次打开提示。

## 日常使用

- 点按任务项切换到对应窗口。再次点按当前焦点任务项可最小化窗口。右键或长按任务项可打开菜单。
- 常用 App 和文件夹可固定到收藏栏。支持拖动重排、图标悬停放大，以及按应用折叠多窗口。
- 任务栏可自动为重叠窗口留出空间。进入全屏时暂时隐藏任务栏，退出全屏后恢复。
- Safari 下载可以直接显示进度。Chrome 和 Edge 需安装[配套扩展](BrowserExtension/安装说明.txt)。
- 可在“通用 → 任务栏胶囊”中独立控制音乐播放和 PUNK 同步进度。查看 PUNK 进度需要本机配置对应的 Syncthing 共享文件夹。
- 可在“关于”中检查更新。更新保留已有收藏和偏好，外观快照只为缺少设置的安装提供默认值。

## 构建与验证

应用的最低运行目标是 macOS 12。编译使用能提供 macOS 26 原生玻璃接口的 SDK，以及与该 SDK 匹配的 Swift 工具链。

```sh
swift build
```

本机开发时可运行 `zsh scripts/build-and-run.sh`，脚本会构建项目内的 `AppBundle/TaskDock.app` 并重启本机 TaskDock。在双机共享目录操作前先读上一级的 [AGENTS.md](../AGENTS.md)。

- 下载扩展自测可运行 `node scripts/browser-extension-selftest.cjs`。
- PUNK 双机与进度自测可运行以下命令。

```sh
swiftc Sources/TaskDock/PunkSyncStatus.swift scripts/punk-sync-selftest.swift -o /tmp/taskdock-punk-sync-selftest
/tmp/taskdock-punk-sync-selftest
```

### 实机验收

- 在 Dock 模式和 Win10 模式分别打开 Finder、Chrome 的多个窗口，逐个切换、最小化后恢复并关闭，确认标题和焦点跟着真实窗口更新。
- 尝试截图、全屏视频及退出全屏，再切回系统 Dock，确认显示和 Dock 偏好能恢复。
- 同时显示下载、音乐和 PUNK 胶囊，检查狭窄屏幕上的点击区域。关闭一个胶囊，检查剩余任务项和废纸篓的位置。
- 从正式包升级时检查收藏和偏好。用全新的用户环境检查首次授权和 Dock 图标。

部分 App 提供的辅助功能数据有限，单窗口切换可能退化为激活整个 App。任务栏默认绘制在主屏幕。

## 购买与发布

- 购买流程为 7 天试用、¥59 一次购买授权。用户扫码后发送申请，客服核款后邮件发码，App 可离线激活。打开申请邮件只生成草稿。
- 授权回归可运行 `zsh scripts/sale-readiness-selftest.sh`。测试使用隔离的钥匙串项目和临时测试密钥。
- 发布前阅读[发布约定](docs/release-policy.md)。发布打包用 `zsh scripts/preflight_release.sh`，可用 `TASKDOCK_OUTPUT_DIRECTORY` 指定输出目录。
