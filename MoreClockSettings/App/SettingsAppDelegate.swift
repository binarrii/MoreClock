import AppKit
import Darwin
import MoreClockKit

@MainActor
final class SettingsAppDelegate: NSObject, NSApplicationDelegate {
    private let readFD: Int32
    private let writeFD: Int32
    private var channel: SettingsIPCChannel<HostToSettingsMessage, SettingsToHostMessage>?
    private var session: SettingsSession?
    private var windowController: SettingsWindowController?
    private var isShuttingDown = false
    private var isQuittingHost = false

    init(readFD: Int32, writeFD: Int32) {
        self.readFD = readFD
        self.writeFD = writeFD
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = SettingsMainMenu.make()
        let channel = SettingsIPCChannel<HostToSettingsMessage, SettingsToHostMessage>(
            readFD: readFD,
            writeFD: writeFD,
            onMessage: { [weak self] message in
                self?.handle(message)
            },
            onDisconnect: { [weak self] in
                self?.shutdown()
            }
        )
        self.channel = channel
        channel.send(.ready)
    }

    func applicationWillTerminate(_ notification: Notification) {
        isShuttingDown = true
        windowController?.onClose = nil
        windowController = nil
        channel?.close()
        channel = nil
    }

    @objc func activateWindowAction(_ sender: Any?) {
        windowController?.show()
    }

    @objc func quitHostAndExit(_ sender: Any?) {
        guard !isShuttingDown, !isQuittingHost else { return }
        isQuittingHost = true
        channel?.send(.quitHostApp)
        // Allow the IPC channel's serial queue to flush `.quitHostApp` before closing FDs.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.shutdown()
        }
    }

    private func handle(_ message: HostToSettingsMessage) {
        guard !isShuttingDown else { return }
        switch message {
        case .bootstrap(let payload):
            windowController?.onClose = nil
            windowController?.close()
            let session = SettingsSession(bootstrap: payload) { [weak self] outgoing in
                self?.channel?.send(outgoing)
            }
            self.session = session
            let controller = SettingsWindowController(session: session)
            controller.onClose = { [weak self] in
                self?.shutdown()
            }
            self.windowController = controller
            controller.show()
        case .clocksUpdated(let clocks):
            session?.applyClocks(clocks)
        case .launchAtLoginUpdated(let state):
            session?.applyLaunchAtLogin(state)
        case .languageUpdated(let state):
            session?.applyLanguage(state)
        case .relaunchFailed(let message):
            session?.applyRelaunchFailed(message)
        case .activateWindow:
            windowController?.show()
        }
    }

    private func shutdown() {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        windowController?.onClose = nil
        windowController = nil
        channel?.close()
        channel = nil
        NSApp.terminate(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            Darwin.exit(0)
        }
    }
}
