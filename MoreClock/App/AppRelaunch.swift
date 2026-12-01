import AppKit

/// Relaunch through Launch Services, so the new process receives macOS' language settings.
@MainActor
enum AppRelaunch {
    private static let settingsRequestKey = "reopenSettingsAfterLanguageChange"

    static func consumeSettingsRequest() -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: settingsRequestKey) else { return false }
        defaults.removeObject(forKey: settingsRequestKey)
        defaults.synchronize()
        return true
    }

    static func reopenSettings() async throws {
        let defaults = UserDefaults.standard
        // Sandboxed callers cannot pass launch arguments. Use a one-shot preference instead.
        defaults.set(true, forKey: settingsRequestKey)
        defaults.synchronize()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        } catch {
            defaults.removeObject(forKey: settingsRequestKey)
            defaults.synchronize()
            throw error // Keep the current process alive if launch fails.
        }
        NSApp.terminate(nil)
    }
}
