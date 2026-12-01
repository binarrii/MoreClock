import AppKit
import MoreClockKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItems: StatusItemController?
    private var settingsController: SettingsProcessController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        UserDefaults.standard.removeObject(forKey: "lastRegisteredShortcutParameters")
        let store = ClockStore.shared
        settingsController = SettingsProcessController(store: store)
        statusItems = StatusItemController(store: store) { [weak self] in self?.showSettings() }

        // Show Settings when nothing else would show that the app is running: on the first
        // launch, or when every clock is hidden. An app without a Dock icon or a menu bar
        // item looks broken. Login-item launches stay quiet.
        let launchedKey = "hasLaunchedBefore"
        let isFirstLaunch = !UserDefaults.standard.bool(forKey: launchedKey)
        UserDefaults.standard.set(true, forKey: launchedKey)
        let nothingVisible = !store.clocks.contains(where: \.isEnabled)
        let wasRelaunchedForSettings = AppRelaunch.consumeSettingsRequest()
        if isFirstLaunch || wasRelaunchedForSettings || (nothingVisible && !Self.launchedAsLoginItem) {
            showSettings()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        settingsController?.terminateIfRunning()
    }

    /// Opening the app again from Finder or Spotlight shows Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    func showSettings() {
        settingsController?.showSettings()
    }

    @objc func showSettingsAction(_ sender: Any?) {
        showSettings()
    }

    private static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication
        else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
