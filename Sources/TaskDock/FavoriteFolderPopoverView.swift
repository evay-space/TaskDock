import AppKit
import SwiftUI

enum FavoriteFolderClickBehavior: String, CaseIterable {
    case popoverList = "popoverList"
    case openInFinder = "openInFinder"

    static let settingsKey = "taskdock.favoriteFolderClickBehaviorV1"
    static let overridesKey = "taskdock.favoriteFolderClickOverridesV1"

    static var defaultBehavior: FavoriteFolderClickBehavior {
        guard let raw = UserDefaults.standard.string(forKey: settingsKey),
              let value = FavoriteFolderClickBehavior(rawValue: raw) else {
            return .popoverList
        }
        return value
    }

    static func effective(for folder: FavoriteFolder) -> FavoriteFolderClickBehavior {
        if let dict = UserDefaults.standard.dictionary(forKey: overridesKey) as? [String: String],
           let raw = dict[folder.path],
           let override = FavoriteFolderClickBehavior(rawValue: raw) {
            return override
        }
        return defaultBehavior
    }

    static func setOverride(_ behavior: FavoriteFolderClickBehavior?, for folder: FavoriteFolder) {
        var dict = (UserDefaults.standard.dictionary(forKey: overridesKey) as? [String: String]) ?? [:]
        if let behavior {
            dict[folder.path] = behavior.rawValue
        } else {
            dict.removeValue(forKey: folder.path)
        }
        UserDefaults.standard.set(dict, forKey: overridesKey)
    }

    static func clearOverrides() {
        UserDefaults.standard.removeObject(forKey: overridesKey)
    }

    static func contextMenuActions(
        for folder: FavoriteFolder,
        onOpenInFinder: @escaping () -> Void,
        onOpenPopover: @escaping () -> Void,
        onRemove: @escaping () -> Void
    ) -> [FavoriteShelfMenuAction] {
        let currentClick = effective(for: folder)
        let currentSort = FavoriteFolderSortOrder.order(for: folder.path)
        var actions: [FavoriteShelfMenuAction] = [
            .sectionHeader("排序方式"),
            FavoriteShelfMenuAction(
                title: "修改日期",
                symbol: currentSort == .dateModified ? "checkmark" : nil,
                perform: { FavoriteFolderSortOrder.setOrder(.dateModified, for: folder.path) }
            ),
            FavoriteShelfMenuAction(
                title: "名称",
                symbol: currentSort == .name ? "checkmark" : nil,
                perform: { FavoriteFolderSortOrder.setOrder(.name, for: folder.path) }
            ),
            .separator,
            .sectionHeader("显示内容为"),
            FavoriteShelfMenuAction(
                title: "文件列表",
                symbol: currentClick == .popoverList ? "checkmark" : nil,
                perform: { setOverride(.popoverList, for: folder) }
            ),
            FavoriteShelfMenuAction(
                title: "在访达中打开",
                symbol: currentClick == .openInFinder ? "checkmark" : nil,
                perform: { setOverride(.openInFinder, for: folder) }
            ),
            .separator,
            .submenu(title: "选项", children: [
                FavoriteShelfMenuAction(title: "从程序坞中移除", perform: onRemove),
                FavoriteShelfMenuAction(
                    title: "在访达中显示",
                    perform: { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
                )
            ]),
            .separator
        ]
        if currentClick == .openInFinder {
            actions.append(FavoriteShelfMenuAction(title: "展开文件列表", perform: onOpenPopover))
        }
        actions.append(FavoriteShelfMenuAction(title: "打开“\(folder.name)”", perform: onOpenInFinder))
        return actions
    }
}

enum FavoriteFolderSortOrder: String, CaseIterable {
    case dateModified = "dateModified"
    case name = "name"

    static let storageKey = "taskdock.favoriteFolderSortOrdersV1"

    var label: String {
        switch self {
        case .dateModified: return "最新"
        case .name: return "名称"
        }
    }

    static func order(for folderPath: String) -> FavoriteFolderSortOrder {
        guard let dict = UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String],
              let raw = dict[folderPath],
              let value = FavoriteFolderSortOrder(rawValue: raw) else {
            return .dateModified
        }
        return value
    }

    static func setOrder(_ order: FavoriteFolderSortOrder, for folderPath: String) {
        var dict = (UserDefaults.standard.dictionary(forKey: storageKey) as? [String: String]) ?? [:]
        dict[folderPath] = order.rawValue
        UserDefaults.standard.set(dict, forKey: storageKey)
    }
}

@MainActor
final class FavoriteFolderPopoverState: ObservableObject {
    @Published var activeFolder: FavoriteFolder?
    @Published var anchorOffset: CGSize = .zero
    @Published var anchorSize: CGSize = .zero

    var isPresented: Bool { activeFolder != nil }

    func toggle(_ folder: FavoriteFolder, anchorOffset: CGSize, anchorSize: CGSize) {
        if activeFolder?.id == folder.id {
            activeFolder = nil
        } else if activeFolder != nil {
            activeFolder = nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.anchorOffset = anchorOffset
                self.anchorSize = anchorSize
                self.activeFolder = folder
            }
        } else {
            self.anchorOffset = anchorOffset
            self.anchorSize = anchorSize
            activeFolder = folder
        }
    }

    func present(_ folder: FavoriteFolder, anchorOffset: CGSize, anchorSize: CGSize) {
        if activeFolder != nil && activeFolder?.id != folder.id {
            activeFolder = nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.anchorOffset = anchorOffset
                self.anchorSize = anchorSize
                self.activeFolder = folder
            }
        } else {
            self.anchorOffset = anchorOffset
            self.anchorSize = anchorSize
            activeFolder = folder
        }
    }

    func dismiss() {
        if activeFolder != nil {
            activeFolder = nil
        }
    }
}

struct FavoriteFolderEntry: Identifiable, Equatable {
    let url: URL
    let displayName: String
    let isSubfolder: Bool
    let modificationDate: Date

    var id: String { url.path }

    static func loadEntries(at directoryURL: URL) -> [FavoriteFolderEntry] {
        let keys: [URLResourceKey] = [
            .localizedNameKey,
            .isDirectoryKey,
            .isPackageKey,
            .contentModificationDateKey
        ]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory ?? false
            let isPkg = values?.isPackage ?? false
            let name = values?.localizedName ?? FileManager.default.displayName(atPath: url.path)
            let modDate = values?.contentModificationDate ?? .distantPast
            return FavoriteFolderEntry(
                url: url,
                displayName: name,
                isSubfolder: isDir && !isPkg,
                modificationDate: modDate
            )
        }
    }

    static func sorted(_ entries: [FavoriteFolderEntry], by order: FavoriteFolderSortOrder) -> [FavoriteFolderEntry] {
        switch order {
        case .dateModified:
            return entries.sorted { lhs, rhs in
                if lhs.modificationDate != rhs.modificationDate {
                    return lhs.modificationDate > rhs.modificationDate
                }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
        case .name:
            return entries.sorted { lhs, rhs in
                if lhs.isSubfolder != rhs.isSubfolder {
                    return lhs.isSubfolder && !rhs.isSubfolder
                }
                return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
            }
        }
    }
}

private enum FavoriteFolderEntryIconCache {
    nonisolated(unsafe) static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 256
        return c
    }()

    static func icon(for path: String) -> NSImage {
        let key = path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 28, height: 28)
        cache.setObject(image, forKey: key)
        return image
    }
}

struct FavoriteFolderPopoverContent: View {
    let rootFolder: FavoriteFolder
    let onDismiss: () -> Void
    let onPerformAction: (@escaping () -> Void) -> Void

    @State private var subfolderStack: [URL] = []
    @State private var entries: [FavoriteFolderEntry]?
    @State private var searchQuery = ""
    @State private var sortOrder: FavoriteFolderSortOrder
    @State private var hoveredEntryID: String?
    @State private var searchFocusRequest: UUID? = UUID()

    init(
        rootFolder: FavoriteFolder,
        onDismiss: @escaping () -> Void,
        onPerformAction: @escaping (@escaping () -> Void) -> Void
    ) {
        self.rootFolder = rootFolder
        self.onDismiss = onDismiss
        self.onPerformAction = onPerformAction
        _sortOrder = State(initialValue: FavoriteFolderSortOrder.order(for: rootFolder.path))
    }

    private var currentDirectoryURL: URL {
        subfolderStack.last ?? rootFolder.url
    }

    private var currentDirectoryName: String {
        FileManager.default.displayName(atPath: currentDirectoryURL.path)
    }

    private var normalizedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayedEntries: [FavoriteFolderEntry] {
        guard let entries else { return [] }
        let filtered = normalizedQuery.isEmpty
            ? entries
            : entries.filter {
                $0.displayName.localizedStandardContains(normalizedQuery)
                    || $0.url.lastPathComponent.localizedStandardContains(normalizedQuery)
            }
        return FavoriteFolderEntry.sorted(filtered, by: sortOrder)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .abbreviated
        return f
    }()

    var body: some View {
        let visibleEntries = displayedEntries
        let listHeight: CGFloat = entries == nil
            ? 140
            : visibleEntries.isEmpty
                ? 96
                : min(410, max(96, CGFloat(visibleEntries.count) * 40 + 8))

        VStack(alignment: .leading, spacing: 6) {
            // Breadcrumb bar when inside a subfolder
            if !subfolderStack.isEmpty {
                HStack(spacing: 6) {
                    Button {
                        hoveredEntryID = nil
                        searchQuery = ""
                        _ = subfolderStack.popLast()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                            Text(subfolderStack.count > 1
                                 ? FileManager.default.displayName(atPath: subfolderStack[subfolderStack.count - 2].path)
                                 : rootFolder.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .dockMenuFocusAppearance()

                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)

                    Text(currentDirectoryName)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 0)
                }
            }

            // Search + Sort Switcher + Open in Finder
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    FolderPopoverSearchField(
                        placeholder: "搜索 \(currentDirectoryName)",
                        query: $searchQuery,
                        focusRequest: searchFocusRequest
                    )
                    if !searchQuery.isEmpty {
                        Button {
                            searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .font(.system(size: 13))
                .padding(.horizontal, 8)
                .frame(height: 32)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))

                HStack(spacing: 2) {
                    ForEach(FavoriteFolderSortOrder.allCases, id: \.rawValue) { mode in
                        let selected = sortOrder == mode
                        Button {
                            sortOrder = mode
                            FavoriteFolderSortOrder.setOrder(mode, for: rootFolder.path)
                        } label: {
                            Text(mode.label)
                                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.primary : Color.secondary)
                                .padding(.horizontal, 6)
                                .frame(height: 24)
                                .background(
                                    selected ? Color.primary.opacity(0.14) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 5)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .dockMenuFocusAppearance()
                    }
                }
                .padding(3)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                .help("切换排序方式（最新修改 / 按名称）")

                Button {
                    let target = currentDirectoryURL
                    onDismiss()
                    onPerformAction { NSWorkspace.shared.open(target) }
                } label: {
                    Image(nsImage: FavoriteFolderEntryIconCache.icon(for: currentDirectoryURL.path))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 20, height: 20)
                        .frame(width: 30, height: 30)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .dockMenuFocusAppearance()
                .help("在访达中打开「\(currentDirectoryName)」")
                .accessibilityLabel("在访达中打开 \(currentDirectoryName)")
            }

            DockNativeMenuSeparator(horizontalInset: 2, totalHeight: 7)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if entries == nil {
                        Text("正在读取文件夹…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)
                    } else if visibleEntries.isEmpty {
                        Text(normalizedQuery.isEmpty ? "文件夹为空" : "没有匹配的文件")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 28)
                    } else {
                        ForEach(visibleEntries) { entry in
                            entryRow(entry)
                        }
                    }
                }
                .padding(.trailing, 10)
            }
            .frame(height: listHeight)

            if visibleEntries.count > 10 {
                Label("共 \(visibleEntries.count) 项 · 滚动查看更多", systemImage: "chevron.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(width: 332)
        .padding(12)
        .task(id: currentDirectoryURL) {
            let targetURL = currentDirectoryURL
            let loaded = await Task.detached(priority: .userInitiated) {
                FavoriteFolderEntry.loadEntries(at: targetURL)
            }.value
            guard !Task.isCancelled else { return }
            entries = loaded
        }
    }

    private func entryRow(_ entry: FavoriteFolderEntry) -> some View {
        let highlighted = hoveredEntryID == entry.id
        return HStack(spacing: 4) {
            Button {
                hoveredEntryID = nil
                if entry.isSubfolder {
                    entries = nil
                    searchQuery = ""
                    subfolderStack.append(entry.url)
                } else {
                    let url = entry.url
                    onDismiss()
                    onPerformAction { NSWorkspace.shared.open(url) }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(nsImage: FavoriteFolderEntryIconCache.icon(for: entry.url.path))
                        .resizable()
                        .scaledToFit()
                        .frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.displayName)
                            .font(.system(size: 13.5))
                            .lineLimit(1)
                        if sortOrder == .dateModified, entry.modificationDate > .distantPast {
                            Text(Self.relativeFormatter.localizedString(for: entry.modificationDate, relativeTo: Date()))
                                .font(.system(size: 10.5))
                                .foregroundStyle(highlighted ? Color.white.opacity(0.82) : Color.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    if entry.isSubfolder && !highlighted {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                }
                .foregroundStyle(highlighted ? Color.white : Color.primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .dockMenuFocusAppearance()
            .onDrag {
                NSItemProvider(object: entry.url as NSURL)
            }

            if highlighted {
                HStack(spacing: 2) {
                    if entry.isSubfolder {
                        rowActionButton(symbol: "arrow.up.forward.square", helpText: "在访达中打开文件夹") {
                            let url = entry.url
                            onDismiss()
                            onPerformAction { NSWorkspace.shared.open(url) }
                        }
                    }
                    rowActionButton(symbol: "folder", helpText: "在访达中显示") {
                        let url = entry.url
                        onDismiss()
                        onPerformAction { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                }
                .foregroundStyle(Color.white)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if highlighted { RoundedRectangle(cornerRadius: 6).fill(Color.accentColor) }
        }
        .contentShape(Rectangle())
        .onHover { isHovered in
            if isHovered {
                hoveredEntryID = entry.id
            } else if hoveredEntryID == entry.id {
                hoveredEntryID = nil
            }
        }
    }

    private func rowActionButton(symbol: String, helpText: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
        .dockMenuFocusAppearance()
    }
}

private struct FolderPopoverSearchField: View {
    let placeholder: String
    @Binding var query: String
    let focusRequest: UUID?
    @FocusState private var isFocused: Bool

    @ViewBuilder
    var body: some View {
        if #available(macOS 13, *) {
            field.defaultFocus($isFocused, focusRequest != nil)
        } else {
            field
        }
    }

    private var field: some View {
        TextField(placeholder, text: $query)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .task(id: focusRequest) {
                guard focusRequest != nil else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                isFocused = true
            }
    }
}
