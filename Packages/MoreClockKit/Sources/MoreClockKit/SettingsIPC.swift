import Darwin
import Dispatch
import Foundation

public struct LaunchAtLoginState: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case notRegistered
        case enabled
        case requiresApproval
        case notFound
    }

    public var status: Status
    public var errorMessage: String?

    public init(status: Status, errorMessage: String? = nil) {
        self.status = status
        self.errorMessage = errorMessage
    }

    public var isEnabled: Bool { status == .enabled || status == .requiresApproval }
    public var needsApproval: Bool { status == .requiresApproval }
}

public struct LanguageState: Codable, Equatable, Sendable {
    public var supportedLanguages: [String]
    public var selectedLanguage: String?
    public var effectiveLanguage: String?
    public var runningLanguage: String

    public init(
        supportedLanguages: [String],
        selectedLanguage: String?,
        effectiveLanguage: String?,
        runningLanguage: String
    ) {
        self.supportedLanguages = supportedLanguages
        self.selectedLanguage = selectedLanguage
        self.effectiveLanguage = effectiveLanguage
        self.runningLanguage = runningLanguage
    }

    public var requiresRelaunch: Bool { effectiveLanguage != runningLanguage }
}

public struct SettingsBootstrap: Codable, Equatable, Sendable {
    public var clocks: [ClockConfig]
    public var launchAtLogin: LaunchAtLoginState
    public var language: LanguageState
    public var selectedTabIndex: Int
    public var hostAppBundlePath: String

    public init(
        clocks: [ClockConfig],
        launchAtLogin: LaunchAtLoginState,
        language: LanguageState,
        selectedTabIndex: Int,
        hostAppBundlePath: String
    ) {
        self.clocks = clocks
        self.launchAtLogin = launchAtLogin
        self.language = language
        self.selectedTabIndex = selectedTabIndex
        self.hostAppBundlePath = hostAppBundlePath
    }
}

public enum HostToSettingsMessage: Codable, Equatable, Sendable {
    case bootstrap(SettingsBootstrap)
    case clocksUpdated([ClockConfig])
    case launchAtLoginUpdated(LaunchAtLoginState)
    case languageUpdated(LanguageState)
    case relaunchFailed(String)
    case activateWindow
}

public enum SettingsToHostMessage: Codable, Equatable, Sendable {
    case ready
    case setClocks([ClockConfig])
    case setSelectedTab(Int)
    case setLaunchAtLogin(Bool)
    case refreshSystemState
    case selectLanguage(String?)
    case relaunchNow
    case quitHostApp
}

/// Bidirectional newline-delimited JSON pipe channel delivering incoming messages
/// and disconnect notifications in strict FIFO order on `@MainActor`.
public final class SettingsIPCChannel<Incoming: Codable & Sendable, Outgoing: Codable & Sendable>: Sendable {
    private enum Event: Sendable {
        case message(Incoming)
        case disconnected
    }

    private final class Core: @unchecked Sendable {
        private let readQueue = DispatchQueue(label: "com.skyviiew.MoreClock.ipc")
        private let writeQueue = DispatchQueue(label: "com.skyviiew.MoreClock.ipc.write")
        private let lock = NSLock()
        private var _isClosed = false

        // Accessed exclusively on `readQueue`.
        private var readFD: Int32
        private var readSource: (any DispatchSourceRead)?
        private var readCloseScheduled = false
        private var readBuffer = Data()
        private var scratchBuffer = [UInt8](repeating: 0, count: 16_384)
        private let decoder = JSONDecoder()
        private var didFinishStream = false
        private let continuation: AsyncStream<Event>.Continuation

        // Accessed exclusively on `writeQueue`.
        private var writeFD: Int32
        private let sharesFileDescriptor: Bool
        private let encoder = JSONEncoder()

        init(readFD: Int32, writeFD: Int32, continuation: AsyncStream<Event>.Continuation) {
            self.readFD = readFD
            self.writeFD = writeFD
            self.sharesFileDescriptor = (readFD >= 0 && readFD == writeFD)
            self.continuation = continuation

            if writeFD >= 0 {
                _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
            }
            if readFD >= 0 {
                let flags = fcntl(readFD, F_GETFL)
                if flags != -1 {
                    _ = fcntl(readFD, F_SETFL, flags | O_NONBLOCK)
                }
            }
        }

        var isClosed: Bool {
            lock.withLock { _isClosed }
        }

        func start() {
            readQueue.async { [self] in
                guard !isClosed, readFD >= 0 else { return }
                let fd = readFD
                let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: readQueue)
                readCloseScheduled = true
                source.setEventHandler { [weak self] in
                    self?.handleReadEventOnReadQueue()
                }
                source.setCancelHandler { [self] in
                    if sharesFileDescriptor {
                        readFD = -1
                        writeQueue.async { [self] in
                            closeWriteFDOnWriteQueue()
                        }
                    } else if readFD >= 0 {
                        Darwin.close(readFD)
                        readFD = -1
                    }
                }
                readSource = source
                source.resume()
            }
        }

        func send(_ message: Outgoing) {
            guard !isClosed else { return }
            writeQueue.async { [self] in
                guard writeFD >= 0 else { return }
                guard var payload = try? encoder.encode(message) else { return }
                payload.append(0x0A)
                writeAllOnWriteQueue(payload)
            }
        }

        /// Marks the channel closed once. Returns `true` on the first call, `false` thereafter.
        func markClosed() -> Bool {
            lock.withLock {
                if _isClosed { return false }
                _isClosed = true
                return true
            }
        }

        func close() {
            guard markClosed() else { return }
            readQueue.async { [self] in
                closeReadOnReadQueue()
            }
            if !sharesFileDescriptor {
                writeQueue.async { [self] in
                    closeWriteFDOnWriteQueue()
                }
            }
        }

        private func handleReadEventOnReadQueue() {
            guard !isClosed, readSource != nil, readFD >= 0 else { return }
            let fd = readFD

            while true {
                let bytesRead = scratchBuffer.withUnsafeMutableBytes { buffer in
                    Darwin.read(fd, buffer.baseAddress, buffer.count)
                }

                if bytesRead > 0 {
                    let searchStart = readBuffer.endIndex
                    readBuffer.append(contentsOf: scratchBuffer[0..<bytesRead])
                    drainFramesOnReadQueue(startingSearchAt: searchStart)
                } else if bytesRead == 0 {
                    handleDisconnectOnReadQueue()
                    return
                } else {
                    let err = errno
                    if err == EINTR {
                        continue
                    }
                    if err == EAGAIN || err == EWOULDBLOCK {
                        return
                    }
                    handleDisconnectOnReadQueue()
                    return
                }
            }
        }

        private func drainFramesOnReadQueue(startingSearchAt initialSearchStart: Data.Index) {
            var frameStart = readBuffer.startIndex
            var searchStart = initialSearchStart

            while searchStart < readBuffer.endIndex,
                  let newlineIndex = readBuffer[searchStart...].firstIndex(of: 0x0A) {
                let frame = readBuffer[frameStart..<newlineIndex]
                frameStart = readBuffer.index(after: newlineIndex)
                searchStart = frameStart

                if !frame.isEmpty, let decoded = try? decoder.decode(Incoming.self, from: frame) {
                    continuation.yield(.message(decoded))
                }
            }

            if frameStart > readBuffer.startIndex {
                if frameStart == readBuffer.endIndex {
                    readBuffer.removeAll(keepingCapacity: readBuffer.count <= 65_536)
                } else {
                    readBuffer = Data(readBuffer[frameStart...])
                }
            }
        }

        private func handleDisconnectOnReadQueue() {
            if let source = readSource {
                readSource = nil
                source.cancel()
            }
            finishStreamOnReadQueue(yieldDisconnect: true)
        }

        private func closeReadOnReadQueue() {
            if let source = readSource {
                readSource = nil
                source.cancel()
            } else if !readCloseScheduled && readFD >= 0 {
                readCloseScheduled = true
                if sharesFileDescriptor {
                    readFD = -1
                    writeQueue.async { [self] in
                        closeWriteFDOnWriteQueue()
                    }
                } else {
                    Darwin.close(readFD)
                    readFD = -1
                }
            }
            finishStreamOnReadQueue(yieldDisconnect: false)
        }

        private func finishStreamOnReadQueue(yieldDisconnect: Bool) {
            guard !didFinishStream else { return }
            didFinishStream = true
            if yieldDisconnect {
                continuation.yield(.disconnected)
            }
            continuation.finish()
        }

        private func writeAllOnWriteQueue(_ data: Data) {
            guard writeFD >= 0 else { return }
            data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var totalWritten = 0
                let count = rawBuffer.count
                while totalWritten < count {
                    let written = Darwin.write(writeFD, base.advanced(by: totalWritten), count - totalWritten)
                    if written > 0 {
                        totalWritten += written
                    } else if written == 0 {
                        return
                    } else {
                        let err = errno
                        if err == EINTR {
                            continue
                        }
                        if err == EPIPE || err == EBADF {
                            return
                        }
                        return
                    }
                }
            }
        }

        private func closeWriteFDOnWriteQueue() {
            if writeFD >= 0 {
                Darwin.close(writeFD)
                writeFD = -1
            }
        }
    }

    private let core: Core
    private let deliveryTask: Task<Void, Never>

    public init(
        readFD: Int32,
        writeFD: Int32,
        onMessage: @escaping @MainActor @Sendable (Incoming) -> Void,
        onDisconnect: @escaping @MainActor @Sendable () -> Void
    ) {
        let (stream, continuation) = AsyncStream<Event>.makeStream()
        let core = Core(readFD: readFD, writeFD: writeFD, continuation: continuation)
        self.core = core
        self.deliveryTask = Task { @MainActor [core] in
            for await event in stream {
                guard !core.isClosed else { break }
                switch event {
                case .message(let message):
                    onMessage(message)
                case .disconnected:
                    onDisconnect()
                }
            }
        }
        core.start()
    }

    deinit {
        close()
    }

    public func send(_ message: Outgoing) {
        core.send(message)
    }

    public func close() {
        deliveryTask.cancel()
        core.close()
    }
}
