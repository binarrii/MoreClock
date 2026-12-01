import Darwin
import Foundation
import Testing
@testable import MoreClockKit

@Suite("Settings IPC protocol and channel")
@MainActor
struct SettingsIPCTests {
    @MainActor
    private final class OnceFlag {
        private var fired = false
        func fire() -> Bool {
            if fired { return false }
            fired = true
            return true
        }
    }

    @MainActor
    private final class EventCollector<Message: Equatable & Sendable> {
        var events: [Event] = []
        var messages: [Message] = []
        var disconnectCount = 0
        private var waiters: [@MainActor () -> Void] = []

        enum Event: Equatable {
            case message(Message)
            case disconnected
        }

        func record(_ message: Message) {
            MainActor.assertIsolated()
            messages.append(message)
            events.append(.message(message))
            notifyWaiters()
        }

        func recordDisconnect() {
            MainActor.assertIsolated()
            disconnectCount += 1
            events.append(.disconnected)
            notifyWaiters()
        }

        private func notifyWaiters() {
            let current = waiters
            waiters.removeAll()
            for waiter in current {
                waiter()
            }
        }

        func waitUntil(
            timeoutSeconds: Double = 5.0,
            _ predicate: @escaping @MainActor () -> Bool
        ) async -> Bool {
            if predicate() { return true }
            let deadline = ContinuousClock.now + .seconds(timeoutSeconds)
            while !predicate() {
                if ContinuousClock.now >= deadline { return false }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let flag = OnceFlag()
                    let resumeOnce: @MainActor () -> Void = {
                        if flag.fire() {
                            continuation.resume()
                        }
                    }
                    waiters.append(resumeOnce)
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(50))
                        resumeOnce()
                    }
                }
            }
            return true
        }
    }

    private func makePipe() throws -> (readFD: Int32, writeFD: Int32) {
        var fds: [Int32] = [-1, -1]
        let result = Darwin.pipe(&fds)
        try #require(result == 0, "Darwin.pipe() failed with errno \(errno)")
        return (fds[0], fds[1])
    }

    private func makeChannelPair() throws -> (
        host: SettingsIPCChannel<SettingsToHostMessage, HostToSettingsMessage>,
        settings: SettingsIPCChannel<HostToSettingsMessage, SettingsToHostMessage>,
        hostEvents: EventCollector<SettingsToHostMessage>,
        settingsEvents: EventCollector<HostToSettingsMessage>
    ) {
        let hostToSettings = try makePipe()
        let settingsToHost = try makePipe()

        let hostEvents = EventCollector<SettingsToHostMessage>()
        let settingsEvents = EventCollector<HostToSettingsMessage>()

        let host = SettingsIPCChannel<SettingsToHostMessage, HostToSettingsMessage>(
            readFD: settingsToHost.readFD,
            writeFD: hostToSettings.writeFD,
            onMessage: { hostEvents.record($0) },
            onDisconnect: { hostEvents.recordDisconnect() }
        )

        let settings = SettingsIPCChannel<HostToSettingsMessage, SettingsToHostMessage>(
            readFD: hostToSettings.readFD,
            writeFD: settingsToHost.writeFD,
            onMessage: { settingsEvents.record($0) },
            onDisconnect: { settingsEvents.recordDisconnect() }
        )

        return (host, settings, hostEvents, settingsEvents)
    }

    private func makeSampleClocks(count: Int) -> [ClockConfig] {
        let zones = ["Asia/Tokyo", "America/New_York", "Europe/London", "GMT+0530", nil]
        let displays = DateDisplay.allCases
        return (0..<count).map { index in
            ClockConfig(
                id: UUID(),
                name: "Clock #\(index) — " + String(repeating: "TokyoOffice", count: 8),
                timeZoneID: zones[index % zones.count],
                placeName: index.isMultiple(of: 2) ? "Place \(index)" : nil,
                prefix: index.isMultiple(of: 3) ? "🇯🇵" : "C\(index)",
                showSeconds: index.isMultiple(of: 2),
                dateDisplay: displays[index % displays.count],
                isBold: index.isMultiple(of: 3),
                isEnabled: !index.isMultiple(of: 5)
            )
        }
    }

    @Test func modelComputedPropertiesAndCodableRoundTrip() throws {
        let notRegistered = LaunchAtLoginState(status: .notRegistered)
        #expect(!notRegistered.isEnabled)
        #expect(!notRegistered.needsApproval)
        #expect(notRegistered.errorMessage == nil)

        let enabled = LaunchAtLoginState(status: .enabled)
        #expect(enabled.isEnabled)
        #expect(!enabled.needsApproval)

        let approval = LaunchAtLoginState(status: .requiresApproval, errorMessage: "Needs approval")
        #expect(approval.isEnabled)
        #expect(approval.needsApproval)
        #expect(approval.errorMessage == "Needs approval")

        let notFound = LaunchAtLoginState(status: .notFound)
        #expect(!notFound.isEnabled)
        #expect(!notFound.needsApproval)

        let sameLanguage = LanguageState(
            supportedLanguages: ["en", "fr", "ja"],
            selectedLanguage: "en",
            effectiveLanguage: "en",
            runningLanguage: "en"
        )
        #expect(!sameLanguage.requiresRelaunch)

        let changedLanguage = LanguageState(
            supportedLanguages: ["en", "fr", "ja"],
            selectedLanguage: "fr",
            effectiveLanguage: "fr",
            runningLanguage: "en"
        )
        #expect(changedLanguage.requiresRelaunch)

        let systemLanguage = LanguageState(
            supportedLanguages: ["en", "fr"],
            selectedLanguage: nil,
            effectiveLanguage: nil,
            runningLanguage: "en"
        )
        #expect(systemLanguage.requiresRelaunch)

        let bootstrap = SettingsBootstrap(
            clocks: makeSampleClocks(count: 3),
            launchAtLogin: approval,
            language: changedLanguage,
            selectedTabIndex: 1,
            hostAppBundlePath: "/Applications/MoreClock.app"
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        let hostMessages: [HostToSettingsMessage] = [
            .bootstrap(bootstrap),
            .clocksUpdated(bootstrap.clocks),
            .launchAtLoginUpdated(enabled),
            .languageUpdated(sameLanguage),
            .relaunchFailed("Launch failed"),
            .activateWindow,
        ]
        for msg in hostMessages {
            let encoded = try encoder.encode(msg)
            let decoded = try decoder.decode(HostToSettingsMessage.self, from: encoded)
            #expect(decoded == msg)
        }

        let settingsMessages: [SettingsToHostMessage] = [
            .ready,
            .setClocks(bootstrap.clocks),
            .setSelectedTab(2),
            .setLaunchAtLogin(true),
            .refreshSystemState,
            .selectLanguage("fr"),
            .selectLanguage(nil),
            .relaunchNow,
            .quitHostApp,
        ]
        for msg in settingsMessages {
            let encoded = try encoder.encode(msg)
            let decoded = try decoder.decode(SettingsToHostMessage.self, from: encoded)
            #expect(decoded == msg)
        }
    }

    @Test func bidirectionalCommunicationOverPipes() async throws {
        let (host, settings, hostEvents, settingsEvents) = try makeChannelPair()
        defer {
            host.close()
            settings.close()
        }

        let bootstrap = SettingsBootstrap(
            clocks: makeSampleClocks(count: 4),
            launchAtLogin: LaunchAtLoginState(status: .enabled),
            language: LanguageState(
                supportedLanguages: ["en", "fr", "de"],
                selectedLanguage: nil,
                effectiveLanguage: "en",
                runningLanguage: "en"
            ),
            selectedTabIndex: 1,
            hostAppBundlePath: "/Applications/MoreClock.app"
        )

        settings.send(.ready)
        #expect(await hostEvents.waitUntil { hostEvents.messages.count == 1 })
        #expect(hostEvents.messages == [.ready])

        let expectedToSettings: [HostToSettingsMessage] = [
            .bootstrap(bootstrap),
            .launchAtLoginUpdated(LaunchAtLoginState(status: .requiresApproval, errorMessage: "Check System Settings")),
            .languageUpdated(LanguageState(
                supportedLanguages: ["en", "fr", "de"],
                selectedLanguage: "fr",
                effectiveLanguage: "fr",
                runningLanguage: "en"
            )),
            .relaunchFailed("Could not relaunch"),
            .activateWindow,
        ]
        for message in expectedToSettings {
            host.send(message)
        }

        let expectedToHost: [SettingsToHostMessage] = [
            .setSelectedTab(2),
            .setLaunchAtLogin(false),
            .refreshSystemState,
            .selectLanguage("de"),
            .selectLanguage(nil),
            .relaunchNow,
            .quitHostApp,
        ]
        for message in expectedToHost {
            settings.send(message)
        }

        #expect(await settingsEvents.waitUntil { settingsEvents.messages.count == expectedToSettings.count })
        #expect(await hostEvents.waitUntil { hostEvents.messages.count == 1 + expectedToHost.count })

        #expect(settingsEvents.messages == expectedToSettings)
        #expect(hostEvents.messages == [.ready] + expectedToHost)
        #expect(hostEvents.disconnectCount == 0)
        #expect(settingsEvents.disconnectCount == 0)
    }

    @Test func largePayloadsAndStrictFIFOOrdering() async throws {
        let (host, settings, hostEvents, settingsEvents) = try makeChannelPair()
        defer {
            host.close()
            settings.close()
        }

        // > 100 KB payload exceeding both the 16 KB read buffer and typical 64 KB pipe buffer.
        let largeClocksA = makeSampleClocks(count: 500)
        let largeClocksB = makeSampleClocks(count: 500)
        let encodedSize = try JSONEncoder().encode(HostToSettingsMessage.clocksUpdated(largeClocksA)).count
        #expect(encodedSize > 100_000)

        // Send large payloads in both directions simultaneously to verify no bidirectional pipe deadlock.
        host.send(.clocksUpdated(largeClocksA))
        settings.send(.setClocks(largeClocksB))

        // Follow immediately with 200 ordered messages to verify framing and strict FIFO ordering.
        var expectedHostMessages: [SettingsToHostMessage] = [.setClocks(largeClocksB)]
        for index in 0..<200 {
            let msg: SettingsToHostMessage = .setSelectedTab(index)
            expectedHostMessages.append(msg)
            settings.send(msg)
        }

        var expectedSettingsMessages: [HostToSettingsMessage] = [.clocksUpdated(largeClocksA)]
        for index in 0..<200 {
            let msg: HostToSettingsMessage = .relaunchFailed("error-\(index)")
            expectedSettingsMessages.append(msg)
            host.send(msg)
        }

        #expect(await settingsEvents.waitUntil { settingsEvents.messages.count == expectedSettingsMessages.count })
        #expect(await hostEvents.waitUntil { hostEvents.messages.count == expectedHostMessages.count })

        #expect(settingsEvents.messages == expectedSettingsMessages)
        #expect(hostEvents.messages == expectedHostMessages)
    }

    @Test func partialWritesAndEmptyLinesAreFramedCorrectly() async throws {
        let pipeA = try makePipe()
        let pipeB = try makePipe()
        defer {
            Darwin.close(pipeB.readFD)
        }

        let collector = EventCollector<SettingsToHostMessage>()
        let channel = SettingsIPCChannel<SettingsToHostMessage, HostToSettingsMessage>(
            readFD: pipeA.readFD,
            writeFD: pipeB.writeFD,
            onMessage: { collector.record($0) },
            onDisconnect: { collector.recordDisconnect() }
        )
        defer { channel.close() }

        let encoder = JSONEncoder()
        let frame1 = try encoder.encode(SettingsToHostMessage.setSelectedTab(10))
        let frame2 = try encoder.encode(SettingsToHostMessage.selectLanguage("ja"))

        // Split frame1 across two writes, insert blank lines, and append frame2.
        let splitIndex = frame1.count / 2
        let part1 = Data(frame1[..<splitIndex])
        var part2 = Data(frame1[splitIndex...])
        part2.append(contentsOf: [0x0A, 0x0A, 0x0A])
        part2.append(frame2)
        part2.append(0x0A)

        part1.withUnsafeBytes { buf in
            _ = Darwin.write(pipeA.writeFD, buf.baseAddress, buf.count)
        }
        try await Task.sleep(for: .milliseconds(25))
        #expect(collector.messages.isEmpty)

        part2.withUnsafeBytes { buf in
            _ = Darwin.write(pipeA.writeFD, buf.baseAddress, buf.count)
        }

        #expect(await collector.waitUntil { collector.messages.count == 2 })
        #expect(collector.messages == [.setSelectedTab(10), .selectLanguage("ja")])

        Darwin.close(pipeA.writeFD)
        #expect(await collector.waitUntil { collector.disconnectCount == 1 })
        #expect(collector.disconnectCount == 1)
    }

    @Test func disconnectFiresOnceAfterPrecedingMessagesWhenPeerClosesWriteFD() async throws {
        let hostToSettings = try makePipe()
        let settingsToHost = try makePipe()

        let hostEvents = EventCollector<SettingsToHostMessage>()
        let host = SettingsIPCChannel<SettingsToHostMessage, HostToSettingsMessage>(
            readFD: settingsToHost.readFD,
            writeFD: hostToSettings.writeFD,
            onMessage: { hostEvents.record($0) },
            onDisconnect: { hostEvents.recordDisconnect() }
        )
        defer {
            host.close()
            Darwin.close(hostToSettings.readFD)
        }

        // Write messages directly and immediately close the peer's write FD.
        let encoder = JSONEncoder()
        var batch = Data()
        for index in 0..<5 {
            batch.append(try encoder.encode(SettingsToHostMessage.setSelectedTab(index)))
            batch.append(0x0A)
        }
        batch.withUnsafeBytes { buf in
            _ = Darwin.write(settingsToHost.writeFD, buf.baseAddress, buf.count)
        }
        Darwin.close(settingsToHost.writeFD)

        #expect(await hostEvents.waitUntil { hostEvents.disconnectCount == 1 })
        let expected: [EventCollector<SettingsToHostMessage>.Event] = (0..<5).map { .message(.setSelectedTab($0)) } + [.disconnected]
        #expect(hostEvents.events == expected)
        #expect(hostEvents.disconnectCount == 1)
    }

    @Test func sendAfterPeerDisconnectDoesNotCrashWithSIGPIPE() async throws {
        let (host, settings, hostEvents, _) = try makeChannelPair()
        defer { host.close() }

        // Peer closes completely (closing both its read and write ends).
        settings.close()
        #expect(await hostEvents.waitUntil { hostEvents.disconnectCount == 1 })
        #expect(hostEvents.disconnectCount == 1)

        // Repeatedly sending small and large messages to the broken pipe must not raise SIGPIPE.
        host.send(.activateWindow)
        host.send(.relaunchFailed("peer gone"))
        host.send(.clocksUpdated(makeSampleClocks(count: 300)))

        // Give the write queue time to attempt the broken-pipe writes and confirm everything stays alive.
        try await Task.sleep(for: .milliseconds(100))

        // Calling close() repeatedly is idempotent.
        host.close()
        host.close()
        #expect(hostEvents.disconnectCount == 1)
    }

    @Test func deinitClosesChannelAndNotifiesPeer() async throws {
        let hostToSettings = try makePipe()
        let settingsToHost = try makePipe()

        let hostEvents = EventCollector<SettingsToHostMessage>()
        let host = SettingsIPCChannel<SettingsToHostMessage, HostToSettingsMessage>(
            readFD: settingsToHost.readFD,
            writeFD: hostToSettings.writeFD,
            onMessage: { hostEvents.record($0) },
            onDisconnect: { hostEvents.recordDisconnect() }
        )
        defer { host.close() }

        var settings: SettingsIPCChannel<HostToSettingsMessage, SettingsToHostMessage>? = SettingsIPCChannel(
            readFD: hostToSettings.readFD,
            writeFD: settingsToHost.writeFD,
            onMessage: { _ in },
            onDisconnect: {}
        )
        settings?.send(.ready)
        #expect(await hostEvents.waitUntil { hostEvents.messages == [.ready] })

        // Dropping `settings` without calling `close()` must clean up FDs in `deinit`.
        settings = nil
        #expect(await hostEvents.waitUntil { hostEvents.disconnectCount == 1 })
        #expect(hostEvents.disconnectCount == 1)
    }

    @Test func sendImmediatelyBeforeCloseFlushesMessageBeforePeerDisconnect() async throws {
        let (host, settings, hostEvents, _) = try makeChannelPair()
        defer { host.close() }

        settings.send(.quitHostApp)
        settings.close()

        #expect(await hostEvents.waitUntil { hostEvents.disconnectCount == 1 })
        #expect(hostEvents.events == [.message(.quitHostApp), .disconnected])
    }
}
