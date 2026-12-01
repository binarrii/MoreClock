import AppKit
import Darwin
import MoreClockKit
import Observation
import ServiceManagement

/// Spawns and communicates with the out-of-process `MoreClockSettings.app` helper over
/// anonymous pipes so the resident menu bar host never loads SwiftUI or MapKit.
@MainActor
final class SettingsProcessController {
    private static let selectedTabKey = "settingsSelectedTab"

    private let store: ClockStore
    private let languagePreferences: AppLanguagePreferences
    private let runningLanguage: String

    private var process: Process?
    private var channel: SettingsIPCChannel<SettingsToHostMessage, HostToSettingsMessage>?
    private var clocksObservationTask: Task<Void, Never>?
    private var lastPeerClocks: [ClockConfig]?

    init(store: ClockStore) {
        self.store = store
        let bundle = Bundle.main
        let development = bundle.developmentLocalization ?? "en"
        let supported = [development] + bundle.localizations
            .filter { $0 != "Base" && $0 != development }.sorted()
        self.languagePreferences = AppLanguagePreferences(
            domainName: bundle.bundleIdentifier ?? "com.skyviiew.MoreClock",
            supportedLanguages: supported
        )
        self.runningLanguage = bundle.preferredLocalizations.first ?? development
    }

    private var helperExecutableURL: URL {
        Bundle.main.bundleURL.appending(path: "Contents/Helpers/MoreClockSettings.app/Contents/MacOS/MoreClockSettings")
    }

    func showSettings() {
        if let process, process.isRunning, let channel {
            if let helperApp = NSRunningApplication(processIdentifier: process.processIdentifier) {
                NSApp.yieldActivation(to: helperApp)
            }
            channel.send(.activateWindow)
            return
        }

        if let stale = process {
            cleanup(for: stale)
        }

        var hostToHelper: [Int32] = [-1, -1]
        guard Darwin.pipe(&hostToHelper) == 0 else { return }

        var helperToHost: [Int32] = [-1, -1]
        guard Darwin.pipe(&helperToHost) == 0 else {
            Darwin.close(hostToHelper[0])
            Darwin.close(hostToHelper[1])
            return
        }

        // Prevent the helper from inheriting the host's kept pipe ends so EOF fires reliably.
        _ = fcntl(hostToHelper[1], F_SETFD, FD_CLOEXEC)
        _ = fcntl(helperToHost[0], F_SETFD, FD_CLOEXEC)

        let proc = Process()
        proc.executableURL = helperExecutableURL
        proc.arguments = ["-AppleLanguages", "(\(runningLanguage))"]
        proc.standardInput = FileHandle(fileDescriptor: hostToHelper[0], closeOnDealloc: false)
        proc.standardOutput = FileHandle(fileDescriptor: helperToHost[1], closeOnDealloc: false)
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] terminated in
            Task { @MainActor [weak self] in
                self?.cleanup(for: terminated)
            }
        }

        do {
            try proc.run()
        } catch {
            Darwin.close(hostToHelper[0])
            Darwin.close(hostToHelper[1])
            Darwin.close(helperToHost[0])
            Darwin.close(helperToHost[1])
            return
        }

        Darwin.close(hostToHelper[0])
        Darwin.close(helperToHost[1])

        let ipcChannel = SettingsIPCChannel<SettingsToHostMessage, HostToSettingsMessage>(
            readFD: helperToHost[0],
            writeFD: hostToHelper[1],
            onMessage: { [weak self, weak proc] message in
                guard let self, let proc, self.process === proc else { return }
                self.handle(message)
            },
            onDisconnect: { [weak self, weak proc] in
                guard let self, let proc else { return }
                self.cleanup(for: proc)
            }
        )

        self.process = proc
        self.channel = ipcChannel
        self.lastPeerClocks = store.clocks

        let store = self.store
        clocksObservationTask = Task { [weak self, store] in
            for await clocks in Observations({ store.clocks }) {
                guard !Task.isCancelled, let self else { break }
                guard clocks != self.lastPeerClocks else { continue }
                self.lastPeerClocks = clocks
                self.channel?.send(.clocksUpdated(clocks))
            }
        }
    }

    func terminateIfRunning() {
        let runningProcess = process
        process = nil
        clocksObservationTask?.cancel()
        clocksObservationTask = nil
        channel?.close()
        channel = nil
        lastPeerClocks = nil
        if let runningProcess, runningProcess.isRunning {
            runningProcess.terminate()
        }
    }

    private func handle(_ message: SettingsToHostMessage) {
        switch message {
        case .ready:
            if let pid = process?.processIdentifier,
               let helperApp = NSRunningApplication(processIdentifier: pid) {
                NSApp.yieldActivation(to: helperApp)
            }
            languagePreferences.refresh()
            let clocks = store.clocks
            lastPeerClocks = clocks
            let bootstrap = SettingsBootstrap(
                clocks: clocks,
                launchAtLogin: currentLaunchAtLoginState(),
                language: currentLanguageState(),
                selectedTabIndex: UserDefaults.standard.integer(forKey: Self.selectedTabKey),
                hostAppBundlePath: Bundle.main.bundleURL.path
            )
            channel?.send(.bootstrap(bootstrap))

        case .setClocks(let clocks):
            lastPeerClocks = clocks
            store.clocks = clocks

        case .setSelectedTab(let index):
            UserDefaults.standard.set(index, forKey: Self.selectedTabKey)

        case .setLaunchAtLogin(let enabled):
            var errorMessage: String?
            do {
                if enabled {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                errorMessage = String(localized: "Couldn’t change “Launch at login”: \(error.localizedDescription)")
            }
            channel?.send(.launchAtLoginUpdated(currentLaunchAtLoginState(errorMessage: errorMessage)))

        case .refreshSystemState:
            languagePreferences.refresh()
            channel?.send(.launchAtLoginUpdated(currentLaunchAtLoginState()))
            channel?.send(.languageUpdated(currentLanguageState()))

        case .selectLanguage(let code):
            _ = languagePreferences.select(code)
            channel?.send(.languageUpdated(currentLanguageState()))

        case .relaunchNow:
            Task { @MainActor [weak self] in
                do {
                    try await AppRelaunch.reopenSettings()
                } catch {
                    self?.channel?.send(.relaunchFailed(error.localizedDescription))
                }
            }

        case .quitHostApp:
            terminateIfRunning()
            NSApp.terminate(nil)
        }
    }

    private func cleanup(for proc: Process) {
        guard process === proc else { return }
        clocksObservationTask?.cancel()
        clocksObservationTask = nil
        channel?.close()
        channel = nil
        process = nil
        lastPeerClocks = nil
        malloc_zone_pressure_relief(nil, 0)
    }

    private func currentLaunchAtLoginState(errorMessage: String? = nil) -> LaunchAtLoginState {
        let status: LaunchAtLoginState.Status = switch SMAppService.mainApp.status {
        case .notRegistered: .notRegistered
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notFound: .notFound
        @unknown default: .notFound
        }
        return LaunchAtLoginState(status: status, errorMessage: errorMessage)
    }

    private func currentLanguageState() -> LanguageState {
        LanguageState(
            supportedLanguages: languagePreferences.supportedLanguages,
            selectedLanguage: languagePreferences.selectedLanguage,
            effectiveLanguage: languagePreferences.effectiveLanguage,
            runningLanguage: runningLanguage
        )
    }
}
