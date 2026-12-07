import SwiftUI

/// Runtime-only contrast override; never persisted to user appearance defaults.
final class TaskbarOverlapAppearance: ObservableObject {
    static let shared = TaskbarOverlapAppearance()
    @Published private(set) var usesTemporaryItemBackground = false
    private var delayGate = TaskbarOverlapDelayGate()
    func update(overlaps: Bool, delay: TimeInterval) {
        let value = delayGate.shouldDarken(overlaps: overlaps, delay: delay,
            now: ProcessInfo.processInfo.systemUptime)
        guard value != usesTemporaryItemBackground else { return }
        usesTemporaryItemBackground = value
    }
}

enum StandardLayoutAvoidanceSettings {
    static let enabledKey = "taskdock.standardLayoutAvoidanceV1"
    static let overflowLimitKey = "taskdock.windowAvoidanceBottomOverflowLimitV1"
    static var bottomOverflowLimit: Double {
        let value = UserDefaults.standard.object(forKey: overflowLimitKey) as? Double ?? 48
        return value.isFinite ? min(500, max(0, value)) : 48
    }
    static let allOverlapsKey = "taskdock.allOverlappingWindowsAvoidanceV1"
    static var avoidsAllOverlaps: Bool { true }
    static let animatedKey = "taskdock.standardLayoutAnimatedV1"
    static var isAnimated: Bool { UserDefaults.standard.bool(forKey: animatedKey) }
    static let delayKey = "taskdock.standardLayoutSettleDelayV1"
    static let itemDarkeningDelayKey = "taskdock.taskItemOverlapDarkeningDelayV1"
    static var itemDarkeningDelay: TimeInterval {
        let value = UserDefaults.standard.object(forKey: itemDarkeningDelayKey) as? Double ?? 0
        return value.isFinite ? min(max(value, 0), 2) : 0
    }
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var settleDelay: TimeInterval {
        let value = UserDefaults.standard.object(forKey: delayKey) as? Double ?? 0.35
        return value.isFinite ? min(max(value, 0.2), 1.5) : 0.35
    }
}

struct StandardLayoutAvoidanceSettingsView: View {
    @AppStorage(StandardLayoutAvoidanceSettings.enabledKey) private var enabled = true
    @AppStorage(StandardLayoutAvoidanceSettings.delayKey) private var delay = 0.35
    @AppStorage(StandardLayoutAvoidanceSettings.itemDarkeningDelayKey) private var itemDarkeningDelay = 0.0
    @AppStorage(StandardLayoutAvoidanceSettings.overflowLimitKey) private var overflowLimit = 48.0
    @AppStorage(StandardLayoutAvoidanceSettings.animatedKey) private var animated = false
    @AppStorage(WindowAvoidanceAnimationSettings.animationDurationKey) private var duration = WindowAvoidanceAnimationSettings.defaultAnimationDuration
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("总开关与收边动画开关已移至「通用 → 窗口避让」，此处仅保留细调参数。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("任务项加深延迟")
                ReleaseTunedSlider(value: $itemDarkeningDelay, in: 0...2, defaultValue: 0)
                    .accessibilityLabel("任务项加深触发延迟")
                Text(String(format: "%.2f 秒", itemDarkeningDelay))
                    .monospacedDigit().frame(width: 72, alignment: .trailing)
            }
            HStack {
                Text("底边出屏阈值")
                ReleaseTunedSlider(value: $overflowLimit, in: 0...500, defaultValue: 48)
                    .accessibilityLabel("窗口底边出屏阈值")
                Text("\(Int(overflowLimit.rounded())) pt").monospacedDigit().frame(width: 60, alignment: .trailing)
            }.disabled(!enabled)
            if animated {
                HStack {
                    Text("动画时长")
                    ReleaseTunedSlider(value: $duration, in: 0.08...0.6, defaultValue: WindowAvoidanceAnimationSettings.defaultAnimationDuration)
                        .accessibilityLabel("窗口收边动画时长")
                    Text(String(format: "%.2f 秒", duration)).monospacedDigit()
                }.disabled(!enabled)
            }
            HStack {
                Text("布局稳定等待")
                ReleaseTunedSlider(value: $delay, in: 0.2...1.5, defaultValue: 0.35)
                    .accessibilityLabel("标准布局稳定等待")
                    .disabled(!enabled)
                Text(String(format: "%.2f 秒", delay)).monospacedDigit()
            }
        }
    }
}
