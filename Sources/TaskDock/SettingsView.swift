import AppKit
import FinderSync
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
    case taskbar
    case minimal
    case blacklist
    case about
    case dockCompanion
    case files
    case developer

    var id: String { rawValue }

    var label: String {
        switch self {
        case .general: return "通用"
        case .appearance: return "外观"
        case .taskbar: return "Win10模式"
        case .minimal: return "Dock模式"
        case .blacklist: return "黑名单"
        case .about: return "关于"
        case .files: return "右键功能"
        case .dockCompanion: return "融合模式"
        case .developer: return "开发者调试"
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "circle.lefthalf.filled"
        case .taskbar: return "menubar.dock.rectangle"
        case .minimal: return "rectangle.compress.vertical"
        case .blacklist: return "rectangle.stack.badge.minus"
        case .about: return "info.circle"
        case .files: return "doc.badge.plus"
        case .dockCompanion: return "dock.rectangle"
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
    @AppStorage(RecentAppHoverBehavior.settingsKey) private var recentAppHoverBehavior = RecentAppHoverBehavior.nameBubble.rawValue
    @AppStorage(FavoriteFolderClickBehavior.settingsKey) private var favoriteFolderClickBehavior = FavoriteFolderClickBehavior.popoverList.rawValue
    @ObservedObject var settings: SettingsStore
    @ObservedObject var license: LicenseService
    @ObservedObject private var updateChecker = UpdateChecker.shared
    @State private var selectedTab: SettingsTab = .general
    @State private var fileEntries = FileTypeSettings.load()
    @State private var customFileTitle = ""
    @State private var customFileExtension = ""
    @State private var fileTypeMessage = ""
    @AppStorage(FileTypeSettings.enabledKey, store: UserDefaults(suiteName: FileTypeSettings.domain))
    private var rightClickEnabled = false
    @AppStorage(FileTypeSettings.entryVisibleKey, store: UserDefaults(suiteName: FileTypeSettings.domain))
    private var rightClickEntryVisible = false
    @AppStorage(DeveloperDebugSettings.entryVisibleKey) private var developerEntryVisible = false
    @AppStorage("fusionSettingsVisibleV1") private var fusionEntryVisible = false
    @AppStorage("taskdock.optionDEnabledV1") private var optionDEnabled = true
    @AppStorage(MinimizeShortcutSettings.keyCodeKey) private var minimizeKeyCode = Int(MinimizeShortcutSettings.defaultKeyCode)
    @AppStorage(MinimizeShortcutSettings.modifiersKey) private var minimizeModifiers = Int(MinimizeShortcutSettings.defaultModifiers)
    @AppStorage(MinimizeShortcutSettings.characterKey) private var minimizeCharacter = "d"
    @AppStorage("taskdock.magnificationPushesTasksV1") private var magnificationPushesTasks = false
    @State private var browserBridgeMessage = ""
    let windows: [WindowModel]
    let onChanged: () -> Void
    let onVisualChanged: () -> Void
    let onLayoutChanged: () -> Void
    let onOpenLicense: () -> Void

    private var apps: [(key: String, name: String, icon: NSImage?)] {
        let grouped = Dictionary(grouping: windows, by: { $0.appKey })
        let appKeys = Set(grouped.keys)
            .union(settings.blacklistedAppKeys)
            .union(settings.dockCompanionLeftAppKeys)
            .union(settings.dockCompanionRightAppKeys)
        return appKeys.map { key in
            if let first = grouped[key]?.first {
                return (key, first.applicationName, first.applicationIcon)
            }
            return applicationFallback(for: key)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var blacklistedApps: [(key: String, name: String, icon: NSImage?)] {
        apps.filter { settings.blacklistedAppKeys.contains($0.key) }
    }

    private static let defaultDockCompanionApps: [(key: String, name: String)] = [
        ("com.apple.finder", "Finder"),
        ("com.apple.Safari", "Safari"),
        ("com.kingsoft.wpsoffice.mac", "WPS Office"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("com.google.Chrome", "Google Chrome"),
        ("com.microsoft.Excel", "Microsoft Excel")
    ]

    private var dockCompanionApps: [(key: String, name: String, icon: NSImage?)] {
        let existing = Dictionary(uniqueKeysWithValues: apps.map { ($0.key, $0) })
        let added = Dictionary(uniqueKeysWithValues: settings.dockCompanionAddedApps.map { ($0.id, $0) })
        let defaultNames = Dictionary(uniqueKeysWithValues: Self.defaultDockCompanionApps.map { ($0.key, $0.name) })
        let keys = Set(existing.keys).union(added.keys).union(defaultNames.keys)
        return keys.map { key in
            if let app = existing[key], app.name != key { return app }
            if let app = added[key] {
                return (key, app.applicationName, favoriteIcon(for: app))
            }
            let fallback = applicationFallback(for: key)
            return (key, fallback.name == key ? (defaultNames[key] ?? key) : fallback.name, fallback.icon)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(SettingsTab.allCases.filter {
                    ($0 != .files || rightClickEntryVisible) && ($0 != .developer || developerEntryVisible)
                        && ($0 != .dockCompanion || fusionEntryVisible)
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
                case .taskbar: taskbarTab
                case .minimal: minimalTab
                case .blacklist: blacklistTab
                case .about: aboutTab
                case .files:
                    if rightClickEntryVisible { filesTab } else { generalTab }
                case .dockCompanion:
                    if fusionEntryVisible { dockCompanionTab } else { generalTab }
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
            if UserDefaults.standard.object(forKey: "fusionSettingsVisibleV1") == nil,
               rightClickEntryVisible || developerEntryVisible {
                fusionEntryVisible = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .taskDockOpenFileSettings)) { _ in
            guard rightClickEntryVisible else { return }
            fileEntries = FileTypeSettings.load()
            selectedTab = .files
        }
        .onChange(of: rightClickEntryVisible) { visible in
            if !visible, selectedTab == .files { selectedTab = .about }
        }
        .onChange(of: developerEntryVisible) { visible in
            if !visible, selectedTab == .developer { selectedTab = .about }
        }
        .onChange(of: fusionEntryVisible) { visible in
            if !visible, selectedTab == .dockCompanion { selectedTab = .about }
        }
    }

    private var firstVisibleEasterEggTab: SettingsTab? {
        if fusionEntryVisible { return .dockCompanion }
        if rightClickEntryVisible { return .files }
        return developerEntryVisible ? .developer : nil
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
                        isAvailable: { $0 != minimizeKeyCode || $1 != minimizeModifiers }
                    )
                    .frame(width: 118, height: 25)
                    .disabled(!layoutSwitchShortcutEnabled)
                }
                .onChange(of: layoutSwitchShortcutEnabled) { _ in onChanged() }
                .onChange(of: layoutSwitchKeyCode) { _ in onChanged() }
                .onChange(of: layoutSwitchModifiers) { _ in onChanged() }
                Text("默认 ⌃⌥⇧⌘H，每按一次切换一个模式。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            settingsSection(title: "窗口避让") {
                StandardLayoutAvoidanceSettingsView()
            }
            settingsSection(title: "浮动气泡窗口") { DeveloperDebugSettingsView() }
            settingsSection(title: "图标间距") { IconSpacingDebugSettingsView(onLayoutChanged: onLayoutChanged) }
            settingsSection(title: "虚拟图标过渡") { VirtualIconDebugSettingsView() }
        }
    }

    private var filesTab: some View {
        tabScrollView {
            settingsSection(title: "功能开关", description: "在 Finder 右键菜单中新建文件，并使用剪切与移动。") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("启用右键功能", isOn: $rightClickEnabled)
                    Button("隐藏“右键功能”入口") {
                        rightClickEntryVisible = false
                        selectedTab = .about
                    }
                    Text("隐藏设置入口后，已开启的右键功能会继续运行。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            finderCutSettings
            settingsSection(title: "Finder 右键新建文件", description: "所有新建类型收在“新建文件”子菜单。勾选显示的类型，用箭头调整顺序，改动立即生效。") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(fileEntries.indices, id: \.self) { index in
                        let entry = fileEntries[index]
                        HStack(spacing: 12) {
                            Toggle("\(entry.title)  .\(entry.fileExtension)", isOn: Binding(
                                get: { fileEntries[index].enabled },
                                set: { fileEntries[index].enabled = $0; saveFileEntries() }
                            ))
                            Spacer()
                            Button("↑") { moveFileEntry(at: index, by: -1) }
                                .disabled(index == 0)
                            Button("↓") { moveFileEntry(at: index, by: 1) }
                                .disabled(index == fileEntries.count - 1)
                            if !entry.isBuiltIn {
                                Button("移除") {
                                    fileEntries.remove(at: index)
                                    saveFileEntries()
                                }
                            }
                        }
                    }
                    Divider()
                    HStack {
                        TextField("名称，例如 JSON 文件", text: $customFileTitle)
                        TextField("扩展名，例如 json", text: $customFileExtension)
                            .frame(width: 145)
                        Button("添加类型") { addFileEntry() }
                    }
                    if !fileTypeMessage.isEmpty {
                        Text(fileTypeMessage).font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Excel、Word 使用空白文档模板；自定义类型生成空白文件。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!rightClickEnabled)
            settingsSection(title: "第三方右键菜单") {
                ContextMenuSettingsView()
            }
        }
    }

    private var finderCutSettings: some View {
            settingsSection(title: "Finder 剪切与移动", description: "选中文件后右键点“剪切”或按 ⌘X；在目标文件夹按 ⌘V，或右键点“粘贴并移动”。") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("剪切后会移动原文件。同名文件不会被覆盖；快捷键需要 TaskDock 保持运行。")
                    Button("打开 Finder 扩展设置") {
                        FIFinderSyncController.showExtensionManagementInterface()
                    }
                    Button("授权并测试 ⌘X") {
                        NotificationCenter.default.post(name: .taskDockTestFinderCut, object: nil)
                    }
                    Text("先在 Finder 选中测试文件，再点上方按钮检查快捷键授权。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!rightClickEnabled)
    }

    private func saveFileEntries() {
        FileTypeSettings.save(fileEntries)
    }

    private func moveFileEntry(at index: Int, by offset: Int) {
        let other = index + offset
        guard fileEntries.indices.contains(index), fileEntries.indices.contains(other) else { return }
        fileEntries.swapAt(index, other)
        saveFileEntries()
    }

    private func addFileEntry() {
        let title = customFileTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = customFileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard FileTypeSettings.validName(title), FileTypeSettings.validExtension(suffix),
              !fileEntries.contains(where: { $0.fileExtension.lowercased() == suffix }) else {
            fileTypeMessage = "名称或扩展名无效，或扩展名已经存在。"
            return
        }
        fileEntries.append(FileTypeEntry(id: UUID().uuidString, title: title,
                                         baseName: "新建\(title)", fileExtension: suffix, enabled: true))
        saveFileEntries()
        customFileTitle = ""
        customFileExtension = ""
        fileTypeMessage = "已添加，Finder 菜单下次打开时生效。"
    }

    private var generalTab: some View {
        tabScrollView {
            settingsSection(title: "启动") {
                Toggle("开机启动", isOn: Binding(
                    get: { launchAtLogin.isOn }, set: { launchAtLogin.setEnabled($0) }))
                    .disabled(!launchAtLogin.isSupported)
                Text(launchAtLogin.detail).font(.caption).foregroundStyle(.secondary)
                if launchAtLogin.state == .requiresApproval {
                    Button("打开系统登录项") { launchAtLogin.openSystemSettings() }
                }
                if let message = launchAtLogin.errorMessage {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
            }
            settingsSection(title: "快捷键") {
                shortcutSettings
            }
            settingsSection(title: "浏览器下载进度", description: "Safari 自动读取本机下载记录；Chrome / Edge 安装配套扩展后，为每个下载建立独立任务项。") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Safari 无需扩展。Chrome / Edge 仅在本机传输文件名和进度，不传输完整路径、网址或文件内容。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(ProgressBrowser.bridgeBrowsers, id: \.rawValue) { browser in
                        HStack {
                            Text(browser.label)
                            Spacer()
                            Text(BrowserProgressIntegration.configured(browser) ? "本机通信已配置" : "尚未配置")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("连接 \(browser.label)") {
                                do {
                                    try BrowserProgressIntegration.register(browser)
                                    browserBridgeMessage = "已配置 \(browser.label)。请在浏览器扩展管理页加载配套扩展；具体步骤见安装说明。"
                                } catch { browserBridgeMessage = error.localizedDescription }
                            }
                            Button("断开连接") {
                                do {
                                    try BrowserProgressIntegration.unregister(browser)
                                    browserBridgeMessage = "已断开 \(browser.label) 的本机通信。扩展残留进度最多 15 秒后消失。"
                                } catch { browserBridgeMessage = error.localizedDescription }
                            }
                            .disabled(!BrowserProgressIntegration.configured(browser))
                        }
                    }
                    HStack {
                        Button("打开扩展文件夹", action: BrowserProgressIntegration.openExtensionFolder)
                        Button("安装说明", action: BrowserProgressIntegration.openInstructions)
                    }
                    if !browserBridgeMessage.isEmpty {
                        Text(browserBridgeMessage).font(.callout).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            settingsSection(title: "收藏栏来源", description: "选择 TaskDock 独立收藏，或与系统 Dock 的固定项目保持同步。") {
                settingsToggle(
                    title: "收藏栏同步系统 Dock",
                    description: "同步系统 Dock 的固定 App、文件夹及当前显示的临时 App；固定项目在任一边调整都会同步。Finder 始终保留。",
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

            settingsSection(title: "收藏 App", description: "收藏固定在任务栏左侧；也可从任务项右键菜单添加。") {
                HStack {
                    Button {
                        chooseFavoriteApplications()
                    } label: {
                        Label("添加 App…", systemImage: "plus")
                    }
                    Spacer()
                }
                Text("运行中的 App 图标下方显示指示点，随系统明暗模式调整颜色，无论是否有窗口。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                if settings.favoriteApps.isEmpty {
                    emptyState("尚未收藏 App")
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(settings.favoriteApps.enumerated()), id: \.element.id) { index, favorite in
                            HStack(spacing: 10) {
                                Image(nsImage: favoriteIcon(for: favorite))
                                    .resizable()
                                    .frame(width: 26, height: 26)
                                Text(favorite.applicationName).lineLimit(1)
                                Spacer()
                                Button("移除") {
                                    settings.removeFavorite(favorite)
                                    onChanged()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(settings.dockFavoritesSyncEnabled
                                    && favorite.bundleIdentifier == "com.apple.finder")
                            }
                            .padding(.vertical, 7)
                            if index < settings.favoriteApps.count - 1 { Divider() }
                        }
                    }
                }
            }

            settingsSection(title: "收藏文件夹", description: "显示在收藏栏分隔线后、废纸篓左侧；点击图标会在 Finder 中打开。") {
                HStack {
                    Button {
                        chooseFavoriteFolders()
                    } label: {
                        Label("添加文件夹…", systemImage: "plus")
                    }
                    Spacer()
                }
                if settings.favoriteFolders.isEmpty {
                    emptyState("尚未收藏文件夹")
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(settings.favoriteFolders.enumerated()), id: \.element.id) { index, folder in
                            HStack(spacing: 10) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
                                    .resizable()
                                    .frame(width: 26, height: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(folder.name).lineLimit(1)
                                    Text(folder.path)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button("移除") {
                                    settings.removeFavoriteFolder(folder)
                                    onChanged()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.vertical, 7)
                            if index < settings.favoriteFolders.count - 1 { Divider() }
                        }
                    }
                }
            }
        }
    }

    private var shortcutSettings: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最小化全部窗口")
                Spacer()
                GlobalShortcutRecorder(
                    keyCode: $minimizeKeyCode,
                    modifiers: $minimizeModifiers,
                    character: $minimizeCharacter,
                    isAvailable: { $0 != layoutSwitchKeyCode || $1 != layoutSwitchModifiers }
                )
                .frame(width: 118, height: 25)
            }
            .onChange(of: minimizeKeyCode) { _ in onChanged() }
            .onChange(of: minimizeModifiers) { _ in onChanged() }
            Text("按下快捷键，可以最小化所有窗口；再按一次，恢复刚才的窗口。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("启用最小化快捷键", isOn: $optionDEnabled)
                .onChange(of: optionDEnabled) { _ in onChanged() }
            Divider()
            HStack {
                Text("切换成系统程序坞")
                Spacer()
                Picker("切换成系统程序坞快捷键", selection: $settings.toggleModifier) {
                    ForEach(TaskbarToggleModifier.allCases) { modifier in
                        Text("双击 \(modifier.label)").tag(modifier)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize(horizontal: true, vertical: false)
                .onChange(of: settings.toggleModifier) { _ in onChanged() }
            }
            Text("双击所选修饰键切换到系统程序坞；再次双击切换回 TaskDock。")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Text("任务栏显示期间：⌥ + J/K/L/;/'/N/M/,/. 可打开前 9 个窗口任务项；⌥ + 1–9 可打开前 9 个收藏 App。")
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

    private var taskbarTab: some View {
        tabScrollView {
            settingsSection(title: "布局") {
                HStack {
                    Label("任务栏两侧留白", systemImage: "arrow.left.and.right")
                    Spacer()
                    Text("\(Int(settings.taskbarSideInset.rounded())) pt")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                ReleaseTunedSlider(value: $settings.taskbarSideInset, in: SettingsStore.taskbarSideInsetRange,
                    defaultValue: ReleaseTunedSlider.preset("taskdock.taskbarLeadingInset", fallback: 88))
                    .accessibilityLabel("任务栏两侧留白")
                    .onChange(of: settings.taskbarSideInset) { _ in onLayoutChanged() }
            }
            settingsSection(title: "快捷键") {
                Toggle("长按 Option 检查窗口重叠", isOn: $taskbarOptionAvoidance)
            }
            modeVisualSettings(for: .taskbar)
        }
    }

    private var minimalTab: some View {
        tabScrollView {
            settingsSection(title: "Dock模式", description: "任务栏居中显示，长度随图标和窗口数量自动调整。") {
                Toggle("使用 Dock模式", isOn: Binding(
                    get: { settings.layoutMode == .minimal },
                    set: { enabled in
                        settings.layoutMode = enabled ? .minimal : .taskbar
                        onLayoutChanged()
                    }
                ))
                Text("单窗口保留程序图标，下方圆点表示已打开；多个窗口展开为任务项。收藏和未收藏的程序混排，拖动图标可调整顺序。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            settingsSection(title: "快捷键") {
                Toggle("长按 Option 检查窗口重叠", isOn: $minimalOptionAvoidance)
            }
            modeVisualSettings(for: .minimal)
            settingsSection(title: "拖动与收藏", description: "沿用 Win10模式的操作方式。") {
                Text("左右拖动图标或任务项调整顺序；将收藏图标拖离任务栏可取消收藏；从 Finder 拖入程序可添加收藏。")
                    .font(.callout)
            }
        }
    }

    private var appearanceTab: some View {
        tabScrollView {
            settingsSection(title: "任务栏外观") {
                ExperimentalTaskbarGlassSettingsView()
                Divider()
                TaskbarBlackBackgroundSettingsView()
            }
            settingsSection(title: "显示模式", description: "Dock模式按内容伸缩；单窗口保留图标并显示运行圆点，多窗口展开为任务项。") {
                Picker("显示模式", selection: $settings.layoutMode) {
                    ForEach(TaskDockLayoutMode.allCases) { mode in Text(mode.label).tag(mode) }
                }
                .onChange(of: settings.layoutMode) { _ in onLayoutChanged() }
            }
            settingsSection(title: "任务栏背景", description: "macOS 26 及以上使用原生液态玻璃，旧系统使用毛玻璃。任务栏与任务项保持固定外观；设置页和气泡跟随系统明暗模式。") {
                HStack {
                    Label("任务栏背景透明度", systemImage: "circle.lefthalf.filled")
                    Spacer()
                    Text("\(Int((settings.taskbarBackgroundTransparency * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ReleaseTunedSlider(value: $settings.taskbarBackgroundTransparency, in: 0...1, defaultValue: ReleaseTunedSlider.preset("taskdock.taskbarBackgroundTransparency", fallback: 0))
                    .accessibilityLabel("任务栏背景透明度")
                    .onChange(of: settings.taskbarBackgroundTransparency) { _ in onVisualChanged() }
                HStack {
                    Text("更实")
                    Spacer()
                    Text("更透明")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if #available(macOS 26, *) {
                    Text("拖动实时预览并自动保存；0% 保留完整液态玻璃，100% 只保留轻度毛玻璃虚化。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("拖动实时预览并自动保存；0% 保留完整系统材质（推荐），100% 隐藏底座。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            settingsSection(title: "任务项外观") {
                Toggle("区分选中与未选中", isOn: $minimalDistinctItems)
                    .onChange(of: minimalDistinctItems) { _ in onVisualChanged() }
                Divider()
                TaskbarItemHazeSettingsView()
                Divider()
                HStack {
                    Text("任务项高亮颜色")
                    Spacer()
                    Picker("任务项高亮颜色", selection: $settings.taskItemHighlightStyle) {
                        ForEach(TaskItemHighlightStyle.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize(horizontal: true, vertical: false)
                    .onChange(of: settings.taskItemHighlightStyle) { _ in onVisualChanged() }
                }
            }
            settingsSection(title: "位置与尺寸", description: "Win10模式和 Dock模式共用高度、文字大小和图标放大倍率。") {
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("大小")
                        ReleaseTunedSlider(value: $settings.taskbarHeight, in: SettingsStore.taskbarHeightRange, defaultValue: ReleaseTunedSlider.preset("taskdock.taskbarHeight", fallback: 50))
                            .accessibilityLabel("任务栏高度")
                            .onChange(of: settings.taskbarHeight) { _ in onLayoutChanged() }
                        HStack { Text("小"); Spacer(); Text("大") }.font(.caption)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("放大")
                        ReleaseTunedSlider(value: $settings.favoriteMagnificationScale, in: 1...2.4, defaultValue: ReleaseTunedSlider.preset("taskdock.favoriteMagnificationScale", fallback: 1.5))
                            .accessibilityLabel("图标放大倍率")
                            .onChange(of: settings.favoriteMagnificationScale) { _ in onLayoutChanged() }
                        HStack { Text("关闭  小"); Spacer(); Text("大") }.font(.caption)
                    }
                }
                HStack {
                    Label("任务项文字大小", systemImage: "textformat.size")
                    Spacer()
                    Text("\(Int(settings.taskbarItemFontSize.rounded())) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Text("字号")
                    Spacer()
                    Picker("任务项文字大小", selection: $settings.taskbarItemFontSize) {
                        ForEach(SettingsStore.taskbarItemFontSizes, id: \.self) { size in
                            Text("\(Int(size))").tag(size)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize(horizontal: true, vertical: false)
                    .onChange(of: settings.taskbarItemFontSize) { _ in onVisualChanged() }
                }
                taskbarMaximumWidthSlider
            }

            settingsSection(title: "图标放大") {
                Toggle("放大时将最近 App 和任务项整体右移", isOn: $magnificationPushesTasks)
            }

            settingsSection(title: "应用程序", description: "选择光标移到「应用程序」图标上时的显示方式。") {
                Picker("悬停显示", selection: $recentAppHoverBehavior) {
                    Text("名称小气泡").tag(RecentAppHoverBehavior.nameBubble.rawValue)
                    Text("程序列表大气泡").tag(RecentAppHoverBehavior.programList.rawValue)
                }
                Text(recentAppHoverBehavior == RecentAppHoverBehavior.programList.rawValue
                    ? "光标移上去即可展开应用程序列表。"
                    : "显示「应用程序」小气泡。点击图标展开列表。")
                    .font(.caption).foregroundStyle(.secondary)
            }

            settingsSection(title: "收藏文件夹", description: "选择左键点击任务栏收藏文件夹时的默认行为（也可对单个文件夹右键单独设置）。") {
                Picker("左键点击", selection: $favoriteFolderClickBehavior) {
                    Text("弹出文件列表大气泡").tag(FavoriteFolderClickBehavior.popoverList.rawValue)
                    Text("直接在访达中打开").tag(FavoriteFolderClickBehavior.openInFinder.rawValue)
                }
                .onChange(of: favoriteFolderClickBehavior) { _ in
                    FavoriteFolderClickBehavior.clearOverrides()
                }
                Text(favoriteFolderClickBehavior == FavoriteFolderClickBehavior.popoverList.rawValue
                    ? "点击文件夹弹出毛玻璃文件列表，支持搜索、切换「最新 / 名称」排序、进入子文件夹与直接拖出文件。"
                    : "左键直接在访达中打开文件夹；仍可通过右键菜单展开文件列表。")
                    .font(.caption).foregroundStyle(.secondary)
            }

        }
    }

    private var blacklistTab: some View {
        tabScrollView {
            settingsSection(
                title: "App 黑名单",
                description: "添加后，该 App 的全部窗口都不会显示在 TaskDock 中。"
            ) {
                Button {
                    chooseBlacklistedApplications()
                } label: {
                    Label("添加 App…", systemImage: "plus")
                }
                if blacklistedApps.isEmpty {
                    emptyState("尚未添加 App")
                } else {
                    VStack(spacing: 0) {
                        ForEach(blacklistedApps, id: \.key) { app in
                            HStack(spacing: 10) {
                                Image(nsImage: app.icon ?? fallbackIcon)
                                    .resizable().frame(width: 26, height: 26)
                                Text(app.name).lineLimit(1)
                                Spacer()
                                Button("移除") {
                                    settings.toggleBlacklist(for: app.key)
                                    onChanged()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(.vertical, 7)
                        }
                    }
                }
            }

            settingsSection(
                title: "窗口类型屏蔽",
                description: "从任务项右键菜单屏蔽的窗口类型会列在这里；可随时恢复显示。"
            ) {
                if settings.blockedWindowRules.isEmpty {
                    emptyState("尚未屏蔽任何窗口类型")
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(settings.blockedWindowRules.enumerated()), id: \.element.id) { index, rule in
                            HStack(spacing: 10) {
                                Image(nsImage: blockedRuleIcon(for: rule))
                                    .resizable()
                                    .frame(width: 24, height: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(rule.applicationName)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Text(rule.windowLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button("恢复显示") {
                                    settings.removeBlockedWindowRule(rule)
                                    onChanged()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityLabel("恢复显示 \(rule.applicationName) 的 \(rule.windowLabel)")
                            }
                            .padding(.vertical, 7)
                            if index < settings.blockedWindowRules.count - 1 { Divider() }
                        }
                    }
                }
            }

        }
    }

    private var aboutTab: some View {
        tabScrollView {
            settingsSection(title: "TaskDock", description: "版本 \(updateChecker.currentVersion)") {
                HStack(spacing: 16) {
                    RightClickEasterEggLogo {
                        rightClickEntryVisible = true
                        developerEntryVisible = true
                        fusionEntryVisible = true
                        fileEntries = FileTypeSettings.load()
                    }
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("TaskDock")
                            .font(.title2.weight(.bold))
                        Text("让窗口切换更顺手")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            purchaseSettings
            settingsSection(title: "联系方式") {
                Link("email：tee@live.cn", destination: URL(string: "mailto:tee@live.cn")!)
            }
            settingsSection(title: "软件更新") {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("检查更新")
                            .font(.system(size: 14, weight: .medium))
                        Text("当前版本 \(updateChecker.currentVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("检查更新") { updateChecker.check() }
                        .disabled(isChecking)
                }
                updateStatusView
            }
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

    private var dockCompanionTab: some View {
        tabScrollView {
            settingsSection(title: "设置入口") {
                Button("隐藏“融合模式”入口") {
                    fusionEntryVisible = false
                    selectedTab = .about
                }
                Text("仅隐藏设置入口，当前显示模式保持不变。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            settingsSection(title: "显示模式", description: "选择 TaskDock 当前使用的模式；窗口显示在各模式中分别设置。") {
                HStack {
                    Text("显示模式")
                    Spacer()
                    Picker("显示模式", selection: $settings.layoutMode) {
                        ForEach(TaskDockLayoutMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.systemImage).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize(horizontal: true, vertical: false)
                    .onChange(of: settings.layoutMode) { _ in onChanged() }
                }
            }
            modeHeader(
                title: "融合模式",
                description: "分别选择 Dock 左右两侧显示的 App，并设置进入融合栏所需的窗口数量。",
                systemImage: SettingsTab.dockCompanion.systemImage,
                mode: .dockCompanion
            )

            modeVisualSettings(for: .dockCompanion)

            settingsSection(title: "左侧 App", description: "所选 App 的窗口显示在原生 Dock 左边。") {
                dockCompanionAppList(side: .left)
            }

            settingsSection(title: "右侧 App", description: "初始为自动显示未放在左侧的 App；更改任一选项后，将按此列表决定是否显示。") {
                dockCompanionAppList(side: .right)
            }

            settingsSection(title: "快捷键", description: "按住 Option 时，融合栏任务项会显示对应按键。") {
                Text("⌥ + D：全局最小化窗口；再按一次恢复这次最小化的窗口。")
                    .font(.caption)
                Text("左侧窗口：⌥ + 1–8；右侧窗口：⌥ + J/K/L/;/'。")
                    .font(.caption)
                Text("按一次切换或恢复窗口；焦点已在该窗口时，再按一次将其最小化。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            settingsSection(title: "窗口与栏位", description: "设置融合栏显示条件和底栏外观。Finder 不受窗口数量门槛限制。") {
                HStack {
                    Text("至少需要的窗口数")
                    Spacer()
                    Picker("至少需要的窗口数", selection: Binding(
                        get: { settings.dockCompanionMinimumWindowCount },
                        set: { settings.dockCompanionMinimumWindowCount = min(max($0, 1), 20) }
                    )) {
                        ForEach(1...20, id: \.self) { count in
                            Text("\(count) 个").tag(count)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize(horizontal: true, vertical: false)
                    .onChange(of: settings.dockCompanionMinimumWindowCount) { _ in onChanged() }
                }
                Divider()
                HStack {
                    Text("App 窗口折叠门槛")
                    Spacer()
                    Picker("App 窗口折叠门槛", selection: Binding(
                        get: { settings.dockCompanionCollapseThreshold },
                        set: { settings.dockCompanionCollapseThreshold = min(max($0, 2), 20) }
                    )) {
                        ForEach(2...20, id: \.self) { count in
                            Text("\(count) 个").tag(count)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize(horizontal: true, vertical: false)
                    .onChange(of: settings.dockCompanionCollapseThreshold) { _ in onChanged() }
                }
                Text("达到门槛后只占一个位置；点击 App 入口可选择具体窗口。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Divider()
                settingsToggle(
                    title: "显示最近使用的窗口",
                    description: "临时补充 5 分钟内使用过、未达显示门槛的最多 2 个窗口；手动隐藏的 App 不会出现。",
                    isOn: $settings.dockCompanionShowsRecentWindows
                )
                    .onChange(of: settings.dockCompanionShowsRecentWindows) { _ in onChanged() }
                settingsToggle(
                    title: "显示功能按钮",
                    description: "在融合栏显示隐藏或恢复全部 App 的按钮。",
                    isOn: $settings.dockCompanionShowsBottomBar
                )
                    .onChange(of: settings.dockCompanionShowsBottomBar) { _ in onChanged() }
            }

            settingsSection(title: "Dock 联动", description: "融合栏跟随 Dock 的基础尺寸，不跟随鼠标悬停时的临时放大。") {
                HStack {
                    Label("当前检测高度", systemImage: "arrow.up.and.down")
                    Spacer()
                    Text("\(Int(settings.dockCompanionHeight.rounded())) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Divider()
                Label("融合栏、任务项、图标和文字会按比例同步缩放", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                Label("Finder 不受窗口数量门槛影响，仍按左右 App 选择显示", systemImage: "finder")
                Label("融合模式不显示收藏栏", systemImage: "star.slash")
            }

            settingsSection(title: "Dock 覆盖实验") {
                settingsToggle(
                    title: "叠加到 Dock 图标区（实验）",
                    description: "Finder 叠在 Dock 左端，其他任务项叠在右端；关闭后恢复原融合布局。",
                    isOn: $settings.dockCompanionOverlayEnabled
                )
                    .onChange(of: settings.dockCompanionOverlayEnabled) { _ in onChanged() }
            }
        }
    }

    @ViewBuilder
    private func dockCompanionAppList(side: DockCompanionAppSide) -> some View {
        HStack {
            Button {
                chooseDockCompanionApplications(for: side)
            } label: {
                Label("添加 App…", systemImage: "plus")
            }
            Spacer()
        }
        if dockCompanionApps.isEmpty {
            emptyState("当前没有可配置的 App")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(dockCompanionApps, id: \.key) { app in
                    settingsToggle(
                        title: app.name,
                        description: side == .left
                            ? "在原生 Dock 左侧显示此 App 的窗口。"
                            : "在原生 Dock 右侧显示此 App 的窗口。",
                        icon: app.icon ?? fallbackIcon,
                        isOn: Binding(
                        get: {
                            switch side {
                            case .left:
                                return settings.dockCompanionLeftAppKeys.contains(app.key)
                            case .right:
                                return settings.dockCompanionSide(
                                    for: app.key,
                                    availableAppKeys: dockCompanionAvailableAppKeys
                                ) == .right
                            case .hidden:
                                return false
                            }
                        },
                        set: { isSelected in
                            switch side {
                            case .left:
                                settings.setDockCompanionLeft(isSelected, appKey: app.key)
                            case .right:
                                settings.setDockCompanionRight(
                                    isSelected,
                                    appKey: app.key,
                                    availableAppKeys: dockCompanionAvailableAppKeys
                                )
                            case .hidden:
                                break
                            }
                            onChanged()
                        }
                        )
                    )
                }
            }
        }
    }

    private var dockCompanionAvailableAppKeys: Set<String> {
        Set(dockCompanionApps.map(\.key))
    }

    private func chooseDockCompanionApplications(for side: DockCompanionAppSide) {
        let panel = NSOpenPanel()
        panel.title = "添加融合模式 App"
        panel.message = "选择要显示在原生 Dock \(side == .left ? "左侧" : "右侧")的 App"
        panel.prompt = "添加"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            let available = dockCompanionAvailableAppKeys
            let addedCount = panel.urls.reduce(0) { count, url in
                count + (settings.addDockCompanionApp(
                    applicationURL: url,
                    side: side,
                    availableAppKeys: available
                ) ? 1 : 0)
            }
            if addedCount > 0 { onChanged() }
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

    private func modeVisualSettings(for mode: TaskDockLayoutMode) -> some View {
        Group {
            settingsSection(title: "窗口显示", description: "仅影响当前模式的窗口清单。") {
                settingsToggle(
                    title: "显示隐藏 App 的窗口",
                    description: "将被 macOS 隐藏的 App 窗口也列入当前模式。",
                    isOn: Binding(
                        get: { settings.showsHiddenApps(in: mode) },
                        set: { settings.setShowsHiddenApps($0, in: mode); onChanged() }
                    )
                )
                settingsToggle(
                    title: "Finder 标签按窗口显示",
                    description: "开启后每个 Finder 标签单独显示；关闭时按原生窗口显示。",
                    isOn: Binding(
                        get: { settings.showsFinderTabsAsWindows(in: mode) },
                        set: { settings.setShowsFinderTabsAsWindows($0, in: mode); onChanged() }
                    )
                )
            }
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

    private func modeHeader(
        title: String,
        description: String,
        systemImage: String,
        mode: TaskDockLayoutMode
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 24, weight: .medium))
                .frame(width: 34, height: 34)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(.title3.weight(.semibold))
                    if mode != .taskbar {
                        Text("实验功能")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.orange.opacity(0.12), in: Capsule())
                    }
                }
                Text(description)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if settings.layoutMode != mode {
                Button("切换到此模式") {
                    settings.layoutMode = mode
                    onChanged()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Label("正在使用", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func emptyState(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
    }

    private func applicationFallback(for key: String) -> (key: String, name: String, icon: NSImage?) {
        if key.hasPrefix("name:") {
            return (key, String(key.dropFirst("name:".count)), nil)
        }
        let workspace = NSWorkspace.shared
        guard let applicationURL = workspace.urlForApplication(withBundleIdentifier: key) else {
            return (key, key, nil)
        }
        let bundle = Bundle(url: applicationURL)
        let displayName = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        let bundleName = bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
        let name = displayName ?? bundleName ?? applicationURL.deletingPathExtension().lastPathComponent
        return (key, name, workspace.icon(forFile: applicationURL.path))
    }

    private func blockedRuleIcon(for rule: BlockedWindowRule) -> NSImage {
        applicationFallback(for: rule.appKey).icon ?? fallbackIcon
    }

    private func chooseBlacklistedApplications() {
        let panel = NSOpenPanel()
        panel.title = "添加黑名单 App"
        panel.prompt = "添加"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            for url in panel.urls {
                guard let key = Bundle(url: url)?.bundleIdentifier,
                      !settings.blacklistedAppKeys.contains(key) else { continue }
                settings.toggleBlacklist(for: key)
            }
            onChanged()
        }
    }

    private func favoriteIcon(for favorite: FavoriteApp) -> NSImage {
        let workspace = NSWorkspace.shared
        if let bundleIdentifier = favorite.bundleIdentifier,
           let applicationURL = workspace.urlForApplication(withBundleIdentifier: bundleIdentifier) {
            return workspace.icon(forFile: applicationURL.path)
        }
        if let bundlePath = favorite.bundlePath {
            return workspace.icon(forFile: bundlePath)
        }
        return fallbackIcon
    }

    private func chooseFavoriteApplications() {
        let panel = NSOpenPanel()
        panel.title = "添加收藏 App"
        panel.message = "选择要固定到任务栏左侧的 App"
        panel.prompt = "添加"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            let addedCount = panel.urls.reduce(0) { count, url in
                count + (settings.addFavorite(applicationURL: url) ? 1 : 0)
            }
            if addedCount > 0 { onChanged() }
        }
    }

    private func chooseFavoriteFolders() {
        let panel = NSOpenPanel()
        panel.title = "添加收藏文件夹"
        panel.message = "选择要显示在任务栏最右侧的文件夹"
        panel.prompt = "添加"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.begin { response in
            guard response == .OK else { return }
            let addedCount = panel.urls.reduce(0) { count, url in
                count + (settings.addFavoriteFolder(url) ? 1 : 0)
            }
            if addedCount > 0 { onChanged() }
        }
    }

    private var fallbackIcon: NSImage {
        NSImage(named: NSImage.applicationIconName) ?? NSImage(size: NSSize(width: 24, height: 24))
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
