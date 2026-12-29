import Foundation
import Testing
@testable import ClipdeckCore

private func clip(
    _ text: String,
    kind: ClipKind = .text,
    bundleID: String? = nil,
    appName: String? = nil,
    updatedAt: Date = Date()
) -> ClipItem {
    ClipItem(
        kind: kind,
        contentHash: ClipDraft.contentHash(forText: text + kind.rawValue),
        textContent: text,
        title: text,
        sourceAppName: appName,
        sourceBundleID: bundleID,
        byteSize: text.utf8.count,
        createdAt: updatedAt,
        updatedAt: updatedAt
    )
}

private func copy(in store: DatabaseStore, pinboard: String, matching text: String) throws -> ClipItem {
    try #require(try store.fetchClips(query: ClipQuery(pinboardID: pinboard)).first { $0.textContent == text })
}

@Suite("Batch 5: global search across history and pinboards (#23)")
struct GlobalSearchTests {
    @Test func searchFromAllIncludesHistoryAndPinboardOnlyItems() throws {
        let store = try DatabaseStore(path: ":memory:")
        let history = try store.insertOrBump(clip("alpha history note"))
        let saved = try store.insertOrBump(clip("alpha saved snippet"))
        let board = try store.createPinboard(name: "Saved")
        try store.assign(clipID: saved.id, toPinboard: board.id)
        try store.deleteClip(id: saved.id)
        let boardCopy = try copy(in: store, pinboard: board.id, matching: "alpha saved snippet")

        let results = try store.fetchClips(query: ClipQuery(searchText: "alpha"))
        #expect(Set(results.map(\.id)) == [history.id, boardCopy.id])
        #expect(results.first { $0.id == boardCopy.id }?.pinboardIDs == [board.id])
        // Browsing All without a search still lists history only.
        #expect(try store.fetchClips(query: ClipQuery()).map(\.id) == [history.id])
    }

    @Test func matchingCopiesCollapseIntoOneResultListingEveryPinboard() throws {
        let store = try DatabaseStore(path: ":memory:")
        let original = try store.insertOrBump(clip("shared snippet"))
        let first = try store.createPinboard(name: "First")
        let second = try store.createPinboard(name: "Second")
        try store.assign(clipID: original.id, toPinboard: first.id)
        try store.assign(clipID: original.id, toPinboard: second.id)
        let firstCopy = try copy(in: store, pinboard: first.id, matching: "shared snippet")
        let secondCopy = try copy(in: store, pinboard: second.id, matching: "shared snippet")

        for limit in [1, 80] {
            let results = try store.fetchClips(query: ClipQuery(searchText: "shared", limit: limit))
            #expect(results.count == 1)
            let result = try #require(results.first)
            #expect([firstCopy.id, secondCopy.id].contains(result.id), "a pinboard copy is preferred over history")
            #expect(Set(result.pinboardIDs) == [first.id, second.id])
        }

        // Removing a merged result from a pinboard removes that pinboard's own copy.
        let merged = try #require(try store.fetchClips(query: ClipQuery(searchText: "shared")).first)
        let otherBoard = merged.id == firstCopy.id ? second.id : first.id
        try store.remove(clipID: merged.id, fromPinboard: otherBoard)
        #expect(try store.fetchClips(query: ClipQuery(pinboardID: otherBoard)).isEmpty)
        #expect(try store.getClip(id: merged.id) != nil)
    }

    @Test func searchInsideAPinboardStaysInThatPinboard() throws {
        let store = try DatabaseStore(path: ":memory:")
        let original = try store.insertOrBump(clip("shared snippet"))
        _ = try store.insertOrBump(clip("shared history only"))
        let first = try store.createPinboard(name: "First")
        let second = try store.createPinboard(name: "Second")
        try store.assign(clipID: original.id, toPinboard: first.id)
        try store.assign(clipID: original.id, toPinboard: second.id)
        let firstCopy = try copy(in: store, pinboard: first.id, matching: "shared snippet")

        let results = try store.fetchClips(query: ClipQuery(searchText: "shared", pinboardID: first.id))
        #expect(results.map(\.id) == [firstCopy.id])
        #expect(results.first?.pinboardIDs == [first.id])
    }

    @Test func chineseQueriesFindPinboardItemsFromAll() throws {
        let store = try DatabaseStore(path: ":memory:")
        let saved = try store.insertOrBump(clip("週會會議記錄"))
        let board = try store.createPinboard(name: "筆記")
        try store.assign(clipID: saved.id, toPinboard: board.id)
        try store.deleteClip(id: saved.id)
        let boardCopy = try copy(in: store, pinboard: board.id, matching: "週會會議記錄")
        try store.setLabels(clipID: boardCopy.id, customTitle: nil, keywords: ["部署流程"])

        #expect(try store.fetchClips(query: ClipQuery(searchText: "週會")).map(\.id) == [boardCopy.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "記錄")).map(\.id) == [boardCopy.id])
        #expect(try store.fetchClips(query: ClipQuery(searchText: "流程")).map(\.id) == [boardCopy.id])
    }
}

@Suite("Batch 5: combined search filters (#24)")
struct CombinedFilterTests {
    private struct Fixture {
        let store: DatabaseStore
        let recentCode: ClipItem
        let recentNote: ClipItem
        let olderLink: ClipItem
        let oldCode: ClipItem
    }

    private func fixture() throws -> Fixture {
        let store = try DatabaseStore(path: ":memory:")
        let now = Date()
        let xcode = (bundle: "com.apple.dt.Xcode", name: "Xcode")
        let notes = (bundle: "com.apple.Notes", name: "Notes")
        return Fixture(
            store: store,
            recentCode: try store.insertOrBump(clip("deploy script", kind: .code, bundleID: xcode.bundle, appName: xcode.name, updatedAt: now.addingTimeInterval(-60))),
            recentNote: try store.insertOrBump(clip("deploy notes", bundleID: notes.bundle, appName: notes.name, updatedAt: now.addingTimeInterval(-120))),
            olderLink: try store.insertOrBump(clip("deploy https://example.com", kind: .link, bundleID: xcode.bundle, appName: xcode.name, updatedAt: now.addingTimeInterval(-10 * 86_400))),
            oldCode: try store.insertOrBump(clip("deploy legacy code", kind: .code, bundleID: notes.bundle, appName: notes.name, updatedAt: now.addingTimeInterval(-40 * 86_400)))
        )
    }

    private func ids(_ store: DatabaseStore, _ query: ClipQuery) throws -> Set<String> {
        Set(try store.fetchClips(query: query).map(\.id))
    }

    @Test func filtersCombineWithFullTextSearch() throws {
        let f = try fixture()
        var query = ClipQuery(searchText: "deploy")
        query.kinds = [.code, .link]
        #expect(try ids(f.store, query) == [f.recentCode.id, f.olderLink.id, f.oldCode.id])
        query.sourceAppBundleIDs = ["com.apple.dt.Xcode"]
        #expect(try ids(f.store, query) == [f.recentCode.id, f.olderLink.id])
        query.dateRange = .last7Days
        #expect(try ids(f.store, query) == [f.recentCode.id])
    }

    @Test func filtersCombineWithLikeSearch() throws {
        let f = try fixture()
        // "eploy" is not a word prefix, so full-text search finds nothing and LIKE runs.
        var query = ClipQuery(searchText: "eploy")
        #expect(try ids(f.store, query).count == 4)
        query.kinds = [.code]
        query.dateRange = .last30Days
        #expect(try ids(f.store, query) == [f.recentCode.id])
        query.dateRange = .thisYear
        query.sourceAppBundleIDs = ["com.apple.Notes"]
        let expected: Set<String> = f.oldCode.updatedAt >= DateRangeFilter.thisYear.cutoffDate() ? [f.oldCode.id] : []
        #expect(try ids(f.store, query) == expected)
    }

    @Test func filtersCombineWithLabelMatches() throws {
        let f = try fixture()
        try f.store.setLabels(clipID: f.recentCode.id, customTitle: nil, keywords: ["部署"])
        try f.store.setLabels(clipID: f.oldCode.id, customTitle: nil, keywords: ["部署"])
        try f.store.setLabels(clipID: f.recentNote.id, customTitle: "部署筆記", keywords: [])
        var query = ClipQuery(searchText: "部署")
        #expect(try ids(f.store, query) == [f.recentCode.id, f.oldCode.id, f.recentNote.id])
        query.kinds = [.code]
        query.dateRange = .today
        #expect(try ids(f.store, query) == [f.recentCode.id])
    }

    @Test func filtersWorkWithoutSearchTextAndCombineWithTheTypeTab() throws {
        let f = try fixture()
        var query = ClipQuery(kind: .text)
        query.kinds = [.link]
        #expect(query.hasActiveFilters)
        #expect(query.effectiveKinds == [.text, .link])
        #expect(try ids(f.store, query) == [f.recentNote.id, f.olderLink.id])
        #expect(!ClipQuery(kind: .code, gifOnly: true).hasActiveFilters)
    }

    @Test func pinboardFilterKeepsOnlyClipsSavedThere() throws {
        let f = try fixture()
        let board = try f.store.createPinboard(name: "Ops")
        let other = try f.store.createPinboard(name: "Other")
        try f.store.assign(clipID: f.recentNote.id, toPinboard: board.id)
        try f.store.assign(clipID: f.oldCode.id, toPinboard: other.id)
        let noteCopy = try copy(in: f.store, pinboard: board.id, matching: "deploy notes")
        var query = ClipQuery(searchText: "deploy")
        query.filterPinboardIDs = [board.id]
        #expect(try ids(f.store, query) == [noteCopy.id])
        query.filterPinboardIDs = [board.id, other.id]
        query.kinds = [.code]
        #expect(try ids(f.store, query) == [try copy(in: f.store, pinboard: other.id, matching: "deploy legacy code").id])
    }

    @Test func distinctSourceAppsListsEachAppOnceNewestFirst() throws {
        let f = try fixture()
        let apps = try f.store.distinctSourceApps()
        #expect(apps.map(\.bundleID) == ["com.apple.dt.Xcode", "com.apple.Notes"])
        #expect(apps.map(\.name) == ["Xcode", "Notes"])
    }

    @Test func dateRangeCutoffs() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 14)))
        #expect(DateRangeFilter.today.cutoffDate(from: now) == calendar.startOfDay(for: now))
        #expect(DateRangeFilter.last7Days.cutoffDate(from: now) == now.addingTimeInterval(-7 * 86_400))
        #expect(DateRangeFilter.last30Days.cutoffDate(from: now) == now.addingTimeInterval(-30 * 86_400))
        #expect(DateRangeFilter.thisYear.cutoffDate(from: now) == calendar.date(from: DateComponents(year: 2026, month: 1, day: 1)))
    }
}

@Suite("Batch 5: suggested filters and ranking (#25)")
struct SearchSuggestionTests {
    private let apps: [(bundleID: String, name: String)] = [
        ("com.apple.dt.Xcode", "Xcode"),
        ("com.google.Chrome", "Google Chrome")
    ]

    @Test func typeKeywordsSuggestKinds() {
        #expect(SearchSuggestions.suggest(for: "cod", availableApps: []) == [.kind(.code)])
        #expect(SearchSuggestions.suggest(for: "co", availableApps: []) == [.kind(.code), .kind(.color)])
        #expect(SearchSuggestions.suggest(for: "URL", availableApps: []) == [.kind(.link)])
        #expect(SearchSuggestions.suggest(for: "gif", availableApps: []) == [.kind(.image)])
        #expect(SearchSuggestions.suggest(for: "c", availableApps: []).isEmpty)
        #expect(SearchSuggestions.suggest(for: "zzz", availableApps: apps).isEmpty)
    }

    @Test func dateKeywordsSuggestRangesInEnglishAndChinese() {
        #expect(SearchSuggestions.suggest(for: "tod", availableApps: []) == [.dateRange(.today)])
        #expect(SearchSuggestions.suggest(for: "week", availableApps: []) == [.dateRange(.last7Days)])
        #expect(SearchSuggestions.suggest(for: "month", availableApps: []) == [.dateRange(.last30Days)])
        #expect(SearchSuggestions.suggest(for: "year", availableApps: []) == [.dateRange(.thisYear)])
        #expect(SearchSuggestions.suggest(for: "今天", availableApps: []) == [.dateRange(.today)])
        #expect(SearchSuggestions.suggest(for: "本週", availableApps: []) == [.dateRange(.last7Days)])
        #expect(SearchSuggestions.suggest(for: "本月", availableApps: []) == [.dateRange(.last30Days)])
    }

    @Test func appNamesAndBundleIDsSuggestSourceApps() {
        #expect(SearchSuggestions.suggest(for: "xc", availableApps: apps) == [.sourceApp(bundleID: "com.apple.dt.Xcode", name: "Xcode")])
        #expect(SearchSuggestions.suggest(for: "chrome", availableApps: apps) == [.sourceApp(bundleID: "com.google.Chrome", name: "Google Chrome")])
        #expect(SearchSuggestions.suggest(for: "google", availableApps: apps) == [.sourceApp(bundleID: "com.google.Chrome", name: "Google Chrome")])
    }

    @Test func rankingPutsLabelMatchesFirstThenContentThenRecency() {
        let base = Date(timeIntervalSince1970: 1_000_000)
        func item(_ text: String, title: String? = nil, keywords: [String] = [], age: Double) -> ClipItem {
            ClipItem(
                kind: .text, contentHash: text, textContent: text, title: text,
                createdAt: base.addingTimeInterval(-age), updatedAt: base.addingTimeInterval(-age),
                customTitle: title, keywords: keywords
            )
        }
        let exactLabel = item("unrelated body", title: "Deploy", age: 500)
        let prefixLabel = item("other body", keywords: ["deployment"], age: 400)
        let contentPrefix = item("deploy now", age: 300)
        let newerContains = item("we deploy today", age: 10)
        let olderContains = item("they deploy later", age: 200)
        let ocrOnly = item("no visible match", age: 1)

        let ranked = SearchSuggestions.rank([ocrOnly, olderContains, newerContains, contentPrefix, prefixLabel, exactLabel], query: "deploy")
        #expect(ranked.map(\.textContent) == [exactLabel, prefixLabel, contentPrefix, newerContains, olderContains, ocrOnly].map(\.textContent))
        #expect(SearchSuggestions.rank([olderContains, newerContains], query: "  ").map(\.textContent) == [olderContains.textContent, newerContains.textContent])
    }
}

@Suite("Batch 5: keyboard search flow (#27, #26)")
struct SearchShortcutTests {
    private func action(_ keyCode: UInt16, command: Bool = false, shift: Bool = false, marked: Bool = false, editing: Bool = false) -> DrawerShortcut {
        ShortcutDispatcher.action(
            keyCode: keyCode, command: command, shift: shift,
            context: ShortcutContext(searchIsEmpty: false, searchIsEditing: editing, hasMarkedText: marked)
        )
    }

    @Test func commandFFocusesSearchUnlessComposing() {
        #expect(action(3, command: true) == .focusSearch)
        #expect(action(3, command: true, editing: true) == .focusSearch)
        #expect(action(3, command: true, marked: true, editing: true) == .none)
        #expect(action(3, command: true, shift: true) == .none)
    }

    @Test func tabTogglesSearchFocusUnlessComposing() {
        #expect(action(48) == .toggleSearchFocus)
        #expect(action(48, editing: true) == .toggleSearchFocus)
        #expect(action(48, marked: true, editing: true) == .none)
        #expect(action(48, shift: true) == .none)
        #expect(action(48, command: true) == .none)
    }

    @Test func commandGJumpsToTheOriginalList() {
        #expect(action(5, command: true) == .jumpToOriginal)
        #expect(action(5, command: true, marked: true, editing: true) == .none)
        #expect(action(5) == .none)
    }
}

@Suite("Batch 5: jump to original location (#26)")
struct LocateClipTests {
    @Test func locatesHistoryClipsBeyondTheDefaultFetchLimit() throws {
        let store = try DatabaseStore(path: ":memory:")
        let base = Date()
        var inserted: [ClipItem] = []
        for i in 0..<120 {
            inserted.append(try store.insertOrBump(clip("history item \(i)", updatedAt: base.addingTimeInterval(Double(i)))))
        }
        let oldest = inserted[0]
        #expect(!(try store.fetchClips(query: ClipQuery()).map(\.id).contains(oldest.id)))

        let location = try #require(try store.locateClip(id: oldest.id, inPinboard: nil))
        #expect(location.pinboardID == nil)
        #expect(location.position == 119)
        #expect(try store.fetchClips(query: ClipQuery(limit: max(80, location.position + 20)))[location.position].id == oldest.id)
        #expect(try store.locateClip(id: inserted[119].id, inPinboard: nil)?.position == 0)
    }

    @Test func locatesPinboardCopiesInTheirPinboard() throws {
        let store = try DatabaseStore(path: ":memory:")
        let first = try store.insertOrBump(clip("first saved"))
        let second = try store.insertOrBump(clip("second saved"))
        let board = try store.createPinboard(name: "Saved")
        let other = try store.createPinboard(name: "Other")
        try store.assign(clipID: first.id, toPinboard: board.id)
        try store.assign(clipID: second.id, toPinboard: board.id)
        try store.assign(clipID: first.id, toPinboard: other.id)
        let firstCopy = try copy(in: store, pinboard: board.id, matching: "first saved")

        let location = try #require(try store.locateClip(id: firstCopy.id, inPinboard: nil))
        #expect(location.pinboardID == board.id)
        #expect(location.position == 1)
        #expect(try store.locateClip(id: firstCopy.id, inPinboard: board.id)?.position == 1)
        // A pinboard that does not hold this copy falls back to the one that does.
        #expect(try store.locateClip(id: firstCopy.id, inPinboard: other.id)?.pinboardID == board.id)
    }

    @Test func deletedClipsCannotBeLocated() throws {
        let store = try DatabaseStore(path: ":memory:")
        let item = try store.insertOrBump(clip("soon gone"))
        try store.deleteClip(id: item.id)
        #expect(try store.locateClip(id: item.id, inPinboard: nil) == nil)
        #expect(try store.locateClip(id: "missing", inPinboard: "missing-board") == nil)
    }
}
