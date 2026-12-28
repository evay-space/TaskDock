import AppKit
import ApplicationServices
import Carbon
import os.log

final class AXWindowService {
    init() {
        // Bound this client's AX calls: a stalled third-party app must not freeze TaskDock.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
    }

    private struct ReservedWindowFrame {
        let window: AXUIElement
        let original: CGRect
        var applied: CGRect
    }

    private struct ScreenWindow {
        let pid: pid_t
        let frame: CGRect
        let title: String
    }

    private let logger = Logger(subsystem: "com.taskdock.app", category: "accessibility")
    private var windowOrder: [String: Int] = [:]
    private var nextWindowOrder = 0
    private let notesTitleReader = NotesWindowTitleReader()
    private let uuRemoteTitleReader = UURemoteWindowTitleReader()
    private var knownFinderDocumentWindows: [AXUIElement] = []
    private var hasEnumeratedFinderWindows = false
    private var windowEvidence: [String: MinimizedWindowEvidence] = [:]

    private func evidenceKey(_ window: AXUIElement) -> String? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(window, &pid) == .success else { return nil }
        return "\(pid)-\(CFHash(window))"
    }

    func observeWindowLifecycle(_ element: AXUIElement, notification: String) {
        guard let key = evidenceKey(element) else { return }
        var evidence = windowEvidence[key] ?? MinimizedWindowEvidence()
        switch notification {
        case kAXWindowMiniaturizedNotification: evidence.observeMiniaturized()
        case kAXWindowDeminiaturizedNotification: evidence.observeRestored()
        case kAXUIElementDestroyedNotification: evidence.observeDestroyed()
        default: return
        }
        windowEvidence[key] = evidence
    }

    private func hasMinimizedEvidence(_ window: AXUIElement) -> Bool {
        guard let key = evidenceKey(window) else { return false }
        var evidence = windowEvidence[key] ?? MinimizedWindowEvidence()
        let value = copyAttribute(window, kAXMinimizedAttribute) as? Bool
        let result = evidence.resolve(liveValue: value,
            isLiveWindow: (copyAttribute(window, kAXRoleAttribute) as? String) == kAXWindowRole)
        windowEvidence[key] = evidence
        return result
    }
    private var activeStandardRetractions: [String: UUID] = [:]
    private var standardLayoutPolicy = StandardLayoutAdjustmentPolicy()
    private var standardAdjustedFrames: [String: ReservedWindowFrame] = [:]
    var isAnimatingWindowAvoidance: Bool { !activeStandardRetractions.isEmpty }
    private var reservedWindowFrames: [String: ReservedWindowFrame] = [:]
    private var activeWindowLifts: [String: UUID] = [:]
    private var liftSuppressedFrames: [String: CGRect] = [:]
    private var activationRequestID = UUID()
    private var recentActivation: (windowID: String, date: Date)?
    private let ignoredWindowTitles: [String: Set<String>] = [
        "com.openai.codex": ["computer use", "computer use controls"]
    ]

    private var settingsCache: [String: (title: String, result: Bool, checked: TimeInterval)] = [:]

    private func settingsWindow(_ window: AXUIElement, key: String, title: String, app: String, bundle: String?) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = settingsCache[key], cached.title == title, now - cached.checked < 5 {
            return cached.result
        }
        // Read metadata once per window, never the contents of a document or web page.
        let identifier = copyAttribute(window, kAXIdentifierAttribute) as? String ?? ""
        let document = copyAttribute(window, kAXDocumentAttribute) as? String ?? ""
        var result = WindowDisplayTitle.isSettings(title, app: app, bundle: bundle,
            identifier: identifier, document: document)
        if !result, WindowDisplayTitle.isPaneTitle(title),
           let children = copyAttribute(window, kAXChildrenAttribute) as? [AXUIElement] {
            for child in children.prefix(12) {
                guard copyAttribute(child, kAXRoleAttribute) as? String == kAXToolbarRole else { continue }
                let toolbarID = copyAttribute(child, kAXIdentifierAttribute) as? String ?? ""
                let buttons = copyAttribute(child, kAXChildrenAttribute) as? [AXUIElement] ?? []
                let labels = buttons.prefix(14).compactMap {
                    (copyAttribute($0, kAXTitleAttribute) as? String)
                        ?? (copyAttribute($0, kAXDescriptionAttribute) as? String)
                }
                result = WindowDisplayTitle.isSettings(title, app: app, bundle: bundle,
                    identifier: toolbarID, document: document, toolbarLabels: labels)
                break
            }
        }
        settingsCache[key] = (title, result, now)
        return result
    }

    func enumerateWindows(
        excludingPID: pid_t,
        showHiddenApps: Bool,
        taskbarHiddenPIDs: Set<pid_t> = [],
        blacklistedAppKeys: Set<String>,
        blockedWindowRules: [BlockedWindowRule],
        finderTabsAsWindows: Bool = false
    ) -> [WindowModel] {
        guard AXIsProcessTrusted() else { return [] }
        var result: [WindowModel] = []
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        let allApps = NSWorkspace.shared.runningApplications
        let hasWeApp = allApps.contains { $0.bundleIdentifier == "com.tencent.flue.WeApp" }
        let runningApps = allApps
            .filter {
                $0.processIdentifier != excludingPID &&
                !WindowFilterRules.shouldIgnoreApplication(bundleIdentifier: $0.bundleIdentifier) &&
                ($0.activationPolicy == .regular || Self.isEligibleAccessoryApplication($0)) &&
                (showHiddenApps || !$0.isHidden || taskbarHiddenPIDs.contains($0.processIdentifier))
            }
            .sorted {
                ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast)
            }
        let runningPIDs = Set(NSWorkspace.shared.runningApplications.map(\.processIdentifier))
        windowEvidence = windowEvidence.filter { key, _ in
            key.split(separator: "-").first.flatMap { Int32($0) }.map { runningPIDs.contains($0) } ?? false
        }
        let topmostWindow = frontmostPID.flatMap { topmostScreenWindow(for: $0) }

        var cachedHiddenWindowPIDs: Set<pid_t>?
        func hiddenPIDsWithRealCGWindows() -> Set<pid_t> {
            if let cachedHiddenWindowPIDs { return cachedHiddenWindowPIDs }
            let mainScreenHeight = NSScreen.screens.first?.frame.height ?? 1440
            let list = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
            var pids = Set<pid_t>()
            for info in list {
                guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                      let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                      layer == 0,
                      let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                      alpha > 0.01,
                      let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                      let rect = CGRect(dictionaryRepresentation: boundsDict),
                      rect.width >= 120, rect.height >= 80 else { continue }
                let isAppKitDefaultBackingWindow = abs(rect.minX) < 1
                    && abs(rect.width - 500) < 1
                    && abs(rect.height - 500) < 1
                    && abs(rect.minY - (mainScreenHeight - 500)) < 2
                if isAppKitDefaultBackingWindow { continue }
                pids.insert(ownerPID)
            }
            cachedHiddenWindowPIDs = pids
            return pids
        }

        for app in runningApps {
            let pid = app.processIdentifier
            let applicationName = app.localizedName ?? "Unknown App"
            let appKey = app.bundleIdentifier.map { $0 } ?? "name:\(applicationName)"
            if blacklistedAppKeys.contains(appKey) { continue }
            let axApp = AXUIElementCreateApplication(pid)
            let values = (copyAttribute(axApp, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            let focusedWindow = copyAttribute(axApp, kAXFocusedWindowAttribute)
            let mainWindow = copyAttribute(axApp, kAXMainWindowAttribute)
            let finderInventory = app.bundleIdentifier == "com.apple.finder" ? finderWindowInventory(values) : nil
            let windowCandidates = finderInventory?.windows ?? values
            let displayableWindows = windowCandidates.filter {
                shouldIncludeWindow(
                    $0,
                    bundleIdentifier: app.bundleIdentifier,
                    appKey: appKey,
                    isAppHidden: app.isHidden,
                    blockedWindowRules: blockedWindowRules
                )
            }
            if displayableWindows.isEmpty {
                if showHiddenApps,
                   app.bundleIdentifier != "com.tencent.flue.WeApp",
                   app.isHidden,
                   app.bundleIdentifier != "com.apple.finder",
                   hiddenPIDsWithRealCGWindows().contains(pid) {
                    let runtimeKey = "\(pid)-hidden-app"
                    let stableOrder: Int
                    if let existingOrder = windowOrder[runtimeKey] {
                        stableOrder = existingOrder
                    } else {
                        stableOrder = nextWindowOrder
                        nextWindowOrder += 1
                        windowOrder[runtimeKey] = stableOrder
                    }
                    let hiddenPlaceholder = WindowModel(
                        id: runtimeKey,
                        nativeWindowID: runtimeKey,
                        pid: pid,
                        bundleIdentifier: app.bundleIdentifier,
                        applicationName: applicationName,
                        applicationIcon: app.icon,
                        rawTitle: applicationName,
                        title: applicationName,
                        accessibilityRole: kAXWindowRole,
                        accessibilitySubrole: kAXStandardWindowSubrole,
                        isMinimized: taskbarHiddenPIDs.contains(pid),
                        isFocused: false,
                        isMain: true,
                        axWindow: axApp,
                        finderTab: nil,
                        isTrashWindow: false
                    )
                    result.append(hiddenPlaceholder)
                    _ = stableOrder
                }
                continue
            }
            if app.bundleIdentifier == "com.apple.finder", !knownFinderDocumentWindows.isEmpty {
                hasEnumeratedFinderWindows = true
            }
            let topmostAXWindow: AXUIElement? = topmostWindow.flatMap { screenWindow in
                guard screenWindow.pid == pid else { return nil }
                return matchingWindow(for: screenWindow, among: displayableWindows)
            }

            var appWindows: [(order: Int, tabIndex: Int, model: WindowModel)] = []
            for axWindow in displayableWindows {
                let title = (copyAttribute(axWindow, kAXTitleAttribute) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let selectedNoteTitle = app.bundleIdentifier == "com.apple.Notes"
                    ? notesTitleReader.title(in: axWindow) : nil
                let uuRemoteSession = app.bundleIdentifier == UURemoteWindowPolicy.bundleIdentifier
                    ? uuRemoteTitleReader.session(in: axWindow) : nil
                let uuRemoteDeviceName = uuRemoteSession.map { session in
                    session.name ?? UURemoteWindowPolicy.deviceName(from: title) ?? "远程会话"
                }
                let role = copyAttribute(axWindow, kAXRoleAttribute) as? String ?? ""
                let subrole = copyAttribute(axWindow, kAXSubroleAttribute) as? String

                let main = (copyAttribute(axWindow, kAXMainAttribute) as? Bool) ?? false
                let minimized = hasMinimizedEvidence(axWindow)
                let matchesFocusedWindow = focusedWindow.map { CFEqual($0, axWindow) } ?? false
                let matchesMainWindow = mainWindow.map { CFEqual($0, axWindow) } ?? false
                let matchesTopmostWindow = topmostAXWindow.map { CFEqual($0, axWindow) } ?? false
                let matchesAccessibilityWindow = mainWindow != nil ? matchesMainWindow : matchesFocusedWindow
                let matchesActiveWindow = topmostAXWindow != nil ? matchesTopmostWindow : matchesAccessibilityWindow
                let focused = pid == frontmostPID && !app.isHidden && !minimized && (matchesActiveWindow || (topmostAXWindow == nil && mainWindow == nil && focusedWindow == nil && main))
                let runtimeKey = "\(pid)-\(CFHash(axWindow))"
                let stableOrder: Int
                if let existingOrder = windowOrder[runtimeKey] {
                    stableOrder = existingOrder
                } else {
                    stableOrder = nextWindowOrder
                    nextWindowOrder += 1
                    windowOrder[runtimeKey] = stableOrder
                }
                let isFinder = app.bundleIdentifier == "com.apple.finder"
                let tabs = finderInventory?.tabs[CFHash(axWindow)] ?? []
                let document = isFinder ? copyAttribute(axWindow, kAXDocumentAttribute) : nil
                let windowIsTrash = isFinder && Self.isTrashLocation(title: title, document: document)
                let tabDetails = tabs.map { tab in
                    let name = (copyAttribute(tab, kAXTitleAttribute) as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let selected = isFinderTabSelected(tab)
                    let isTrash = selected ? windowIsTrash : Self.trashTitles.contains(name)
                    return (tab: tab, title: name, selected: selected, isTrash: isTrash)
                }
                let hasTrashTabs = tabDetails.contains(where: \.isTrash)
                let entries: [(tab: AXUIElement?, title: String, selected: Bool, isTrash: Bool)]
                if !tabDetails.isEmpty && (finderTabsAsWindows || hasTrashTabs) {
                    let regular = tabDetails.filter { !$0.isTrash }
                    let activeRegular = regular.first(where: \.selected) ?? regular.first
                    let shown = finderTabsAsWindows ? tabDetails : tabDetails.filter { detail in
                        detail.isTrash || activeRegular.map { CFEqual($0.tab, detail.tab) } == true
                    }
                    entries = shown.map { ($0.tab, $0.title, $0.selected, $0.isTrash) }
                } else {
                    entries = [(nil, title, true, windowIsTrash)]
                }
                let settingsPanel = !windowIsTrash && tabDetails.isEmpty && settingsWindow(axWindow,
                    key: runtimeKey, title: title, app: applicationName, bundle: app.bundleIdentifier)
                for (tabIndex, entry) in entries.enumerated() {
                    let tab = entry.tab
                    let selected = entry.selected
                    let itemTitle = entry.title
                    let model = WindowModel(
                        id: tab.map { "\(runtimeKey)-tab-\(CFHash($0))" } ?? runtimeKey,
                        nativeWindowID: runtimeKey,
                        pid: pid,
                        bundleIdentifier: app.bundleIdentifier,
                        applicationName: entry.isTrash ? "废纸篓" : applicationName,
                        applicationIcon: entry.isTrash ? NSImage(named: NSImage.Name("NSTrashEmpty")) : app.icon,
                        rawTitle: itemTitle,
                        title: entry.isTrash ? "废纸篓" : WindowDisplayTitle.resolve(rawTitle: itemTitle,
                            applicationName: applicationName, bundleIdentifier: app.bundleIdentifier,
                            selectedNoteTitle: selectedNoteTitle, uuRemoteDeviceName: uuRemoteDeviceName),
                        accessibilityRole: role,
                        accessibilitySubrole: subrole,
                        isMinimized: minimized || (app.isHidden && taskbarHiddenPIDs.contains(pid)),
                        isFocused: focused && selected,
                        isMain: main && selected,
                        axWindow: axWindow,
                        finderTab: tab,
                        isSettingsWindow: settingsPanel,
                        isAppHidden: app.isHidden,
                        isWeChatMiniProgram: isMiniProgram(axWindow, bundle: app.bundleIdentifier,
                            title: itemTitle, subrole: subrole, hasWeApp: hasWeApp),
                        isTrashWindow: entry.isTrash,
                        uuRemoteMetrics: uuRemoteSession?.metrics
                    )
                    appWindows.append((stableOrder, tabIndex, model))
                }
            }
            result.append(contentsOf: appWindows.sorted {
                $0.order == $1.order ? $0.tabIndex < $1.tabIndex : $0.order < $1.order
            }.map(\.model))
        }
        let liveKeys = Set(result.map(\.nativeWindowID))
        settingsCache = settingsCache.filter { liveKeys.contains($0.key) }
        return result
    }

    private struct FinderWindowInventory {
        let windows: [AXUIElement]
        let tabs: [CFHashCode: [AXUIElement]]
    }

    private func finderWindowInventory(_ windows: [AXUIElement]) -> FinderWindowInventory {
        var tabsByWindow: [CFHashCode: [AXUIElement]] = [:]
        var minimizedWindows: [(element: AXUIElement, key: CFHashCode, title: String, frame: CGRect)] = []
        for window in windows where (copyAttribute(window, kAXIdentifierAttribute) as? String) == "FinderWindow" {
            let key = CFHash(window)
            tabsByWindow[key] = finderTabs(in: window)
            guard (copyAttribute(window, kAXMinimizedAttribute) as? Bool) == true,
                  let title = copyAttribute(window, kAXTitleAttribute) as? String,
                  let frame = windowFrame(window) else { continue }
            minimizedWindows.append((window, key, title, frame))
        }

        var mirrors: Set<CFHashCode> = []
        for host in minimizedWindows {
            guard let tabs = tabsByWindow[host.key], tabs.count > 1 else { continue }
            let siblingTitles = tabs.compactMap { tab -> String? in
                guard !isFinderTabSelected(tab) else { return nil }
                let title = copyAttribute(tab, kAXTitleAttribute) as? String
                return title
            }
            for title in siblingTitles {
                // Finder may expose a minimized nonselected tab both under its
                // host and as a separate same-frame AXDialog. Match one mirror
                // per tab so separate windows with repeated titles stay visible.
                if let mirror = minimizedWindows.first(where: { candidate in
                    candidate.key != host.key && candidate.title == title
                        && candidate.frame == host.frame && !mirrors.contains(candidate.key)
                        && (tabsByWindow[candidate.key]?.isEmpty ?? true)
                        && (copyAttribute(candidate.element, kAXSubroleAttribute) as? String) == kAXDialogSubrole
                }) {
                    mirrors.insert(mirror.key)
                }
            }
        }
        return FinderWindowInventory(windows: windows.filter { !mirrors.contains(CFHash($0)) }, tabs: tabsByWindow)
    }

    private static let trashTitles: Set<String> = {
        let finder = Bundle(url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        let localized = finder?.localizedString(forKey: "N39", value: "Trash", table: "LocalizableMerged") ?? "Trash"
        return [localized, "Trash", ".Trash", "废纸篓", "廢紙簍", "垃圾桶", "ゴミ箱"]
    }()

    private static func isTrashLocation(title: String, document: AnyObject?) -> Bool {
        if let value = document as? String, !value.isEmpty {
            let url = value.hasPrefix("/") ? URL(fileURLWithPath: value) : URL(string: value)
            if let url, url.isFileURL {
                let path = url.standardizedFileURL.path
                let homeTrash = FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".Trash").standardizedFileURL.path
                return path == homeTrash || path.hasSuffix("/.Trashes/\(getuid())")
            }
        }
        // Finder's virtual Trash window does not always publish AXDocument.
        return trashTitles.contains(title)
    }

    @discardableResult
    func activate(_ window: WindowModel) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else { return false }
        let requestID = UUID()
        activationRequestID = requestID
        let wasAppHidden = app.isHidden
        if wasAppHidden { app.unhide() }
        let axApp = AXUIElementCreateApplication(window.pid)
        let alreadyFrontmost = !wasAppHidden && NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid

        // Pressing a different Finder tab also restores its minimized host.
        // Restoring the previously selected tab first can display it briefly.
        if let tab = window.finderTab, !isFinderTabSelected(tab), selectFinderTab(tab) {
            if !alreadyFrontmost && !app.activate(options: [.activateIgnoringOtherApps]) {
                _ = setAttribute(axApp, kAXFrontmostAttribute, value: true as CFBoolean)
            }
            recentActivation = (window.id, Date())
            return true
        }

        // Fast path for non-Finder-tab windows: bring the app to the front immediately
        // before doing any AX IPC (matches native macOS Dock frame-0 latency).
        if window.finderTab == nil {
            var activatedThroughWorkspace = alreadyFrontmost
            if !alreadyFrontmost && !window.isMinimized {
                activatedThroughWorkspace = app.activate(options: [.activateIgnoringOtherApps])
            }
            let liveMinimized = copyAttribute(window.axWindow, kAXMinimizedAttribute) as? Bool
            if let liveMinimized {
                let restored = liveMinimized
                    ? setAttribute(window.axWindow, kAXMinimizedAttribute, value: false as CFBoolean)
                    : false
                if !activatedThroughWorkspace {
                    activatedThroughWorkspace = app.activate(options: [.activateIgnoringOtherApps])
                }
                let activatedThroughAccessibility = activatedThroughWorkspace
                    ? false : setAttribute(axApp, kAXFrontmostAttribute, value: true as CFBoolean)
                let promoted = performAction(window.axWindow, kAXRaiseAction)
                    || setAttribute(window.axWindow, kAXMainAttribute, value: true as CFBoolean)
                let activated = restored || activatedThroughWorkspace || activatedThroughAccessibility || promoted
                if activated { recentActivation = (window.id, Date()) }
                return activated
            }
        }

        // Slow fallback (Finder tabs or stale AXUIElement handle): resolve current window from kAXWindowsAttribute.
        if !alreadyFrontmost && !window.isMinimized {
            _ = app.activate(options: [.activateIgnoringOtherApps])
        }
        let displayableWindows = (copyAttribute(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? [])
            .filter { shouldIncludeWindow($0, bundleIdentifier: window.bundleIdentifier) }
        let currentWindow = currentAXWindow(for: window, among: displayableWindows) ?? window.axWindow
        let needsWindowPromotion = window.finderTab != nil ||
            displayableWindows.count != 1 ||
            !CFEqual(displayableWindows[0], currentWindow)
        let wasMinimized = (copyAttribute(currentWindow, kAXMinimizedAttribute) as? Bool) ?? window.isMinimized
        let restored = wasMinimized
            ? setAttribute(currentWindow, kAXMinimizedAttribute, value: false as CFBoolean) : false
        let activatedThroughWorkspace = alreadyFrontmost || app.activate(options: [.activateIgnoringOtherApps])
        let activatedThroughAccessibility = activatedThroughWorkspace
            ? false : setAttribute(axApp, kAXFrontmostAttribute, value: true as CFBoolean)
        let promoted: Bool
        var selectedTab = false
        if let tab = window.finderTab {
            // Raising the previous tab's Finder window after selecting a new
            // tab can switch Finder back. Raise the host only if necessary,
            // then make tab selection the last accessibility action.
            let currentMain = copyAttribute(axApp, kAXMainWindowAttribute)
            let hostIsMain = currentMain.map { CFEqual($0, currentWindow) } ?? false
            promoted = (!alreadyFrontmost || wasMinimized || !hostIsMain) && promote(currentWindow)
            selectedTab = selectFinderTab(tab)
            if !selectedTab {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                    guard let self, self.activationRequestID == requestID else { return }
                    let currentTabs = self.finderTabs(in: currentWindow)
                    let matching = currentTabs.filter {
                        (self.copyAttribute($0, kAXTitleAttribute) as? String) == window.rawTitle
                    }
                    if matching.count == 1 { _ = self.selectFinderTab(matching.first) }
                }
            }
        } else {
            promoted = needsWindowPromotion && promote(currentWindow)
            if needsWindowPromotion && !promoted && window.bundleIdentifier != "com.apple.finder" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self, weak app] in
                    guard let self, let app, !app.isTerminated,
                          self.activationRequestID == requestID,
                          NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid,
                          !self.isCurrentlyFocused(window) else { return }
                    _ = self.promote(currentWindow)
                }
            }
        }

        let activated = restored || activatedThroughWorkspace || activatedThroughAccessibility || promoted || selectedTab
        if activated { recentActivation = (window.id, Date()) }
        return activated
    }

    @discardableResult
    func toggle(_ window: WindowModel) -> Bool {
        let isHidden = NSRunningApplication(processIdentifier: window.pid)?.isHidden == true
        let isFrontmost = !isHidden && NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid
        guard isFrontmost else {
            return activate(window)
        }
        let isMinimized = (copyAttribute(window.axWindow, kAXMinimizedAttribute) as? Bool) ?? window.isMinimized
        let wasRecentlyActivated = recentActivation.map {
            $0.windowID == window.id && Date().timeIntervalSince($0.date) < 0.8
        } ?? false
        if !isMinimized && (wasRecentlyActivated || isCurrentlyFocused(window)) {
            activationRequestID = UUID()
            recentActivation = nil
            return setAttribute(window.axWindow, kAXMinimizedAttribute, value: true as CFBoolean)
        }
        return activate(window)
    }

    func isMinimized(_ window: WindowModel) -> Bool {
        guard NSRunningApplication(processIdentifier: window.pid) != nil else { return false }
        let axApp = AXUIElementCreateApplication(window.pid)
        let candidates = copyAttribute(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let currentWindow = currentAXWindow(for: window, among: candidates) ?? window.axWindow
        return hasMinimizedEvidence(currentWindow)
    }

    func minimize(_ window: WindowModel) -> Bool {
        guard NSRunningApplication(processIdentifier: window.pid)?.isHidden == false else { return false }
        let axApp = AXUIElementCreateApplication(window.pid)
        let displayableWindows = (copyAttribute(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? [])
            .filter { shouldIncludeWindow($0, bundleIdentifier: window.bundleIdentifier) }
        guard let currentWindow = currentAXWindow(for: window, among: displayableWindows) else { return false }
        return setAttribute(currentWindow, kAXMinimizedAttribute, value: true as CFBoolean)
    }

    func hasOnscreenWindow(for pid: pid_t) -> Bool {
        topmostScreenWindow(for: pid) != nil
    }

    func onscreenApplicationPIDs() -> Set<pid_t> {
        let entries = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] ?? []
        return Set(entries.compactMap { entry in
            guard (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                  let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 1, frame.height > 1,
                  let pid = entry[kCGWindowOwnerPID as String] as? NSNumber else { return nil }
            return pid_t(pid.int32Value)
        })
    }

    private func currentAXWindow(for window: WindowModel, among candidates: [AXUIElement]) -> AXUIElement? {
        if let exact = candidates.first(where: { CFEqual($0, window.axWindow) }) { return exact }
        guard !window.rawTitle.isEmpty else { return nil }
        let titleMatches = candidates.filter {
            (copyAttribute($0, kAXTitleAttribute) as? String) == window.rawTitle
        }
        return titleMatches.count == 1 ? titleMatches[0] : nil
    }

    func frame(of window: WindowModel) -> CGRect? {
        guard let positionValue = copyAttribute(window.axWindow, kAXPositionAttribute),
              let sizeValue = copyAttribute(window.axWindow, kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: position, size: size)
    }

    func minimizeAll(_ windows: [WindowModel]) -> [WindowModel] {
        windows.filter { window in
            guard !isMinimized(window),
                  NSRunningApplication(processIdentifier: window.pid)?.isHidden == false else { return false }
            return setAttribute(window.axWindow, kAXMinimizedAttribute, value: true as CFBoolean)
        }
    }

    func restoreMinimized(_ windows: [WindowModel]) {
        for window in windows where isMinimized(window) {
            let axApp = AXUIElementCreateApplication(window.pid)
            let candidates = copyAttribute(axApp, kAXWindowsAttribute) as? [AXUIElement] ?? []
            let currentWindow = currentAXWindow(for: window, among: candidates) ?? window.axWindow
            _ = setAttribute(currentWindow, kAXMinimizedAttribute, value: false as CFBoolean)
        }
    }

    @discardableResult
    func activateApplication(_ app: NSRunningApplication) -> Bool {
        if app.isHidden { app.unhide() }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        let activatedThroughAccessibility = setAttribute(axApp, kAXFrontmostAttribute, value: true as CFBoolean)
        let activatedThroughWorkspace = app.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
        return activatedThroughAccessibility || activatedThroughWorkspace
    }

    @discardableResult
    func reopenApplication(_ app: NSRunningApplication) -> Bool {
        let activated = activateApplication(app)
        let target = NSAppleEventDescriptor(processIdentifier: app.processIdentifier)
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: target,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        do {
            _ = try event.sendEvent(options: [.noReply], timeout: 1)
        } catch {
            let applicationName = app.localizedName ?? "Unknown App"
            logger.error("Unable to send reopen event to \(applicationName, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return activated
        }
        return true
    }

    func updateWindowSpaceReservations(
        for windows: [WindowModel],
        panelFrame: CGRect,
        screenFrame: CGRect,
        visibleFrame: CGRect,
        clearance: CGFloat = WindowSpaceReservationGeometry.panelClearance,
        enabled: Bool
    ) {
        guard enabled else {
            clearWindowSpaceReservations(restore: true, windows: windows)
            return
        }

        let activeWindowIDs = Set(windows.map(\.id))
        for (id, reservation) in reservedWindowFrames where !activeWindowIDs.contains(id) {
            activeWindowLifts.removeValue(forKey: id)
            if let currentFrame = windowFrame(reservation.window),
               WindowSpaceReservationGeometry.approximatelyEqual(currentFrame, reservation.applied) {
                _ = setWindowFrame(reservation.window, frame: reservation.original)
            }
            reservedWindowFrames.removeValue(forKey: id)
        }
        liftSuppressedFrames = liftSuppressedFrames.filter { activeWindowIDs.contains($0.key) }

        for window in windows where !window.isMinimized {
            if (copyAttribute(window.axWindow, "AXFullScreen") as? Bool) == true {
                continue
            }
            guard let currentFrame = windowFrame(window.axWindow) else { continue }
            if activeWindowLifts[window.id] != nil { continue }
            if let suppressedFrame = liftSuppressedFrames[window.id] {
                if WindowSpaceReservationGeometry.approximatelyEqual(currentFrame, suppressedFrame) {
                    continue
                }
                liftSuppressedFrames.removeValue(forKey: window.id)
            }

            var reservation = reservedWindowFrames[window.id]
            if let existing = reservation {
                let stillManaged = WindowSpaceReservationGeometry.approximatelyEqual(currentFrame, existing.applied)
                let systemRestoredOriginal = WindowSpaceReservationGeometry.approximatelyEqual(currentFrame, existing.original)
                if systemRestoredOriginal && !stillManaged {
                    // Some apps immediately restore their own tiled size. Do not fight
                    // them every refresh: that makes the window visibly bounce.
                    liftSuppressedFrames[window.id] = currentFrame
                    reservedWindowFrames.removeValue(forKey: window.id)
                    continue
                }
                if !stillManaged && !systemRestoredOriginal {
                    reservedWindowFrames.removeValue(forKey: window.id)
                    reservation = nil
                }
            }

            let baseline = reservation?.original ?? currentFrame
            guard let adjusted = WindowSpaceReservationGeometry.adjustedFrame(
                for: baseline,
                screenFrame: screenFrame,
                visibleFrame: visibleFrame,
                panelFrame: panelFrame,
                clearance: clearance
            ) else {
                if let existing = reservation,
                   WindowSpaceReservationGeometry.approximatelyEqual(currentFrame, existing.applied) {
                    _ = setWindowFrame(window.axWindow, frame: existing.original)
                }
                reservedWindowFrames.removeValue(forKey: window.id)
                continue
            }

            if WindowSpaceReservationGeometry.approximatelyEqual(currentFrame, adjusted) {
                reservedWindowFrames[window.id] = ReservedWindowFrame(
                    window: window.axWindow,
                    original: baseline,
                    applied: adjusted
                )
                continue
            }
            beginWindowLift(id: window.id, window: window.axWindow,
                            original: baseline, start: currentFrame, target: adjusted)
        }
    }

    private func hasPotentialScreenOverlap(panelFrame: CGRect, desktopTop: CGFloat, selfPID: pid_t) -> Bool {
        let panelCG = CGRect(
            x: panelFrame.minX,
            y: desktopTop - panelFrame.maxY,
            width: panelFrame.width,
            height: panelFrame.height
        )
        guard panelCG.width > 1, panelCG.height > 1,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return true
        }
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  pid != selfPID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let rawBounds = info[kCGWindowBounds as String] as? NSDictionary else { continue }
            var winRect = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(rawBounds, &winRect) else { continue }
            let overlap = winRect.intersection(panelCG)
            if !overlap.isNull && overlap.width > 1 && overlap.height > 1 {
                return true
            }
        }
        return false
    }

    func evaluateOverlapAndAdjust(
        _ windows: [WindowModel],
        panelFrame: CGRect,
        screenFrame: CGRect,
        visibleFrame: CGRect,
        desktopTop: CGFloat,
        shouldAdjust: Bool,
        manual: Bool = false
    ) -> Bool {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if !manual && !hasPotentialScreenOverlap(panelFrame: panelFrame, desktopTop: desktopTop, selfPID: selfPID) {
            standardLayoutPolicy.clearCandidates()
            return false
        }
        let ids = Set(windows.map(\.nativeWindowID))
        standardLayoutPolicy.retain(ids)
        standardAdjustedFrames = standardAdjustedFrames.filter { ids.contains($0.key) }
        let hiddenPIDs = Set(
            NSWorkspace.shared.runningApplications
                .filter(\.isHidden)
                .map(\.processIdentifier)
        )
        var anyOverlap = false
        var seen = Set<CFHashCode>()
        let allOverlaps = manual || StandardLayoutAvoidanceSettings.avoidsAllOverlaps
        let isDragging = NSEvent.pressedMouseButtons != 0
        let now = Date.timeIntervalSinceReferenceDate
        let settleDelay = StandardLayoutAvoidanceSettings.settleDelay
        let overflowLimit = StandardLayoutAvoidanceSettings.bottomOverflowLimit

        for window in windows where !window.isMinimized {
            guard seen.insert(CFHash(window.axWindow)).inserted,
                  !hiddenPIDs.contains(window.pid),
                  (copyAttribute(window.axWindow, "AXFullScreen") as? Bool) != true,
                  let current = windowFrame(window.axWindow) else { continue }

            if !anyOverlap && StandardLayoutAdjustmentPolicy.overlapsPanel(
                window: current, panel: panelFrame, desktopTop: desktopTop
            ) {
                anyOverlap = true
            }
            guard shouldAdjust else { continue }

            let eligible = (allOverlaps || window.isFocused)
                && (window.accessibilitySubrole == kAXStandardWindowSubrole || (window.accessibilitySubrole ?? "").isEmpty)
            let proposed: CGRect?
            if !eligible {
                proposed = nil
            } else if allOverlaps {
                proposed = StandardLayoutAdjustmentPolicy.overlappingTarget(
                    window: current, screen: screenFrame, visible: visibleFrame,
                    panel: panelFrame, desktopTop: desktopTop, bottomOverflowLimit: overflowLimit
                )
            } else {
                proposed = StandardLayoutAdjustmentPolicy.target(
                    window: current, screen: screenFrame, visible: visibleFrame,
                    panel: panelFrame, desktopTop: desktopTop
                )
            }
            let target: CGRect?
            if manual {
                target = !isDragging ? proposed : nil
            } else {
                target = standardLayoutPolicy.adjustment(
                    id: window.nativeWindowID, frame: current, proposed: proposed,
                    dragging: isDragging, now: now, settleDelay: settleDelay
                )
            }
            guard let target else { continue }
            var settable: DarwinBoolean = false
            let attribute = current.size == target.size ? kAXPositionAttribute : kAXSizeAttribute
            guard AXUIElementIsAttributeSettable(window.axWindow, attribute as CFString, &settable) == .success,
                  settable.boolValue else { continue }
            if StandardLayoutAvoidanceSettings.isAnimated {
                let id = window.nativeWindowID
                let token = UUID()
                standardAdjustedFrames[id] = ReservedWindowFrame(
                    window: window.axWindow, original: current, applied: current
                )
                activeStandardRetractions[id] = token
                advanceStandardRetraction(
                    id: id, token: token, start: current, target: target,
                    startedAt: ProcessInfo.processInfo.systemUptime,
                    duration: WindowAvoidanceAnimationSettings.animationDuration,
                    manual: manual
                )
                continue
            }
            if setWindowFrame(window.axWindow, frame: target) {
                standardAdjustedFrames[window.nativeWindowID] = ReservedWindowFrame(
                    window: window.axWindow, original: current, applied: target
                )
                if let applied = windowFrame(window.axWindow),
                   StandardLayoutAdjustmentPolicy.same(applied, target) {
                    standardLayoutPolicy.accepted(id: window.nativeWindowID, now: now)
                }
            } else {
                standardLayoutPolicy.failed(id: window.nativeWindowID, now: now)
            }
        }
        return anyOverlap
    }

    private func isWithinRetractionRange(_ current: CGRect, start: CGRect, target: CGRect,
                                         tolerance: CGFloat = 8) -> Bool {
        let minX = min(start.minX, target.minX) - tolerance
        let maxX = max(start.minX, target.minX) + tolerance
        let minY = min(start.minY, target.minY) - tolerance
        let maxY = max(start.minY, target.minY) + tolerance
        let minW = min(start.width, target.width) - tolerance
        let maxW = max(start.width, target.width) + tolerance
        let minH = min(start.height, target.height) - tolerance
        let maxH = max(start.height, target.height) + tolerance
        return current.minX >= minX && current.minX <= maxX
            && current.minY >= minY && current.minY <= maxY
            && current.width >= minW && current.width <= maxW
            && current.height >= minH && current.height <= maxH
    }

    private func advanceStandardRetraction(id: String, token: UUID, start: CGRect,
                                           target: CGRect, startedAt: TimeInterval,
                                           duration: TimeInterval, manual: Bool = false) {
        guard activeStandardRetractions[id] == token else { return }
        guard (manual || StandardLayoutAvoidanceSettings.isEnabled),
              StandardLayoutAvoidanceSettings.isAnimated,
              NSEvent.pressedMouseButtons == 0,
              var reservation = standardAdjustedFrames[id],
              let current = windowFrame(reservation.window),
              isWithinRetractionRange(current, start: start, target: target) else {
            activeStandardRetractions.removeValue(forKey: id)
            standardLayoutPolicy.failed(id: id, now: Date.timeIntervalSinceReferenceDate)
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        let progress = WindowAvoidanceAnimationGeometry.animationProgress(elapsed: elapsed, duration: duration)
        let next = progress < 1
            ? WindowAvoidanceAnimationGeometry.animationFrame(from: start, to: target, progress: progress)
            : target
        if !setWindowFrame(reservation.window, frame: next) {
            // Fallback: jump directly to target if an intermediate animation step fails.
            activeStandardRetractions.removeValue(forKey: id)
            if setWindowFrame(reservation.window, frame: target) {
                reservation.applied = windowFrame(reservation.window) ?? target
                standardAdjustedFrames[id] = reservation
                if StandardLayoutAdjustmentPolicy.same(reservation.applied, target) {
                    standardLayoutPolicy.accepted(id: id, now: Date.timeIntervalSinceReferenceDate)
                }
            } else {
                standardLayoutPolicy.failed(id: id, now: Date.timeIntervalSinceReferenceDate)
            }
            return
        }
        reservation.applied = windowFrame(reservation.window) ?? next
        standardAdjustedFrames[id] = reservation
        guard progress < 1 else {
            activeStandardRetractions.removeValue(forKey: id)
            if StandardLayoutAdjustmentPolicy.same(reservation.applied, target) {
                standardLayoutPolicy.accepted(id: id, now: Date.timeIntervalSinceReferenceDate)
            }
            return
        }
        let delay = WindowAvoidanceAnimationGeometry.nextAnimationDelay(
            elapsed: ProcessInfo.processInfo.systemUptime - startedAt, duration: duration)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.advanceStandardRetraction(id: id, token: token, start: start,
                target: target, startedAt: startedAt, duration: duration, manual: manual)
        }
    }

    private func beginWindowLift(id: String, window: AXUIElement,
                                 original: CGRect, start: CGRect, target: CGRect) {
        let token = UUID()
        activeWindowLifts[id] = token
        reservedWindowFrames[id] = ReservedWindowFrame(window: window, original: original, applied: start)
        advanceWindowLift(id: id, token: token, start: start, target: target, step: 1)
    }

    private func advanceWindowLift(id: String, token: UUID,
                                   start: CGRect, target: CGRect, step: Int) {
        guard activeWindowLifts[id] == token,
              var reservation = reservedWindowFrames[id],
              let current = windowFrame(reservation.window) else {
            activeWindowLifts.removeValue(forKey: id)
            return
        }
        guard WindowSpaceReservationGeometry.approximatelyEqual(current, reservation.applied, tolerance: 6) else {
            // The user or the app moved the window during the animation.
            activeWindowLifts.removeValue(forKey: id)
            liftSuppressedFrames[id] = current
            reservedWindowFrames.removeValue(forKey: id)
            return
        }
        let steps = 6
        let next = WindowSpaceReservationGeometry.liftFrame(
            from: start, to: target, progress: CGFloat(step) / CGFloat(steps)
        )
        guard setWindowFrame(reservation.window, frame: next) else {
            activeWindowLifts.removeValue(forKey: id)
            reservedWindowFrames.removeValue(forKey: id)
            liftSuppressedFrames[id] = current
            return
        }
        reservation.applied = windowFrame(reservation.window) ?? next
        reservedWindowFrames[id] = reservation
        if step == steps {
            activeWindowLifts.removeValue(forKey: id)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.advanceWindowLift(id: id, token: token, start: start, target: target, step: step + 1)
        }
    }

    func clearWindowSpaceReservations(restore: Bool, windows _: [WindowModel]) {
        if restore {
            for prior in standardAdjustedFrames.values {
                guard let current = windowFrame(prior.window),
                      StandardLayoutAdjustmentPolicy.same(current, prior.applied) else { continue }
                _ = setWindowFrame(prior.window, frame: prior.original)
            }
        }
        activeStandardRetractions.removeAll()
        standardAdjustedFrames.removeAll()
        standardLayoutPolicy = StandardLayoutAdjustmentPolicy()
        activeWindowLifts.removeAll()
        liftSuppressedFrames.removeAll()
        if restore {
            for reservation in reservedWindowFrames.values {
                guard let currentFrame = windowFrame(reservation.window),
                      WindowSpaceReservationGeometry.approximatelyEqual(currentFrame, reservation.applied) else { continue }
                _ = setWindowFrame(reservation.window, frame: reservation.original)
            }
        }
        reservedWindowFrames.removeAll()
    }

    func applyMenuFrame(_ target: CGRect, to window: WindowModel) -> CGRect? {
        let element = window.axWindow
        guard (copyAttribute(element, "AXFullScreen") as? Bool) != true,
              let original = windowFrame(element), !target.isEmpty else { return nil }
        activeWindowLifts[window.id] = nil
        reservedWindowFrames[window.id] = nil
        activeStandardRetractions[window.nativeWindowID] = nil
        standardAdjustedFrames[window.nativeWindowID] = nil
        // A large window can be clamped at its old position. Shrink before moving,
        // then grow at the destination where the full work area is available.
        func resize(_ size: CGSize) -> Bool {
            var size = size
            guard let value = AXValueCreate(.cgSize, &size) else { return false }
            return setAttribute(element, kAXSizeAttribute, value: value)
        }
        let intermediate = CGSize(width: min(original.width, target.width),
                                  height: min(original.height, target.height))
        if intermediate != original.size && !resize(intermediate) { return nil }
        if target.origin != original.origin {
            var position = target.origin
            if let value = AXValueCreate(.cgPoint, &position) {
                _ = setAttribute(element, kAXPositionAttribute, value: value)
            }
        }
        if intermediate != target.size { _ = resize(target.size) }
        guard let applied = windowFrame(element) else { return nil }
        return WindowSpaceReservationGeometry.approximatelyEqual(original, applied, tolerance: 1) ? nil : applied
    }

    @discardableResult
    func close(_ window: WindowModel) -> Bool {
        if let tab = window.finderTab {
            guard let children = copyAttribute(tab, kAXChildrenAttribute) as? [AXUIElement],
                  let closeButton = children.first(where: {
                      (copyAttribute($0, kAXRoleAttribute) as? String) == kAXButtonRole
                  }) else { return false }
            return performAction(closeButton, kAXPressAction)
        }
        // Standard AppKit windows expose the close button rather than AXClose.
        // Pressing it also preserves the app's native unsaved-changes prompt.
        if let closeButton = copyAttribute(window.axWindow, kAXCloseButtonAttribute),
           CFGetTypeID(closeButton) == AXUIElementGetTypeID(),
           performAction(closeButton as! AXUIElement, kAXPressAction) {
            return true
        }
        return performAction(window.axWindow, "AXClose")
    }

    func isCurrentlyFocused(_ window: WindowModel) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid else { return false }
        if let tab = window.finderTab, !isFinderTabSelected(tab) { return false }
        let axApp = AXUIElementCreateApplication(window.pid)
        if let focusedWindow = copyAttribute(axApp, kAXFocusedWindowAttribute) {
            return CFEqual(focusedWindow, window.axWindow)
        }
        if let mainWindow = copyAttribute(axApp, kAXMainWindowAttribute) {
            return CFEqual(mainWindow, window.axWindow)
        }
        if let values = copyAttribute(axApp, kAXWindowsAttribute) as? [AXUIElement],
           let topmostWindow = topmostScreenWindow(for: window.pid),
           let resolvedWindow = matchingWindow(for: topmostWindow, among: values.filter {
               shouldIncludeWindow($0, bundleIdentifier: window.bundleIdentifier)
           }) {
            return CFEqual(resolvedWindow, window.axWindow)
        }
        return window.isMain
    }

    private func topmostScreenWindow(for targetPID: pid_t) -> ScreenWindow? {
        guard let entries = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else { return nil }

        for entry in entries {
            guard (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber else { continue }
            let pid = pid_t(pidNumber.int32Value)
            guard pid == targetPID else { continue }
            if let alpha = entry[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue <= 0 { continue }
            guard let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 1, frame.height > 1 else { continue }
            return ScreenWindow(
                pid: pid,
                frame: frame,
                title: entry[kCGWindowName as String] as? String ?? ""
            )
        }
        return nil
    }

    private func matchingWindow(for screenWindow: ScreenWindow, among windows: [AXUIElement]) -> AXUIElement? {
        let screenTitle = screenWindow.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !screenTitle.isEmpty {
            let titleMatches = windows.filter { axWindow in
                guard let rawTitle = copyAttribute(axWindow, kAXTitleAttribute) as? String else { return false }
                let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return false }
                return title == screenTitle || title.contains(screenTitle) || screenTitle.contains(title)
            }
            if titleMatches.count == 1 { return titleMatches[0] }
        }

        // Several browser windows are commonly maximized to the exact same
        // frame. A frame match is safe only when it identifies one window.
        let frameMatches = windows.filter { axWindow in
            guard let frame = windowFrame(axWindow) else { return false }
            let tolerance: CGFloat = 2
            return abs(frame.minX - screenWindow.frame.minX) <= tolerance &&
                abs(frame.minY - screenWindow.frame.minY) <= tolerance &&
                abs(frame.width - screenWindow.frame.width) <= tolerance &&
                abs(frame.height - screenWindow.frame.height) <= tolerance
        }
        return frameMatches.count == 1 ? frameMatches[0] : nil
    }

    @discardableResult
    private func promote(_ window: AXUIElement) -> Bool {
        if (copyAttribute(window, kAXMinimizedAttribute) as? Bool) == true {
            _ = setAttribute(window, kAXMinimizedAttribute, value: false as CFBoolean)
        }
        if performAction(window, kAXRaiseAction) { return true }
        let madeMain = setAttribute(window, kAXMainAttribute, value: true as CFBoolean)
        let focused = setAttribute(window, kAXFocusedAttribute, value: true as CFBoolean)
        return madeMain || focused
    }

    private func windowFrame(_ window: AXUIElement) -> CGRect? {
        guard let positionValue = copyAttribute(window, kAXPositionAttribute),
              let sizeValue = copyAttribute(window, kAXSizeAttribute),
              CFGetTypeID(positionValue) == AXValueGetTypeID(),
              CFGetTypeID(sizeValue) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: position, size: size)
    }

    private func setWindowFrame(_ window: AXUIElement, frame: CGRect) -> Bool {
        let currentFrame = windowFrame(window)
        var position = frame.origin
        var size = frame.size
        guard let positionValue = AXValueCreate(.cgPoint, &position),
              let sizeValue = AXValueCreate(.cgSize, &size) else { return false }
        let moved = currentFrame.map {
            abs($0.minX - frame.minX) <= 1 && abs($0.minY - frame.minY) <= 1
        } ?? false || setAttribute(window, kAXPositionAttribute, value: positionValue)
        let resized = currentFrame.map {
            abs($0.width - frame.width) <= 1 && abs($0.height - frame.height) <= 1
        } ?? false || setAttribute(window, kAXSizeAttribute, value: sizeValue)
        return moved && resized
    }

    private func shouldIgnoreWindow(bundleIdentifier: String?, title: String) -> Bool {
        guard let bundleIdentifier,
              let ignoredTitles = ignoredWindowTitles[bundleIdentifier] else { return false }
        return ignoredTitles.contains(title.lowercased())
    }

    private func finderTabs(in window: AXUIElement) -> [AXUIElement] {
        func tabGroup(in element: AXUIElement, depth: Int) -> AXUIElement? {
            if (copyAttribute(element, kAXRoleAttribute) as? String) == "AXTabGroup" {
                return element
            }
            guard depth > 0,
                  let children = copyAttribute(element, kAXChildrenAttribute) as? [AXUIElement] else {
                return nil
            }
            for child in children {
                if let group = tabGroup(in: child, depth: depth - 1) { return group }
            }
            return nil
        }

        guard let group = tabGroup(in: window, depth: 4),
              let children = copyAttribute(group, kAXChildrenAttribute) as? [AXUIElement] else {
            return []
        }
        return children.filter { child in
            let role = copyAttribute(child, kAXRoleAttribute) as? String
            let title = copyAttribute(child, kAXTitleAttribute) as? String
            return (role == "AXRadioButton" || role == "AXTab") && !(title?.isEmpty ?? true)
        }
    }

    private func isFinderTabSelected(_ tab: AXUIElement) -> Bool {
        (copyAttribute(tab, kAXValueAttribute) as? Bool) == true
    }

    @discardableResult
    private func selectFinderTab(_ tab: AXUIElement?) -> Bool {
        guard let tab else { return false }
        if isFinderTabSelected(tab) { return true }
        return performAction(tab, kAXPressAction)
    }

    private func isMiniProgram(_ window: AXUIElement, bundle: String?, title: String,
                               subrole: String?, hasWeApp: Bool) -> Bool {
        guard let bundle, bundle == "com.tencent.xinWeChat" || bundle == "com.tencent.flue.WeChatAppEx"
                || bundle == "com.tencent.flue.WeApp" else { return false }
        let identifier = copyAttribute(window, kAXIdentifierAttribute) as? String
        if WeChatMiniProgramPolicy.matches(bundle: bundle, title: title, identifier: identifier) { return true }
        // WeChat also hosts mini programs in untitled-by-role, frameless portrait windows.
        guard hasWeApp, bundle == "com.tencent.xinWeChat", subrole == kAXStandardWindowSubrole,
              identifier?.isEmpty != false, !title.isEmpty, !["微信", "WeChat"].contains(title),
              !title.hasPrefix("语音聊天"), !title.hasPrefix("视频聊天"),
              let frame = windowFrame(window), frame.width >= 250, frame.height >= frame.width * 1.25,
              let children = copyAttribute(window, kAXChildrenAttribute) as? [AXUIElement] else { return false }
        return children.isEmpty
    }

    private static func isEligibleAccessoryApplication(_ app: NSRunningApplication) -> Bool {
        guard app.activationPolicy == .accessory else { return false }
        if app.bundleIdentifier == "com.tencent.flue.WeApp" { return true }
        if let bundleID = app.bundleIdentifier, bundleID.hasPrefix("com.apple.") {
            return false
        }
        guard let path = app.bundleURL?.path,
              path.lowercased().hasSuffix(".app"),
              !path.contains(".app/") else {
            return false
        }
        return true
    }

    private func shouldIncludeWindow(
        _ window: AXUIElement,
        bundleIdentifier: String?,
        appKey: String? = nil,
        isAppHidden: Bool = false,
        blockedWindowRules: [BlockedWindowRule] = []
    ) -> Bool {
        let title = (copyAttribute(window, kAXTitleAttribute) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if shouldIgnoreWindow(bundleIdentifier: bundleIdentifier, title: title) { return false }

        guard let role = copyAttribute(window, kAXRoleAttribute) as? String,
              role == kAXWindowRole else {
            // Sheets are exposed as AXSheet and must stay attached to their document window.
            return false
        }
        let subrole = copyAttribute(window, kAXSubroleAttribute) as? String
        if let appKey,
           blockedWindowRules.contains(where: {
               $0.matches(
                   appKey: appKey,
                   rawTitle: title,
                   accessibilityRole: role,
                   accessibilitySubrole: subrole
               )
           }) {
            return false
        }
        if WindowFilterRules.shouldIgnoreWindow(subrole: subrole) { return false }

        // Finder (and AppKit apps in general) can change a normal window's
        // accessibility subrole to AXDialog after it is minimized or hidden (Cmd+H).
        // Keep that document window visible in TaskDock without weakening dialog
        // filtering for live on-screen popups.
        let isMinimized = hasMinimizedEvidence(window)
        let isMinimizedOrHidden = isMinimized || isAppHidden
        let key = evidenceKey(window)
        if let key, windowEvidence[key]?.destroyed == true { return false }
        if subrole == kAXStandardWindowSubrole,
           (copyAttribute(window, kAXModalAttribute) as? Bool) != true, let key {
            windowEvidence[key, default: MinimizedWindowEvidence()].knownDocument = true
        }
        let wasKnownDocument = key.flatMap { windowEvidence[$0]?.knownDocument } ?? false
        if bundleIdentifier == "com.apple.finder",
           WindowFilterRules.shouldIgnoreFinderWindow(
               title: title,
               subrole: subrole,
               isMinimized: isMinimizedOrHidden
           ) {
            return false
        }
        let isModal = (copyAttribute(window, kAXModalAttribute) as? Bool) == true
        if bundleIdentifier == "com.apple.finder" {
            guard !isModal else { return false }
            let wasKnownDocument = knownFinderDocumentWindows.contains { CFEqual($0, window) }
            if subrole == kAXStandardWindowSubrole {
                if !wasKnownDocument { knownFinderDocumentWindows.append(window) }
                return true
            }
            if isMinimizedOrHidden {
                // Finder may expose a second AXDialog record only after minimizing/hiding.
                // Keep a dialog only when it is the same previously seen folder window.
                // Bootstrap already minimized/hidden folders once on startup; subsequent
                // refreshes must not introduce newly appearing dialog records.
                if !hasEnumeratedFinderWindows && !wasKnownDocument {
                    knownFinderDocumentWindows.append(window)
                    return true
                }
                return wasKnownDocument
            }
        }

        if WindowFilterRules.shouldKeepMinimizedDocumentWindow(
            bundleIdentifier: bundleIdentifier,
            title: title,
            subrole: subrole,
            isMinimized: isMinimized,
            isAppHidden: isAppHidden,
            isModal: isModal,
            wasKnownDocument: wasKnownDocument
        ) {
            return true
        }

        if isModal {
            return false
        }

        // Toolbar menus and temporary pickers can report AXWindow with AXUnknown
        // (Excel does this for its Conditional Formatting menu). Only a standard
        // top-level window becomes a task item; minimized document exceptions
        // have already returned above.
        return WindowFilterRules.shouldIncludeNormalWindow(subrole: subrole)
    }

    private func copyAttribute(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var value: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        if error != .success { return nil }
        return value as AnyObject?
    }

    @discardableResult
    private func setAttribute(_ element: AXUIElement, _ attribute: String, value: CFTypeRef) -> Bool {
        let error = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        if error != .success { logger.debug("set \(attribute, privacy: .public) failed: \(error.rawValue, privacy: .public)") }
        return error == .success
    }

    private func performAction(_ element: AXUIElement, _ action: String) -> Bool {
        let error = AXUIElementPerformAction(element, action as CFString)
        if error != .success { logger.debug("action \(action, privacy: .public) failed: \(error.rawValue, privacy: .public)") }
        return error == .success
    }
}
