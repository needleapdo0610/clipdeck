import Foundation

public enum ClipKind: String, CaseIterable, Codable, Sendable {
    case text
    case code
    case link
    case color
    case image
    case file

    public var displayName: String {
        switch self {
        case .text: return "Text"
        case .code: return "Code"
        case .link: return "Link"
        case .color: return "Color"
        case .image: return "Image"
        case .file: return "File"
        }
    }

    /// Low-saturation Nord Frost accent hex for each content type.
    public var accentHex: String {
        switch self {
        case .link: return "#88C0D0"
        case .code: return "#D08770"
        case .file: return "#A3BE8C"
        case .color: return "#EBCB8B"
        case .image: return "#B48EAD"
        case .text: return "#81A1C1"
        }
    }

    public var symbolName: String {
        switch self {
        case .text: return "text.alignleft"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .link: return "link"
        case .color: return "paintpalette"
        case .image: return "photo"
        case .file: return "doc"
        }
    }
}

public struct ClipItem: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let kind: ClipKind
    public let contentHash: String
    public let textContent: String
    public let title: String
    public let subtitle: String
    public let urlHost: String?
    public let codeLanguage: String?
    public let colorHex: String?
    public let imagePath: String?
    public let thumbnailPath: String?
    public let filePaths: [String]
    public var ocrText: String?
    public let sourceAppName: String?
    public let sourceBundleID: String?
    public let byteSize: Int
    public let createdAt: Date
    public let updatedAt: Date
    public let useCount: Int
    public var pinboardIDs: [String]
    /// User-given label, separate from the generated `title`. Nil or empty means none.
    public var customTitle: String?
    public var keywords: [String]
    /// Formatting captured with text, link and code clips; nil when the source offered only plain text.
    public var rtfData: Data? = nil
    public var htmlData: String? = nil

    public init(
        id: String = UUID().uuidString,
        kind: ClipKind,
        contentHash: String,
        textContent: String,
        title: String,
        subtitle: String = "",
        urlHost: String? = nil,
        codeLanguage: String? = nil,
        colorHex: String? = nil,
        imagePath: String? = nil,
        thumbnailPath: String? = nil,
        filePaths: [String] = [],
        ocrText: String? = nil,
        sourceAppName: String? = nil,
        sourceBundleID: String? = nil,
        byteSize: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        useCount: Int = 1,
        pinboardIDs: [String] = [],
        customTitle: String? = nil,
        keywords: [String] = [],
        rtfData: Data? = nil,
        htmlData: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.contentHash = contentHash
        self.textContent = textContent
        self.title = title
        self.subtitle = subtitle
        self.urlHost = urlHost
        self.codeLanguage = codeLanguage
        self.colorHex = colorHex
        self.imagePath = imagePath
        self.thumbnailPath = thumbnailPath
        self.filePaths = filePaths
        self.ocrText = ocrText
        self.sourceAppName = sourceAppName
        self.sourceBundleID = sourceBundleID
        self.byteSize = byteSize
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.useCount = useCount
        self.pinboardIDs = pinboardIDs
        self.customTitle = customTitle
        self.keywords = keywords
        self.rtfData = rtfData
        self.htmlData = htmlData
    }

    public var isPinned: Bool {
        !pinboardIDs.isEmpty
    }

    public var hasRichFormatting: Bool { rtfData != nil || htmlData != nil }

    /// Text, code and links open the clip editor; colors open the color editor.
    public var isContentEditable: Bool {
        switch kind {
        case .text, .code, .link, .color: return true
        case .image, .file: return false
        }
    }

    public var badgeSymbolName: String { isGIF ? "play.rectangle" : kind.symbolName }

    public var badgeLabel: String {
        switch kind {
        case .code:
            if let lang = codeLanguage, !lang.isEmpty {
                return "CODE · \(lang.uppercased())"
            }
            return "CODE"
        default:
            return kind.displayName.uppercased()
        }
    }

    public var statsSummary: String {
        switch kind {
        case .image:
            if !subtitle.isEmpty { return subtitle }
            return Self.formatBytes(byteSize)
        case .file:
            if filePaths.count > 1 { return "\(filePaths.count) items" }
            return Self.formatBytes(byteSize)
        case .color:
            return sourceAppName ?? "Color token"
        case .link:
            return urlHost ?? "URL"
        case .code, .text:
            let lines = textContent.split(separator: "\n", omittingEmptySubsequences: false).count
            if lines > 1 {
                return "\(lines) lines · \(textContent.count) chars"
            }
            return "\(textContent.count) chars"
        }
    }

    public static func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        return String(format: "%.1f MB", kb / 1024.0)
    }

    public static func relativeTime(from date: Date, now: Date = Date()) -> String {
        let delta = max(0, Int(now.timeIntervalSince(date)))
        if delta < 10 { return "now" }
        if delta < 60 { return "\(delta)s" }
        if delta < 3600 { return "\(delta / 60)m" }
        if delta < 86400 { return "\(delta / 3600)h" }
        return "\(delta / 86400)d"
    }
}

public struct Pinboard: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public var name: String
    public var colorHex: String
    public var sortOrder: Int
    public var isLocked: Bool
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        colorHex: String = "#88C0D0",
        sortOrder: Int = 0,
        isLocked: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.sortOrder = sortOrder
        self.isLocked = isLocked
        self.createdAt = createdAt
    }
}

public enum DateRangeFilter: String, Codable, Equatable, CaseIterable, Sendable {
    case today, last7Days, last30Days, thisYear

    public var title: String {
        switch self {
        case .today: return "Today"
        case .last7Days: return "Last 7 Days"
        case .last30Days: return "Last 30 Days"
        case .thisYear: return "This Year"
        }
    }

    /// Clips updated at or after this date match the range.
    public func cutoffDate(from now: Date = Date()) -> Date {
        let calendar = Calendar.current
        switch self {
        case .today: return calendar.startOfDay(for: now)
        case .last7Days: return now.addingTimeInterval(-7 * 86_400)
        case .last30Days: return now.addingTimeInterval(-30 * 86_400)
        case .thisYear: return calendar.dateInterval(of: .year, for: now)?.start ?? calendar.startOfDay(for: now)
        }
    }
}

public struct ClipQuery: Equatable, Sendable {
    public var searchText: String
    public var kind: ClipKind?
    public var pinboardID: String?
    public var gifOnly: Bool
    public var limit: Int
    /// Combined with `kind`; a clip matches any of them.
    public var kinds: Set<ClipKind> = []
    public var sourceAppBundleIDs: Set<String> = []
    public var dateRange: DateRangeFilter? = nil
    /// Restricts results to clips saved in any of these pinboards.
    public var filterPinboardIDs: Set<String> = []
    /// Locked pinboards currently unlocked in memory; all other locked pinboards are centrally excluded.
    public var unlockedPinboardIDs: Set<String> = []

    public init(
        searchText: String = "",
        kind: ClipKind? = nil,
        pinboardID: String? = nil,
        gifOnly: Bool = false,
        limit: Int = 80
    ) {
        self.searchText = searchText
        self.kind = kind
        self.pinboardID = pinboardID
        self.gifOnly = gifOnly
        self.limit = limit
    }

    public var effectiveKinds: Set<ClipKind> {
        kinds.union(kind.map { [$0] } ?? [])
    }

    /// True when a search filter is set. The type tabs (`kind`, `gifOnly`) are browsing, not search filters.
    public var hasActiveFilters: Bool {
        !kinds.isEmpty || !sourceAppBundleIDs.isEmpty || dateRange != nil || !filterPinboardIDs.isEmpty
    }

    /// A query from All with search text or filters looks through history and every pinboard.
    public var isGlobalSearch: Bool {
        pinboardID == nil && (!searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasActiveFilters)
    }
}

public enum PasteDestination: String, Codable, Equatable, CaseIterable, Sendable {
    case directPaste, copyOnly
}

public enum QuickPasteModifier: String, Codable, Equatable, CaseIterable, Sendable {
    case command, option, control
}

public enum PlainTextModifier: String, Codable, Equatable, CaseIterable, Sendable {
    case shift, option, control
}

/// How long unpinned history is kept. Pinboard items are never pruned.
public enum RetentionPolicy: String, Codable, Equatable, CaseIterable, Sendable {
    case countLimit, oneDay, oneWeek, oneMonth, oneYear, forever

    public var title: String {
        switch self {
        case .countLimit: return "Count limit"
        case .oneDay: return "1 day"
        case .oneWeek: return "1 week"
        case .oneMonth: return "1 month"
        case .oneYear: return "1 year"
        case .forever: return "Forever"
        }
    }

    /// Maximum age of an unpinned clip; nil for policies that are not time-based.
    public var timeInterval: TimeInterval? {
        switch self {
        case .oneDay: return 86_400
        case .oneWeek: return 7 * 86_400
        case .oneMonth: return 30 * 86_400
        case .oneYear: return 365 * 86_400
        case .countLimit, .forever: return nil
        }
    }
}

public struct ClipdeckSettings: Codable, Equatable, Sendable {
    public var historyLimit: Int
    public var ignoredBundleIDs: [String]
    public var maskSecretsInPreview: Bool
    public var pastePlainTextByDefault: Bool
    public var launchAtLogin: Bool
    public var screenshot: ScreenshotSettings
    public var pasteDestination: PasteDestination = .directPaste
    public var cyclePinboardsOnRepeatShortcut: Bool = false
    public var drawerShortcut: CaptureShortcut = ClipdeckSettings.defaultDrawerShortcut
    public var quickPasteModifier: QuickPasteModifier = .command
    public var plainTextModifier: PlainTextModifier = .shift
    public var hideMenuBarIcon: Bool = false
    public var retentionPolicy: RetentionPolicy = .countLimit
    public var pasteQueueShortcut: CaptureShortcut = ClipdeckSettings.defaultPasteQueueShortcut
    public var fetchLinkPreviews: Bool = false
    public var ignoreConfidentialContent: Bool = true
    public var ignoreTransientContent: Bool = true
    public var hideDuringScreenSharing: Bool = false
    public var drawerHeight: Double?
    public var mcp: MCPAccessSettings = MCPAccessSettings()
    public var autoCheckUpdates: Bool = false

    public static let defaultsKey = "io.clipdeck.settings.v1"
    public static let defaultDrawerShortcut = CaptureShortcut(keyCode: drawerShortcutKeyCode, modifiers: drawerShortcutModifiers, displayString: "⇧⌘V")
    public static let defaultPasteQueueShortcut = CaptureShortcut(keyCode: 9, modifiers: 2816, displayString: "⌥⇧⌘V")

    public init(
        historyLimit: Int = 500,
        ignoredBundleIDs: [String] = PrivacyFilter.defaultIgnoredBundleIDs,
        maskSecretsInPreview: Bool = true,
        pastePlainTextByDefault: Bool = false,
        launchAtLogin: Bool = false,
        screenshot: ScreenshotSettings = .init()
    ) {
        self.historyLimit = max(50, min(5000, historyLimit))
        self.ignoredBundleIDs = ignoredBundleIDs
        self.maskSecretsInPreview = maskSecretsInPreview
        self.pastePlainTextByDefault = pastePlainTextByDefault
        self.launchAtLogin = launchAtLogin
        self.screenshot = screenshot
    }

    private enum CodingKeys: String, CodingKey {
        case historyLimit, ignoredBundleIDs, maskSecretsInPreview, pastePlainTextByDefault, launchAtLogin, screenshot
        case pasteDestination, cyclePinboardsOnRepeatShortcut, drawerShortcut, quickPasteModifier, plainTextModifier, hideMenuBarIcon
        case retentionPolicy, pasteQueueShortcut, fetchLinkPreviews, ignoreConfidentialContent, ignoreTransientContent, hideDuringScreenSharing, drawerHeight, mcp, autoCheckUpdates
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ClipdeckSettings()
        historyLimit = try values.decodeIfPresent(Int.self, forKey: .historyLimit) ?? defaults.historyLimit
        ignoredBundleIDs = try values.decodeIfPresent([String].self, forKey: .ignoredBundleIDs) ?? defaults.ignoredBundleIDs
        maskSecretsInPreview = try values.decodeIfPresent(Bool.self, forKey: .maskSecretsInPreview) ?? defaults.maskSecretsInPreview
        pastePlainTextByDefault = try values.decodeIfPresent(Bool.self, forKey: .pastePlainTextByDefault) ?? defaults.pastePlainTextByDefault
        launchAtLogin = try values.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        screenshot = try values.decodeIfPresent(ScreenshotSettings.self, forKey: .screenshot) ?? defaults.screenshot
        // An enum value written by a newer build falls back to its default instead of resetting every setting.
        pasteDestination = (try? values.decodeIfPresent(PasteDestination.self, forKey: .pasteDestination)) ?? defaults.pasteDestination
        cyclePinboardsOnRepeatShortcut = try values.decodeIfPresent(Bool.self, forKey: .cyclePinboardsOnRepeatShortcut) ?? defaults.cyclePinboardsOnRepeatShortcut
        drawerShortcut = try values.decodeIfPresent(CaptureShortcut.self, forKey: .drawerShortcut) ?? defaults.drawerShortcut
        quickPasteModifier = (try? values.decodeIfPresent(QuickPasteModifier.self, forKey: .quickPasteModifier)) ?? defaults.quickPasteModifier
        plainTextModifier = (try? values.decodeIfPresent(PlainTextModifier.self, forKey: .plainTextModifier)) ?? defaults.plainTextModifier
        hideMenuBarIcon = try values.decodeIfPresent(Bool.self, forKey: .hideMenuBarIcon) ?? defaults.hideMenuBarIcon
        retentionPolicy = (try? values.decodeIfPresent(RetentionPolicy.self, forKey: .retentionPolicy)) ?? defaults.retentionPolicy
        pasteQueueShortcut = try values.decodeIfPresent(CaptureShortcut.self, forKey: .pasteQueueShortcut) ?? defaults.pasteQueueShortcut
        fetchLinkPreviews = try values.decodeIfPresent(Bool.self, forKey: .fetchLinkPreviews) ?? defaults.fetchLinkPreviews
        ignoreConfidentialContent = try values.decodeIfPresent(Bool.self, forKey: .ignoreConfidentialContent) ?? defaults.ignoreConfidentialContent
        ignoreTransientContent = try values.decodeIfPresent(Bool.self, forKey: .ignoreTransientContent) ?? defaults.ignoreTransientContent
        hideDuringScreenSharing = try values.decodeIfPresent(Bool.self, forKey: .hideDuringScreenSharing) ?? defaults.hideDuringScreenSharing
        drawerHeight = try values.decodeIfPresent(Double.self, forKey: .drawerHeight)
        mcp = try values.decodeIfPresent(MCPAccessSettings.self, forKey: .mcp) ?? defaults.mcp
        autoCheckUpdates = try values.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? defaults.autoCheckUpdates
    }

    public var drawerShortcutConfig: DrawerShortcutConfig {
        DrawerShortcutConfig(quickPasteModifier: quickPasteModifier, plainTextModifier: plainTextModifier)
    }

    /// The menu bar icon may only be hidden while a global shortcut can still open the drawer.
    public static func canHideMenuBarIcon(drawerShortcut: CaptureShortcut) -> Bool {
        drawerShortcut.enabled
    }

    public static func load(from defaults: UserDefaults = .standard) -> ClipdeckSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(ClipdeckSettings.self, from: data) else {
            return ClipdeckSettings()
        }
        return decoded
    }

    /// Returns false when the settings could not be encoded, so callers can roll back and report it.
    @discardableResult
    public func save(
        to defaults: UserDefaults = .standard,
        encode: (ClipdeckSettings) throws -> Data = { try JSONEncoder().encode($0) }
    ) -> Bool {
        guard let data = try? encode(self) else { return false }
        defaults.set(data, forKey: Self.defaultsKey)
        return true
    }
}

public struct DrawerState: Equatable, Sendable {
    public var isVisible: Bool = false
    public var selectedIndex: Int = 0
    public var itemsCount: Int = 0
    public var activePinboardID: String? = nil
    public var activeKindFilter: ClipKind? = nil
    public var searchQuery: String = ""
    /// Clip ids in a multi-selection, in display order. One id or none means only `selectedIndex` is selected.
    public var selectedClipIDs: [String] = []
    /// Where ⇧-click and ⇧←/⇧→ ranges start.
    public var selectionAnchorIndex: Int? = nil

    public init() {}

    public var isMultiSelecting: Bool { selectedClipIDs.count > 1 }

    public mutating func setSingleSelection(index: Int, clipID: String) {
        select(index: index)
        selectedClipIDs = [clipID]
        selectionAnchorIndex = selectedIndex
    }

    /// ⌘-click: adds or removes a clip, starting from the card that was selected before.
    public mutating func toggleSelection(clipID: String, at index: Int, allIDs: [String]) {
        guard index >= 0, index < allIDs.count else { return }
        if !isMultiSelecting {
            selectedClipIDs = selectedIndex < allIDs.count ? [allIDs[selectedIndex]] : []
        }
        var chosen = Set(selectedClipIDs)
        if chosen.contains(clipID) {
            chosen.remove(clipID)
        } else {
            chosen.insert(clipID)
            selectedIndex = index
        }
        selectedClipIDs = allIDs.filter { chosen.contains($0) }
        let focusRemoved = selectedIndex >= allIDs.count || !chosen.contains(allIDs[selectedIndex])
        if focusRemoved, let last = selectedClipIDs.last, let lastIndex = allIDs.firstIndex(of: last) {
            selectedIndex = lastIndex
        }
        selectionAnchorIndex = selectedIndex
    }

    /// ⇧-click: selects every clip between the anchor and index. The anchor stays put.
    public mutating func selectRange(to index: Int, allIDs: [String]) {
        guard !allIDs.isEmpty else { return }
        let target = min(max(index, 0), allIDs.count - 1)
        let anchor = min(max((isMultiSelecting ? selectionAnchorIndex : nil) ?? selectedIndex, 0), allIDs.count - 1)
        selectedClipIDs = Array(allIDs[min(anchor, target)...max(anchor, target)])
        selectionAnchorIndex = anchor
        selectedIndex = target
    }

    /// ⇧← / ⇧→: grows or shrinks the range by moving its free end.
    public mutating func extendSelection(delta: Int, allIDs: [String]) {
        guard !allIDs.isEmpty else { return }
        selectRange(to: selectedIndex + delta, allIDs: allIDs)
    }

    public mutating func selectAll(allIDs: [String]) {
        selectedClipIDs = allIDs
        selectionAnchorIndex = allIDs.isEmpty ? nil : 0
    }

    public mutating func clearMultiSelection() {
        selectedClipIDs = []
        selectionAnchorIndex = nil
    }

    public mutating func open() {
        isVisible = true
        selectedIndex = itemsCount > 0 ? min(max(selectedIndex, 0), itemsCount - 1) : 0
    }

    public mutating func close() {
        isVisible = false
    }

    public mutating func setItemsCount(_ count: Int) {
        itemsCount = max(0, count)
        if itemsCount == 0 {
            selectedIndex = 0
        } else {
            selectedIndex = min(max(selectedIndex, 0), itemsCount - 1)
        }
    }

    @discardableResult
    public mutating func moveSelection(delta: Int) -> Int {
        guard itemsCount > 0 else {
            selectedIndex = 0
            return 0
        }
        selectedIndex = min(max(selectedIndex + delta, 0), itemsCount - 1)
        return selectedIndex
    }

    public mutating func select(index: Int) {
        guard itemsCount > 0 else {
            selectedIndex = 0
            return
        }
        selectedIndex = min(max(index, 0), itemsCount - 1)
    }

    /// Removes the item at removedIndex from the in-memory list.
    /// Deleting the selected card selects the card that slides into its place
    /// (the next one, or the previous one when the last card is deleted).
    /// Deleting a card before the selection keeps the same card selected.
    /// Returns false when the index is out of range.
    @discardableResult
    public mutating func removeItem(at removedIndex: Int) -> Bool {
        guard removedIndex >= 0, removedIndex < itemsCount else { return false }
        let previousSelected = selectedIndex
        itemsCount -= 1
        if itemsCount == 0 {
            selectedIndex = 0
        } else if removedIndex < previousSelected {
            selectedIndex = previousSelected - 1
        } else if removedIndex == previousSelected {
            selectedIndex = min(removedIndex, itemsCount - 1)
        } else {
            selectedIndex = min(previousSelected, itemsCount - 1)
        }
        return true
    }

    public mutating func selectFirst() {
        select(index: 0)
    }

    public mutating func selectLast() {
        select(index: itemsCount - 1)
    }

    /// Moves the active pinboard by delta through [All] + pinboardIDs, wrapping at both ends.
    /// An active pinboard that no longer exists counts as All. Returns the new pinboard; nil means All.
    @discardableResult
    public mutating func cyclePinboard(pinboardIDs: [String], delta: Int) -> String? {
        let order: [String?] = [nil] + pinboardIDs
        let current = order.firstIndex(of: activePinboardID) ?? 0
        let next = ((current + delta) % order.count + order.count) % order.count
        activePinboardID = order[next]
        selectedIndex = 0
        clearMultiSelection()
        return activePinboardID
    }

    public mutating func resetFilters() {
        searchQuery = ""
        activeKindFilter = nil
        activePinboardID = nil
        selectedIndex = 0
        clearMultiSelection()
    }
}

public enum ClipdeckPaths {
    public static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let dir = base.appendingPathComponent("Clipdeck", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var databaseURL: URL {
        if let override = ProcessInfo.processInfo.environment["CLIPDECK_DB_PATH"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return appSupportDirectory.appendingPathComponent("clipdeck.sqlite")
    }

    public static var mediaDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
