import Foundation

@main struct SettingsEntryResetSelfTest {
    static func main() {
        let name = "TaskDockEntryResetTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer {
            defaults.removePersistentDomain(forName: name)
        }
        defaults.set(62.0, forKey: "taskdock.taskbarHeight")
        defaults.set("my-favorites", forKey: "taskdock.favoriteApps")
        for build in ["185", "186"] {
            defaults.set(true, forKey: "developerDebugSettingsVisibleV1")
            EasterEggSettingsEntryReset.applyIfNeeded(build: build, to: defaults)
            precondition(!defaults.bool(forKey: "developerDebugSettingsVisibleV1"))
            precondition(defaults.double(forKey: "taskdock.taskbarHeight") == 62)
            precondition(defaults.string(forKey: "taskdock.favoriteApps") == "my-favorites")
            defaults.set(true, forKey: "developerDebugSettingsVisibleV1")
            EasterEggSettingsEntryReset.applyIfNeeded(build: build, to: defaults)
            precondition(defaults.bool(forKey: "developerDebugSettingsVisibleV1"))
        }
        print("SETTINGS_ENTRY_RESET_OK new-build-only feature-and-user-values-preserved")
    }
}
