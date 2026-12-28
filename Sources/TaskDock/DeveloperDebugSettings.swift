import SwiftUI

enum DeveloperDebugSettings {
    static let entryVisibleKey = "developerDebugSettingsVisibleV1"
    static let bubbleTransparencyKey = "floatingBubbleBackgroundTransparencyV1"
    static let largeBubbleGlassStrengthKey = "largeBubbleGlassStrengthV1"
    static let smallBubbleFontSizeKey = "smallBubbleFontSizeV1"
    static let smallBubbleIconGapKey = "smallBubbleIconGapV1"
    static let virtualIconEnabledKey = "virtualIconEnabledV1"
    static let virtualIconExitWidthKey = "virtualIconExitWidthV1"
    static let virtualIconExitFalloffKey = "virtualIconExitFalloffV1"
    static let virtualIconEnterWidthKey = "virtualIconEnterWidthV1"
    static let virtualIconEnterFalloffKey = "virtualIconEnterFalloffV1"
    static let focusIndicatorEffectKey = "focusIndicatorEffectV1"
    static let collapseMillisecondsKey = "taskdock.capsuleToIconMilliseconds"
    static let defaultCollapseMilliseconds = 280.0
    static let iconScaleMillisecondsKey = "taskdock.iconScaleMilliseconds"
    static let defaultIconScaleMilliseconds = 140.0
    static let collapseRange = 80.0...1000.0
    static let capsuleToIconAnimationKey = "taskdock.capsuleToIconAnimation"
    static let taskCapsuleHeightKey = "taskdock.taskCapsuleHeightPercent"
    static let defaultTaskCapsuleHeightPercent = 82.0
    static let taskCapsuleHeightRange = 80.0...110.0
    static let minimalTaskCapsuleEnabledKey = "minimalTaskCapsuleEnabledV1"
}

enum FocusIndicatorEffect: String, CaseIterable, Identifiable {
    case plain
    case dropShadow
    case ambientGlow
    case liquidGlass
    case softGradient
    case mutedBlue

    var id: String { rawValue }

    static let didChangeNotification = Notification.Name("TaskDockFocusIndicatorEffectDidChange")

    static var current: FocusIndicatorEffect {
        let raw = UserDefaults.standard.string(forKey: DeveloperDebugSettings.focusIndicatorEffectKey) ?? ""
        return FocusIndicatorEffect(rawValue: raw) ?? .mutedBlue
    }

    var title: String {
        switch self {
        case .plain: return "默认纯色（无特效）"
        case .dropShadow: return "方案 1：极细暗底投影"
        case .ambientGlow: return "方案 2：柔光指示灯"
        case .liquidGlass: return "方案 3：液态玻璃高光胶囊"
        case .softGradient: return "方案 4：竖向柔渐变胶囊"
        case .mutedBlue: return "方案 5：低饱和沉稳蓝"
        }
    }

    var summary: String {
        switch self {
        case .plain: return "原生系统强调色（仅极轻微柔化），无投影与高光。"
        case .dropShadow: return "系统强调蓝 + 极轻暗色投影，蓝色或亮色壁纸下轮廓依然利落。"
        case .ambientGlow: return "系统强调蓝 + 同色系极柔外发光，深色玻璃上通透有焦点感。"
        case .liquidGlass: return "蓝条内带 0.55 pt 柔白高光边 + 轻暗投影，与玻璃底栏材质呼应。"
        case .softGradient: return "上亮天蓝 → 下沉稳蓝的柔和渐变 + 轻暗投影，原生立体体积感。"
        case .mutedBlue: return "保持系统强调色相，单独降低 HSB 饱和度（不泛白），沉稳耐看不刺眼。"
        }
    }
}

struct FocusIndicatorEffectDebugSettingsView: View {
    @AppStorage(DeveloperDebugSettings.focusIndicatorEffectKey)
    private var effectRaw = FocusIndicatorEffect.mutedBlue.rawValue

    private var selected: Binding<FocusIndicatorEffect> {
        Binding(
            get: { FocusIndicatorEffect(rawValue: effectRaw) ?? .mutedBlue },
            set: { next in
                effectRaw = next.rawValue
                NotificationCenter.default.post(name: FocusIndicatorEffect.didChangeNotification, object: nil)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("实时切换 Dock 模式与 Win10 模式中图标底部「焦点蓝条」的质感特效，点击即刻生效。")
                .font(.caption).foregroundStyle(.secondary)
            Picker("焦点蓝条特效", selection: selected) {
                ForEach(FocusIndicatorEffect.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Text(selected.wrappedValue.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
    }
}

struct VirtualIconDebugSettingsView: View {
    @AppStorage(DeveloperDebugSettings.virtualIconEnabledKey) private var enabled = true
    @AppStorage(DeveloperDebugSettings.virtualIconExitWidthKey) private var exitWidth = 40.0
    @AppStorage(DeveloperDebugSettings.virtualIconExitFalloffKey) private var exitFalloff = 2.0
    @AppStorage(DeveloperDebugSettings.virtualIconEnterWidthKey) private var enterWidth = 0.0
    @AppStorage(DeveloperDebugSettings.virtualIconEnterFalloffKey) private var enterFalloff = 2.0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("分别控制「图标 → 任务项」和「任务项 → 图标」两个方向的虚拟过渡宽度和衰减倍率（宽度为 0 pt 表示该方向不触发）。修改后即时生效并自动保存。")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("启用边缘虚拟过渡", isOn: $enabled)
            Divider()
            Text("图标 → 任务项（从图标滑入任务项）").font(.subheadline.bold())
            HStack(spacing: 8) {
                Text("过渡宽度").frame(width: 72, alignment: .leading)
                Slider(value: $exitWidth, in: 0...120, step: 1)
                    .accessibilityLabel("图标到任务项过渡宽度")
                Text("\(Int(exitWidth.rounded())) pt")
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            .disabled(!enabled)
            HStack(spacing: 8) {
                Text("衰减倍率").frame(width: 72, alignment: .leading)
                Slider(value: $exitFalloff, in: 0.5...4.0, step: 0.1)
                    .accessibilityLabel("图标到任务项衰减倍率")
                Text(String(format: "%.1f×", exitFalloff))
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            .disabled(!enabled || exitWidth < 0.5)
            Divider()
            Text("任务项 → 图标（从任务项滑向图标）").font(.subheadline.bold())
            HStack(spacing: 8) {
                Text("过渡宽度").frame(width: 72, alignment: .leading)
                Slider(value: $enterWidth, in: 0...120, step: 1)
                    .accessibilityLabel("任务项到图标过渡宽度")
                Text("\(Int(enterWidth.rounded())) pt")
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            .disabled(!enabled)
            HStack(spacing: 8) {
                Text("衰减倍率").frame(width: 72, alignment: .leading)
                Slider(value: $enterFalloff, in: 0.5...4.0, step: 0.1)
                    .accessibilityLabel("任务项到图标衰减倍率")
                Text(String(format: "%.1f×", enterFalloff))
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            .disabled(!enabled || enterWidth < 0.5)
            Button("恢复虚拟过渡默认值") {
                enabled = true
                exitWidth = 40.0
                exitFalloff = 2.0
                enterWidth = 0.0
                enterFalloff = 2.0
            }
        }
    }
}

struct IconSpacingDebugSettingsView: View {
    @AppStorage(FavoriteMagnificationLayout.iconGapKey) private var iconGap = Double(FavoriteMagnificationLayout.defaultIconGap)
    var onLayoutChanged: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("调整任务栏静止状态下相邻图标之间的净间距（默认 1.0 pt，对齐 macOS 原生 Dock），同时作用于 Win10 模式与 Dock 模式，修改后即时生效并自动保存。")
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text("图标间距").frame(width: 72, alignment: .leading)
                Slider(value: $iconGap, in: 0...16, step: 0.5)
                    .accessibilityLabel("图标间距")
                Text(String(format: "%.1f pt", iconGap))
                    .monospacedDigit().frame(width: 48, alignment: .trailing)
            }
            .onChange(of: iconGap) { _ in onLayoutChanged() }
            Button("恢复默认间距") {
                iconGap = Double(FavoriteMagnificationLayout.defaultIconGap)
            }
        }
    }
}

enum TaskbarItemHazeSettings {
    static let strengthKey = "taskbarItemHazeStrengthV1"
}

enum TaskbarBlackBackgroundSettings {
    static let transparencyKey = "taskbarBlackBackgroundTransparencyV1"
}

struct TaskbarBlackBackgroundSettingsView: View {
    @AppStorage(TaskbarBlackBackgroundSettings.transparencyKey) private var transparency = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("黑色底色透明度")
                ReleaseTunedSlider(value: $transparency, in: 0...1, defaultValue: ReleaseTunedSlider.preset(TaskbarBlackBackgroundSettings.transparencyKey, fallback: 1))
                    .accessibilityLabel("任务栏黑色底色透明度")
                Text("\(Int((transparency * 100).rounded()))%")
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            Text("在整条任务栏玻璃上叠加黑色。0% 为纯黑，100% 不显示黑色；只影响底色，自动保存并即时生效。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct TaskbarItemHazeSettingsView: View {
    @AppStorage(TaskbarItemHazeSettings.strengthKey) private var strength = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("胶囊底色强度")
                ReleaseTunedSlider(value: $strength, in: 0...1, defaultValue: ReleaseTunedSlider.preset(TaskbarItemHazeSettings.strengthKey, fallback: 1))
                    .accessibilityLabel("任务项胶囊底色强度")
                Text("\(Int((strength * 100).rounded()))%")
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            Text("调整普通状态下激活项和悬停项的底色。0% 为无底色，100% 为完整效果。窗口超过出屏阈值时，会暂时使用独立的增强底色，此滑杆不影响该状态。设置自动保存。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct DeveloperDebugSettingsView: View {
    @AppStorage(DeveloperDebugSettings.bubbleTransparencyKey) private var transparency = 0.0
    @AppStorage(DeveloperDebugSettings.largeBubbleGlassStrengthKey) private var largeBubbleGlassStrength = 1.0
    @AppStorage(DeveloperDebugSettings.smallBubbleFontSizeKey) private var smallBubbleFontSize = 12.0
    @AppStorage(DeveloperDebugSettings.smallBubbleIconGapKey) private var smallBubbleIconGap = 3.0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("大气泡用于菜单和列表；小气泡用于收藏栏 App 名称和移除收藏提醒。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Text("背景透明度")
                ReleaseTunedSlider(value: $transparency, in: 0...0.9, defaultValue: ReleaseTunedSlider.preset(DeveloperDebugSettings.bubbleTransparencyKey, fallback: 0))
                    .accessibilityLabel("浮动气泡窗口背景透明度")
                Text("\(Int((transparency * 100).rounded()))%")
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            Text("背景始终保留毛玻璃模糊；滑杆只调整上层底色浓淡。0% 底色最实，90% 底色最淡；设置自动保存。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("大气泡毛玻璃强度")
                ReleaseTunedSlider(value: $largeBubbleGlassStrength, in: 0...1, defaultValue: 1)
                    .accessibilityLabel("大气泡毛玻璃强度")
                Text("\(Int((largeBubbleGlassStrength * 100).rounded()))%")
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            }
            Text("调整系统毛玻璃材质的呈现强弱；最低档仍保留模糊，100% 为完整效果。只影响大气泡，自动保存并即时生效。")
                .font(.caption).foregroundStyle(.secondary)
            Text("实时预览").font(.subheadline.bold())
            ZStack {
                LinearGradient(colors: [.blue.opacity(0.4), .orange.opacity(0.3)], startPoint: .leading, endPoint: .trailing)
                FloatingBubbleSurface(arrowX: 30) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("浮动气泡窗口").font(.headline)
                        Label("背景变化，内容保持清楚", systemImage: "checkmark.circle.fill")
                    }.padding(16).frame(width: 300, alignment: .leading)
                }.padding(24)
            }.frame(height: 160).clipShape(RoundedRectangle(cornerRadius: 12))
            Button("恢复大气泡默认效果") {
                transparency = ReleaseTunedSlider.preset(DeveloperDebugSettings.bubbleTransparencyKey, fallback: 0)
                largeBubbleGlassStrength = 1
            }
            Divider()
            Text("小气泡").font(.headline)
            HStack {
                Text("字号").frame(width: 110, alignment: .leading)
                ReleaseTunedSlider(value: $smallBubbleFontSize, in: 9...20, defaultValue: ReleaseTunedSlider.preset(DeveloperDebugSettings.smallBubbleFontSizeKey, fallback: 12))
                    .accessibilityLabel("小气泡字号")
                numberInput("小气泡字号数值", value: $smallBubbleFontSize, range: 9...20)
            }
            HStack {
                Text("距图标的距离").frame(width: 110, alignment: .leading)
                ReleaseTunedSlider(value: $smallBubbleIconGap, in: 0...30, defaultValue: ReleaseTunedSlider.preset(DeveloperDebugSettings.smallBubbleIconGapKey, fallback: 3))
                    .accessibilityLabel("小气泡距图标的距离")
                numberInput("小气泡距离数值", value: $smallBubbleIconGap, range: 0...30)
            }
            Text("距离从尖尖底部量到图标顶部。两项设置同时用于名称和移除提醒，即时生效并自动保存。")
                .font(.caption).foregroundStyle(.secondary)
            VStack(spacing: smallBubbleIconGap) {
                FloatingBubbleSurface(arrowX: 60, isSmall: true) {
                    Text("App 名称")
                        .font(.system(size: smallBubbleFontSize, weight: .regular))
                        .frame(width: 120, height: smallBubbleFontSize + SmallBubbleMetrics.textVerticalPadding)
                }
                Image(systemName: "app.fill").font(.system(size: 36)).foregroundStyle(.blue)
            }.frame(maxWidth: .infinity).frame(height: 130)
            Button("恢复小气泡默认值") {
                smallBubbleFontSize = ReleaseTunedSlider.preset(DeveloperDebugSettings.smallBubbleFontSizeKey, fallback: 12)
                smallBubbleIconGap = ReleaseTunedSlider.preset(DeveloperDebugSettings.smallBubbleIconGapKey, fallback: 3)
            }
        }
    }

    private func numberInput(_ label: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 4) {
            TextField(label, value: Binding(
                get: { value.wrappedValue },
                set: { if $0.isFinite { value.wrappedValue = min(range.upperBound, max(range.lowerBound, $0.rounded())) } }
            ), formatter: Self.integerFormatter)
                .textFieldStyle(.roundedBorder).frame(width: 48)
                .accessibilityLabel(label)
            Text("pt").foregroundStyle(.secondary)
        }
    }

    private static let integerFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.allowsFloats = false
        formatter.usesGroupingSeparator = false
        return formatter
    }()
}

struct ExperimentalTaskbarGlassSettingsView: View {
    @AppStorage(TaskbarExperimentalGlass.clarityKey) private var clarity = 1.0
    private var sliderValue: Binding<Double> {
        Binding(get: { TaskbarExperimentalGlass.normalizedClarity(clarity) },
                set: { clarity = TaskbarExperimentalGlass.normalizedClarity($0) })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("玻璃通透度")
                Spacer()
                Text(TaskbarExperimentalGlass.isSupported
                     ? "\(Int((sliderValue.wrappedValue * 100).rounded()))%"
                     : "系统暂不支持")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ReleaseTunedSlider(
                value: sliderValue,
                in: 0...1,
                defaultValue: ReleaseTunedSlider.preset(TaskbarExperimentalGlass.clarityKey, fallback: 1)
            )
            .accessibilityLabel("任务栏玻璃通透度")
            .disabled(!TaskbarExperimentalGlass.isSupported)
            HStack {
                Text("磨砂")
                Spacer()
                Text("通透")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
