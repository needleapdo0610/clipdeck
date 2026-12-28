import Testing
@testable import ClipdeckCore

@Suite("Drawer deletion")
struct DrawerDeletionTests {
    private func state(count: Int, selected: Int) -> DrawerState {
        var state = DrawerState()
        state.setItemsCount(count)
        state.select(index: selected)
        return state
    }

    @Test("Deleting the selected card selects the next card")
    func selectsNext() {
        var s = state(count: 5, selected: 2)
        let removed = s.removeItem(at: 2); #expect(removed)
        #expect(s.itemsCount == 4)
        #expect(s.selectedIndex == 2)
    }

    @Test("Deleting the last selected card selects the previous card")
    func lastCardSelectsPrevious() {
        var s = state(count: 3, selected: 2)
        let removed = s.removeItem(at: 2); #expect(removed)
        #expect(s.itemsCount == 2)
        #expect(s.selectedIndex == 1)
    }

    @Test("Deleting the only card clears the selection")
    func onlyCard() {
        var s = state(count: 1, selected: 0)
        let removed = s.removeItem(at: 0); #expect(removed)
        #expect(s.itemsCount == 0)
        #expect(s.selectedIndex == 0)
    }

    @Test("Deleting a card before the selection keeps the same card selected")
    func earlierCardKeepsSelection() {
        var s = state(count: 5, selected: 3)
        let removed = s.removeItem(at: 1); #expect(removed)
        #expect(s.selectedIndex == 2)
    }

    @Test("Deleting a card after the selection leaves the selection unchanged")
    func laterCardKeepsSelection() {
        var s = state(count: 5, selected: 1)
        let removed = s.removeItem(at: 4); #expect(removed)
        #expect(s.selectedIndex == 1)
    }

    @Test("Out-of-range removal is rejected")
    func outOfRange() {
        var s = state(count: 2, selected: 0)
        let removed = !s.removeItem(at: 2); #expect(removed)
        let removedAgain = !s.removeItem(at: -1); #expect(removedAgain)
        #expect(s.itemsCount == 2)
    }

    @Test("Repeated deletes walk through the list without a reload")
    func repeatedDeletes() {
        var ids = ["a", "b", "c", "d"]
        var s = state(count: ids.count, selected: 1)
        ids.remove(at: s.selectedIndex)
        s.removeItem(at: 1)
        #expect(ids == ["a", "c", "d"])
        #expect(ids[s.selectedIndex] == "c")
        ids.remove(at: s.selectedIndex)
        s.removeItem(at: s.selectedIndex)
        #expect(ids[s.selectedIndex] == "d")
        ids.remove(at: s.selectedIndex)
        s.removeItem(at: s.selectedIndex)
        #expect(ids == ["a"])
        #expect(s.selectedIndex == 0)
    }
}
