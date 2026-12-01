import Foundation
import MoreClockKit
import Observation

@MainActor
@Observable
final class SettingsSession {
    private(set) var clocks: [ClockConfig]
    private(set) var launchAtLogin: LaunchAtLoginState
    private(set) var language: LanguageState
    var relaunchError: String?
    private(set) var isRelaunching = false
    private(set) var selectedTabIndex: Int
    let hostAppBundlePath: String
    let hostBuildInfo: BuildInfo
    let hostAppName: String
    var showsRelaunchPrompt = false

    @ObservationIgnored private var awaitingLanguagePrompt = false
    @ObservationIgnored private var isApplyingRemoteUpdate = false
    @ObservationIgnored private let send: (SettingsToHostMessage) -> Void

    init(bootstrap: SettingsBootstrap, send: @escaping (SettingsToHostMessage) -> Void) {
        self.clocks = bootstrap.clocks
        self.launchAtLogin = bootstrap.launchAtLogin
        self.language = bootstrap.language
        self.selectedTabIndex = bootstrap.selectedTabIndex
        self.hostAppBundlePath = bootstrap.hostAppBundlePath
        let hostBundle = Bundle(path: bootstrap.hostAppBundlePath) ?? Bundle.main
        self.hostBuildInfo = BuildInfo(infoDictionary: hostBundle.infoDictionary ?? [:])
        self.hostAppName = (hostBundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? "MoreClock"
        self.send = send
    }

    func clock(id: UUID) -> ClockConfig? {
        clocks.first { $0.id == id }
    }

    @discardableResult
    func update(_ id: UUID, _ change: (inout ClockConfig) -> Void) -> Bool {
        guard let index = clocks.firstIndex(where: { $0.id == id }) else { return false }
        let previous = clocks
        change(&clocks[index])
        if clocks != previous, !isApplyingRemoteUpdate {
            send(.setClocks(clocks))
        }
        return true
    }

    @discardableResult
    func add(_ clock: ClockConfig = ClockConfig(timeZoneID: TimeZone.gmt.identifier)) -> ClockConfig {
        clocks.append(clock)
        if !isApplyingRemoteUpdate {
            send(.setClocks(clocks))
        }
        return clock
    }

    func remove(id: UUID) {
        let previous = clocks
        clocks.removeAll { $0.id == id }
        if clocks != previous, !isApplyingRemoteUpdate {
            send(.setClocks(clocks))
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        send(.setLaunchAtLogin(enabled))
    }

    func clearLaunchAtLoginError() {
        launchAtLogin.errorMessage = nil
    }

    func refreshSystemState() {
        send(.refreshSystemState)
    }

    func selectLanguage(_ code: String?) {
        guard code != language.selectedLanguage else { return }
        awaitingLanguagePrompt = true
        send(.selectLanguage(code))
    }

    func relaunchNow() {
        guard !isRelaunching else { return }
        isRelaunching = true
        send(.relaunchNow)
    }

    func setSelectedTab(_ index: Int) {
        guard selectedTabIndex != index else { return }
        selectedTabIndex = index
        send(.setSelectedTab(index))
    }

    func applyClocks(_ updated: [ClockConfig]) {
        guard clocks != updated else { return }
        isApplyingRemoteUpdate = true
        defer { isApplyingRemoteUpdate = false }
        clocks = updated
    }

    func applyLaunchAtLogin(_ state: LaunchAtLoginState) {
        isApplyingRemoteUpdate = true
        defer { isApplyingRemoteUpdate = false }
        launchAtLogin = state
    }

    func applyLanguage(_ state: LanguageState) {
        isApplyingRemoteUpdate = true
        defer { isApplyingRemoteUpdate = false }
        language = state
        if awaitingLanguagePrompt {
            awaitingLanguagePrompt = false
            showsRelaunchPrompt = state.requiresRelaunch
        }
    }

    func applyRelaunchFailed(_ message: String) {
        isApplyingRemoteUpdate = true
        defer { isApplyingRemoteUpdate = false }
        isRelaunching = false
        relaunchError = message
    }
}
