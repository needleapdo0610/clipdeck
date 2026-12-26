import Testing
@testable import ClipdeckCore

@Suite("Drawer key guard")
struct DrawerKeyGuardTests {
    @Test(arguments: [
        (true, false, true, true, false, true),
        (false, false, true, true, false, false),
        (true, true, true, true, false, false),
        (true, false, false, true, false, false),
        (true, false, true, false, false, false),
        (true, false, true, true, true, false)
    ])
    func guardConditions(window: Bool, modal: Bool, visible: Bool, key: Bool, foreign: Bool, expected: Bool) {
        #expect(DrawerKeyGuard.shouldHandle(eventWindowIsDrawer: window, modalActive: modal, drawerVisible: visible, drawerIsKey: key, foreignTextInputFocused: foreign) == expected)
    }
}
