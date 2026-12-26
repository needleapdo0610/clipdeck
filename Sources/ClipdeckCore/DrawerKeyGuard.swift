public enum DrawerKeyGuard {
    public static func shouldHandle(eventWindowIsDrawer: Bool, modalActive: Bool, drawerVisible: Bool, drawerIsKey: Bool, foreignTextInputFocused: Bool) -> Bool {
        eventWindowIsDrawer && !modalActive && drawerVisible && drawerIsKey && !foreignTextInputFocused
    }
}
