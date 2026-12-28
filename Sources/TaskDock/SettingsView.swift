import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TaskDockBrowserProtocol

private enum SettingsPalette {
    private static func color(_ name: String, light: CGFloat, dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: NSColor.Name(name)) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(white: isDark ? dark : light, alpha: 1)
        })
    }

    static let navigation = color("TaskDockSettingsNavigation", light: 0.985, dark: 0.17)
    static let page = color("TaskDockSettingsPage", light: 0.965, dark: 0.13)
    static let group = color("TaskDockSettingsGroup", light: 0.945, dark: 0.19)
}

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case appearance
    case about
    case developer

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return "通用"
        case .appearance: return "外观"
        case .about: return "关于"
        case .developer: return "开发者调试"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "circle.lefthalf.filled"
        case .about: return "info.circle"
        case .developer: return "hammer"
        }
    }
}

struct SettingsView: View {
    @AppStorage(MinimalTaskbarSizing.distinctItemsKey) private var minimalDistinctItems = false
    @AppStorage(SettingsStore.taskbarOptionAvoidanceKey) private var taskbarOptionAvoidance = true
    @AppStorage(SettingsStore.minimalOptionAvoidanceKey) private var minimalOptionAvoidance = true
    @AppStorage(SettingsStore.layoutSwitchShortcutEnabledKey) private var layoutSwitchShortcutEnabled = true
    @AppStorage(LayoutSwitchShortcutSettings.keyCodeKey) private var layoutSwitchKeyCode = LayoutSwitchShortcutSettings.defaultKeyCode
    @AppStorage(LayoutSwitchShortcutSettings.modifiersKey) private var layoutSwitchModifiers = LayoutSwitchShortcutSettings.defaultModifiers
    @AppStorage(LayoutSwitchShortcutSettings.characterKey) private var layoutSwitchCharacter = "h"
    @StateObject private var launchAtLogin = LaunchAtLoginSettings()
    @ObservedObject var settings: SettingsStore
    @ObservedObject var license: LicenseService
    @ObservedObject private var updateChecker = UpdateChecker.shared
    @State private var selectedTab: SettingsTab = .general
    @AppStorage(DeveloperDebugSettings.entryVisibleKey) private var developerEntryVisible = false
    @AppStorage(DeveloperDebugSettings.iconScaleMillisecondsKey)
    private var iconScaleMilliseconds = DeveloperDebugSettings.defaultIconScaleMilliseconds
    @AppStorage(DeveloperDebugSettings.collapseMillisecondsKey)
    private var collapseMilliseconds = DeveloperDebugSettings.defaultCollapseMilliseconds
    @AppStorage(DeveloperDebugSettings.capsuleToIconAnimationKey) private var capsuleToIconAnimation = true
    @AppStorage(DeveloperDebugSettings.taskCapsuleHeightKey) private var taskCapsuleHeightPercent = DeveloperDebugSettings.defaultTaskCapsuleHeightPercent
    @AppStorage(DeveloperDebugSettings.minimalTaskCapsuleEnabledKey) private var minimalTaskCapsuleEnabled = true
    @AppStorage(MinimizeShortcutSettings.keyCodeKey) private var minimizeKeyCode = Int(MinimizeShortcutSettings.defaultKeyCode)
    @AppStorage(MinimizeShortcutSettings.modifiersKey) private var minimizeModifiers = Int(MinimizeShortcutSettings.defaultModifiers)
    @AppStorage(MinimizeShortcutSettings.characterKey) private var minimizeCharacter = "d"
    @AppStorage(SystemDockSwitchShortcutSettings.keyCodeKey) private var systemDockSwitchKeyCode = SystemDockSwitchShortcutSettings.defaultKeyCode
    @AppStorage(SystemDockSwitchShortcutSettings.modifiersKey) private var systemDockSwitchModifiers = SystemDockSwitchShortcutSettings.defaultModifiers
    @AppStorage(SystemDockSwitchShortcutSettings.characterKey) private var systemDockSwitchCharacter = SystemDockSwitchShortcutSettings.defaultCharacter
    @AppStorage(StandardLayoutAvoidanceSettings.enabledKey) private var windowAvoidanceEnabled = true
    @AppStorage(StandardLayoutAvoidanceSettings.animatedKey) private var windowAvoidanceAnimated = false
    @State private var browserBridgeMessage = ""
    let onChanged: () -> Void
    let onVisualChanged: () -> Void
    let onLayoutChanged: () -> Void
    let onOpenLicense: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(SettingsTab.allCases.filter {
                    $0 != .developer || developerEntryVisible
                }) { tab in
                    if tab == firstVisibleEasterEggTab {
                        Divider().frame(height: 30).padding(.horizontal, 5)
                    }
                    Button {
                        selectedTab = tab
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: tab.systemImage)
                                .font(.system(size: 18, weight: .medium))
                                .frame(height: 21)
                            Text(tab.label)
                                .font(.system(size: 10, weight: selectedTab == tab ? .semibold : .medium))
                        }
                        .foregroundStyle(selectedTab == tab ? Color.accentColor : Color.secondary)
                        .frame(minWidth: 62, maxWidth: 80)
                        .frame(height: 44)
                        .background(
                            selectedTab == tab ? Color.primary.opacity(0.06) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 9)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 24)
            .padding(.trailing, 14)
            .padding(.bottom, 4)
            .background(SettingsPalette.navigation)

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)

            Group {
                switch selectedTab {
                case .general: generalTab
                case .appearance: appearanceTab
                case .about: aboutTab
                case .developer:
                    if developerEntryVisible { developerTab } else { generalTab }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SettingsPalette.page)
        }
        .frame(minWidth: 760, minHeight: 560)
        .onAppear {
            launchAtLogin.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
        .onChange(of: developerEntryVisible) { visible in
            if !visible, selectedTab == .developer { selectedTab = .about }
        }
    }

    private var firstVisibleEasterEggTab: SettingsTab? {
        developerEntryVisible ? .developer : nil
    }

    private var developerTab: some View {
        tabScrollView {
            settingsSection(title: "设置入口", description: "调试设置在重启后保留。") {
                Button("隐藏“开发者调试”入口") {
                    developerEntryVisible = false
                    selectedTab = .about
                }
            }
            settingsSection(title: "模式切换快捷键") {
                Toggle("启用 Win10模式与 Dock模式切换", isOn: $layoutSwitchShortcutEnabled)
                HStack {
                    Text("Win10模式与 Dock模式")
                    Spacer()
                    GlobalShortcutRecorder(
                        keyCode: $layoutSwitchKeyCode, modifiers: $layoutSwitchModifiers,
                        character: $layoutSwitchCharacter, label: "录制模式切换快捷键",
                        isAvailable: {
                            ($0 != minimizeKeyCode || $1 != minimizeModifiers)
                                && ($0 != systemDockSwitchKeyCode || $1 != systemDockSwitchModifiers)
                        }
                    )
                    .disabled(!layoutSwitchShortcutEnabled)
                }
                .onChange(of: layoutSwitchShortcutEnabled) { _ in onChanged() }
                .onChange(of: layoutSwitchKeyCode) { _ in onChanged() }
                .onChange(of: layoutSwitchModifiers) { _ in onChanged() }
                Text("默认 ⌃⌥⇧⌘H，每按一次切换一个模式。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            settingsSection(title: "任务项长度") {
                taskbarMaximumWidthSlider
            }
            settingsSection(title: "任务栏留白与文字") {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("任务栏两侧留白")
                            Spacer()
                            Text("\(Int(settings.taskbarSideInset.rounded())) pt")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        ReleaseTunedSlider(
                            value: $settings.taskbarSideInset,
                            in: SettingsStore.taskbarSideInsetRange,
                            defaultValue: ReleaseTunedSlider.preset("taskdock.taskbarLeadingInset", fallback: 88)
                        )
                        .accessibilityLabel("任务栏两侧留白")
                        .onChange(of: settings.taskbarSideInset) { _ in onLayoutChanged() }
                        HStack {
                            Text("窄")
                            Spacer()
                            Text("宽")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    Divider()

                    HStack {
                        Text("任务项文字大小")
                        Spacer()
                        Picker("任务项文字大小", selection: $settings.taskbarItemFontSize) {
                            ForEach(SettingsStore.taskbarItemFontSizes, id: \.self) { size in
                                Text("\(Int(size)) pt").tag(size)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize(horizontal: true, vertical: false)
                        .onChange(of: settings.taskbarItemFontSize) { _ in onVisualChanged() }
                    }
                }
            }
            settingsSection(title: "底栏与胶囊细节") {
                settingsToggle(
                    title: "Dock 模式显示任务项胶囊",
                    description: "关闭后去掉 Dock 模式任务项的胶囊底框，任务项图标放大至与其他 Dock 图标相同大小并水平对齐。",
                    isOn: Binding(
                        get: { minimalTaskCapsuleEnabled },
                        set: { minimalTaskCapsuleEnabled = $0; onLayoutChanged() }
                    )
                )
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("任务项胶囊高度")
                        Spacer()
                        Text("\(Int(taskCapsuleHeightPercent.rounded()))%")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    ReleaseTunedSlider(value: Binding(
                        get: { taskCapsuleHeightPercent },
                        set: { taskCapsuleHeightPercent = $0.rounded() }
                    ), in: DeveloperDebugSettings.taskCapsuleHeightRange, defaultValue: DeveloperDebugSettings.defaultTaskCapsuleHeightPercent)
                    .accessibilityLabel("任务项胶囊高度")
                    .accessibilityValue("\(Int(taskCapsuleHeightPercent.rounded()))%")
                    Text("窗口、下载、音乐和短信任务项共用，默认 82%，100% 为原始高度。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                settingsToggle(
                    title: "Dock 模式任务栏与任务项动画",
                    description: "任务栏伸缩与任务项展开、收起同步，共用下方时长。",
                    isOn: $capsuleToIconAnimation
                )
                VStack(spacing: 4) {
                    HStack {
                        Text("任务栏与任务项动画时长")
                        Spacer()
                        Text("\(Int(collapseMilliseconds.rounded())) 毫秒")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    ReleaseTunedSlider(value: Binding(
                        get: { collapseMilliseconds },
                        set: { collapseMilliseconds = ($0 / 10).rounded() * 10 }
                    ), in: DeveloperDebugSettings.collapseRange,
                       defaultValue: DeveloperDebugSettings.defaultCollapseMilliseconds)
                    .accessibilityLabel("任务栏与任务项动画时长")
                    .accessibilityValue("\(Int(collapseMilliseconds.rounded())) 毫秒")
                    HStack { Text("快"); Spacer(); Text("慢") }
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(!capsuleToIconAnimation)
                Divider()
                let scaleLimit = min(1000, max(80, collapseMilliseconds))
                let scaleValue = min(scaleLimit, max(10, iconScaleMilliseconds))
                VStack(spacing: 4) {
                    HStack {
                        Text("任务项与图标切换时的缩放时长")
                        Spacer()
                        Text("\(Int(scaleValue.rounded())) 毫秒")
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                    ReleaseTunedSlider(value: Binding(
                        get: { scaleValue },
                        set: { iconScaleMilliseconds = ($0 / 10).rounded() * 10 }
                    ), in: 10.0...scaleLimit,
                       defaultValue: min(scaleLimit, DeveloperDebugSettings.defaultIconScaleMilliseconds))
                    .accessibilityLabel("任务项与图标切换时的缩放时长")
                    .accessibilityValue("\(Int(scaleValue.rounded())) 毫秒")
                    Text("收起时放大，展开时缩小。最长为上方动画总时长。").frame(maxWidth: .infinity, alignment: .leading)
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(!capsuleToIconAnimation)
                Divider()
                TaskbarBlackBackgroundSettingsView()
                Divider()
                TaskbarItemHazeSettingsView()
            }
            settingsSection(title: "窗口避让") {
                StandardLayoutAvoidanceSettingsView()
            }
            settingsSection(title: "焦点蓝条特效") { FocusIndicatorEffectDebugSettingsView() }
            settingsSection(title: "浮动气泡窗口") { DeveloperDebugSettingsView() }
            settingsSection(title: "图标间距") { IconSpacingDebugSettingsView(onLayoutChanged: onLayoutChanged) }
            settingsSection(title: "虚拟图标过渡") { VirtualIconDebugSettingsView() }
        }
    }

    private var generalTab: some View {
        tabScrollView {
            settingsSection(title: "启动与收藏") {
                settingsToggle(
                    title: "开机启动",
                    description: launchAtLogin.detail,
                    isOn: Binding(
                        get: { launchAtLogin.isOn },
                        set: { launchAtLogin.setEnabled($0) }
                    )
                )
                .disabled(!launchAtLogin.isSupported)
                if launchAtLogin.state == .requiresApproval {
                    Button("打开系统登录项") { launchAtLogin.openSystemSettings() }
                        .controlSize(.small)
                }
                if let message = launchAtLogin.errorMessage {
                    Text(message).font(.caption).foregroundStyle(.red)
                }

                Divider()

                settingsToggle(
                    title: "收藏栏同步系统 Dock",
                    description: "同步系统 Dock 的固定 App、文件夹及临时 App；任一边调整都会双向同步，Finder 始终保留。",
                    isOn: Binding(
                        get: { settings.dockFavoritesSyncEnabled },
                        set: { settings.setDockFavoritesSyncEnabled($0); onChanged() }
                    )
                )
                if let error = settings.dockFavoritesSyncError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            settingsSection(title: "任务栏胶囊") {
                settingsToggle(
                    title: "显示短信验证码胶囊",
                    description: "仅在本机识别新短信，90 秒后自动收起。需 iPhone 转发短信，并允许 TaskDock 完全磁盘访问。",
                    isOn: $settings.smsCodeEnabled
                )
                if settings.smsCodeEnabled && settings.smsUnavailable {
                    Text("暂时无法读取信息，请检查完全磁盘访问权限。").foregroundStyle(.secondary)
                }
                Divider()
                settingsToggle(
                    title: "显示音乐播放胶囊",
                    description: "显示歌名、演唱者和播放控制。关闭后立即停止检测音乐播放器。",
                    isOn: $settings.musicPlaybackEnabled
                )
                Divider()
                settingsToggle(
                    title: "显示 Syncthing 同步胶囊",
                    description: "显示 PUNK 的同步进度。关闭后停止查询进度，文件继续同步。",
                    isOn: $settings.syncthingCapsuleEnabled
                )
            }

            settingsSection(title: "窗口与避让") {
                settingsToggle(
                    title: "自动避让任务栏",
                    description: "开启后，与任务栏重叠的小窗口自动上移、大窗口自动收底边。",
                    isOn: $windowAvoidanceEnabled
                )
                settingsToggle(
                    title: "收边动画过渡",
                    description: "开启后平滑收边（带兜底）；关闭则直接一步到位。",
                    isOn: $windowAvoidanceAnimated
                )
                .disabled(!windowAvoidanceEnabled)

                Divider()

                settingsToggle(
                    title: "Finder 标签按窗口显示",
                    description: "开启后每个 Finder 标签单独作为一个窗口项显示；关闭时按原生窗口显示。",
                    isOn: Binding(
                        get: { settings.showsFinderTabsAsWindows(in: settings.layoutMode) },
                        set: { enabled in
                            settings.setShowsFinderTabsAsWindows(enabled, in: .taskbar)
                            settings.setShowsFinderTabsAsWindows(enabled, in: .minimal)
                            onChanged()
                        }
                    )
                )
            }

            settingsSection(title: "快捷键") {
                shortcutSettings
            }

            settingsSection(title: "浏览器下载进度", description: "Safari 无需扩展自动显示进度；Chrome / Edge 安装配套扩展后，仅在本机传输文件名与进度。") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(ProgressBrowser.bridgeBrowsers, id: \.rawValue) { browser in
                        HStack(spacing: 10) {
                            Text(browser.label)
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Text(BrowserProgressIntegration.configured(browser) ? "已配置" : "未配置")
                                .font(.caption)
                                .foregroundStyle(BrowserProgressIntegration.configured(browser) ? Color.secondary : Color.secondary.opacity(0.8))
                            Button("连接") {
                                do {
                                    try BrowserProgressIntegration.register(browser)
                                    browserBridgeMessage = "已配置 \(browser.label)。请在浏览器扩展管理页加载配套扩展；具体步骤见安装说明。"
                                } catch { browserBridgeMessage = error.localizedDescription }
                            }
                            .controlSize(.small)
                            Button("断开") {
                                do {
                                    try BrowserProgressIntegration.unregister(browser)
                                    browserBridgeMessage = "已断开 \(browser.label) 的本机通信。扩展残留进度最多 15 秒后消失。"
                                } catch { browserBridgeMessage = error.localizedDescription }
                            }
                            .controlSize(.small)
                            .disabled(!BrowserProgressIntegration.configured(browser))
                        }
                    }
                    Divider()
                    HStack(spacing: 10) {
                        Button("打开扩展文件夹", action: BrowserProgressIntegration.openExtensionFolder)
                            .controlSize(.small)
                        Button("查看安装说明", action: BrowserProgressIntegration.openInstructions)
                            .controlSize(.small)
                        Spacer()
                    }
                    if !browserBridgeMessage.isEmpty {
                        Text(browserBridgeMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var shortcutSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("最小化全部窗口")
                        .font(.system(size: 12, weight: .medium))
                    Text("按一次最小化所有窗口，再按一次恢复；删除快捷键即关闭。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                GlobalShortcutRecorder(
                    keyCode: $minimizeKeyCode,
                    modifiers: $minimizeModifiers,
                    character: $minimizeCharacter,
                    allowsClearing: true,
                    isAvailable: {
                        ($0 != layoutSwitchKeyCode || $1 != layoutSwitchModifiers)
                            && ($0 != systemDockSwitchKeyCode || $1 != systemDockSwitchModifiers)
                    }
                )
            }
            .padding(.vertical, 4)
            .onChange(of: minimizeKeyCode) { _ in onChanged() }
            .onChange(of: minimizeModifiers) { _ in onChanged() }

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("切换回系统 Dock")
                        .font(.system(size: 12, weight: .medium))
                    Text("默认 ⌃⌥⇧⌘J，在 TaskDock 与系统 Dock 之间切换；删除快捷键即关闭。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                GlobalShortcutRecorder(
                    keyCode: $systemDockSwitchKeyCode,
                    modifiers: $systemDockSwitchModifiers,
                    character: $systemDockSwitchCharacter,
                    label: "录制切换系统 Dock 快捷键",
                    allowsClearing: true,
                    isAvailable: {
                        ($0 != minimizeKeyCode || $1 != minimizeModifiers)
                            && ($0 != layoutSwitchKeyCode || $1 != layoutSwitchModifiers)
                    }
                )
            }
            .padding(.vertical, 4)
            .onChange(of: systemDockSwitchKeyCode) { _ in onChanged() }
            .onChange(of: systemDockSwitchModifiers) { _ in onChanged() }

            Divider()

            settingsToggle(
                title: "长按 Option 手动检查重叠",
                description: "按住 Option 约 0.6 秒立即避让当前所有重叠窗口。",
                isOn: Binding(
                    get: { settings.layoutMode == .minimal ? minimalOptionAvoidance : taskbarOptionAvoidance },
                    set: { enabled in
                        taskbarOptionAvoidance = enabled
                        minimalOptionAvoidance = enabled
                    }
                )
            )

            Divider()

            Text("任务栏显示期间：⌥ + 1–9 快速打开前 9 个图标/收藏项；Win10模式下 ⌥ + J/K/L/;/'/N/M/,/. 可切换前 9 个窗口任务项。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var taskbarMaximumWidthSlider: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("任务项最长长度")
                Spacer()
                Text("\(Int(settings.taskbarItemMaximumWidth.rounded())) pt")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            ReleaseTunedSlider(value: $settings.taskbarItemMaximumWidth,
                in: TaskbarItemSizing.maximumWidthRange, defaultValue: Double(TaskbarItemSizing.defaultFixedWidth))
                .accessibilityLabel("任务项最长长度")
                .onChange(of: settings.taskbarItemMaximumWidth) { _ in onLayoutChanged() }
        }
    }

    private var appearanceTab: some View {
        tabScrollView {
            settingsSection(title: "显示模式") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("布局样式")
                            .font(.system(size: 12, weight: .medium))
                        Text(settings.layoutMode == .minimal
                             ? "居中随内容伸缩；单窗口保留图标（Finder 与已连接远程桌面除外），多窗口展开为任务胶囊。"
                             : "贴底通栏排布；左侧固定收藏栏，右侧展开全部窗口任务胶囊。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 16)
                    Picker("显示模式", selection: $settings.layoutMode) {
                        ForEach(TaskDockLayoutMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize(horizontal: true, vertical: false)
                    .onChange(of: settings.layoutMode) { _ in onLayoutChanged() }
                }
                .padding(.vertical, 2)
            }

            settingsSection(title: "位置与尺寸", description: "两种显示模式共用任务栏大小与图标放大倍率。") {
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("任务栏大小")
                            Spacer()
                            Text("\(Int(settings.taskbarHeight.rounded())) pt")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        ReleaseTunedSlider(
                            value: $settings.taskbarHeight,
                            in: SettingsStore.taskbarHeightRange,
                            defaultValue: ReleaseTunedSlider.preset("taskdock.taskbarHeight", fallback: 50)
                        )
                        .accessibilityLabel("任务栏大小")
                        .onChange(of: settings.taskbarHeight) { _ in onLayoutChanged() }
                        HStack {
                            Text("小")
                            Spacer()
                            Text("大")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("图标放大")
                            Spacer()
                            Text(settings.favoriteMagnificationScale <= 1.01
                                 ? "关闭"
                                 : String(format: "%.1fx", settings.favoriteMagnificationScale))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        ReleaseTunedSlider(
                            value: $settings.favoriteMagnificationScale,
                            in: 1...2.4,
                            defaultValue: ReleaseTunedSlider.preset("taskdock.favoriteMagnificationScale", fallback: 1.5)
                        )
                        .accessibilityLabel("图标放大倍率")
                        .onChange(of: settings.favoriteMagnificationScale) { _ in onLayoutChanged() }
                        HStack {
                            Text("关闭")
                            Spacer()
                            Text("大")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

            }

            settingsSection(title: "任务栏材质", description: "macOS 26 及以上使用原生液态玻璃，旧系统使用毛玻璃。") {
                HStack(alignment: .top, spacing: 28) {
                    ExperimentalTaskbarGlassSettingsView()

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("背景透明度")
                            Spacer()
                            Text("\(Int((settings.taskbarBackgroundTransparency * 100).rounded()))%")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        ReleaseTunedSlider(
                            value: $settings.taskbarBackgroundTransparency,
                            in: 0...1,
                            defaultValue: ReleaseTunedSlider.preset("taskdock.taskbarBackgroundTransparency", fallback: 0)
                        )
                        .accessibilityLabel("任务栏背景透明度")
                        .onChange(of: settings.taskbarBackgroundTransparency) { _ in onVisualChanged() }
                        HStack {
                            Text("更实")
                            Spacer()
                            Text("更透明")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            settingsSection(title: "任务项外观") {
                HStack {
                    Text("微信窗口标识")
                    Spacer()
                    Picker("微信窗口标识", selection: $settings.weChatBadgeBeforeTitle) {
                        Text("图标右下角").tag(false)
                        Text("标题前").tag(true)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                    .onChange(of: settings.weChatBadgeBeforeTitle) { _ in onLayoutChanged() }
                }
                settingsToggle(
                    title: "区分选中与未选中任务项",
                    description: "增强当前焦点窗口胶囊与后台窗口胶囊的明暗对比。",
                    isOn: Binding(
                        get: { minimalDistinctItems },
                        set: { minimalDistinctItems = $0; onVisualChanged() }
                    )
                )
            }
        }
    }

    private var aboutTab: some View {
        tabScrollView {
            settingsSection(title: "关于应用") {
                HStack(spacing: 16) {
                    RightClickEasterEggLogo {
                        developerEntryVisible = true
                    }
                    .frame(width: 64, height: 64)

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("TaskDock")
                                .font(.title2.weight(.bold))
                            Text("v\(updateChecker.currentVersion)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        Text("让窗口切换更顺手")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Link("联系邮箱：tee@live.cn", destination: URL(string: "mailto:tee@live.cn")!)
                            .font(.caption)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 6) {
                        Button("检查更新") { updateChecker.check() }
                            .disabled(isChecking)
                        updateStatusView
                    }
                }
                .padding(.vertical, 4)
            }

            purchaseSettings
        }
    }

    private var purchaseSettings: some View {
        settingsSection(title: "购买与激活", description: "7 天完整试用，¥59 一次购买授权；人工核款后通过邮件发码。") {
            HStack {
                Text(license.hasPermanentTrial ? "永久试用" : (license.activatedLicenseCode.isEmpty && !LicenseStatus.hasValidPurchase) ?
                    (license.isUnlocked ? "试用剩余 \(license.remainingDays) 天" : "试用已结束") : "已购买授权")
                Spacer()
                Button("购买与激活…", action: onOpenLicense)
            }
        }
    }

    private func tabScrollView<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                content()
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func settingsToggle(
        title: String,
        description: String,
        icon: NSImage? = nil,
        isOn: Binding<Bool>
    ) -> some View {
        HStack(spacing: 10) {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 24, height: 24)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(.accentColor)
                .accessibilityLabel(title)
                .accessibilityHint(description)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }

    private func settingsSection<Content: View>(
        title: String,
        description: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .padding(.leading, 8)
            if let description {
                Text(description)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 8)
            }
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(SettingsPalette.group, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.primary.opacity(0.055), lineWidth: 1)
            }
        }
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isChecking: Bool {
        switch updateChecker.status {
        case .checking, .downloading, .verifying, .installing: return true
        default: return false
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updateChecker.status {
        case .idle:
            Text("可检查 Gitee Release")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .checking:
            updateProgress("正在检查…")
        case .upToDate(let version):
            Label("已是最新版（\(version)）", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .updateAvailable(let update):
            Button("下载并重启 \(update.version)") { updateChecker.downloadAndRestart(update) }
                .controlSize(.small)
        case .downloading(let version):
            HStack(spacing: 8) {
                if let progress = updateChecker.downloadProgress {
                    ProgressView(value: progress).frame(width: 110)
                    Text("正在下载 \(version) \(Int(progress * 100))%")
                } else {
                    ProgressView().frame(width: 110)
                    Text("正在下载 \(version)…")
                }
            }
            .font(.caption)
        case .verifying:
            updateProgress("正在验证…")
        case .installing:
            updateProgress("正在安装并重启…")
        case .failed(let message, let releaseURL):
            HStack {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                if let releaseURL {
                    Button("打开发布页") { updateChecker.openRelease(releaseURL) }
                }
            }
            .font(.caption)
        }
    }

    private func updateProgress(_ text: String) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
