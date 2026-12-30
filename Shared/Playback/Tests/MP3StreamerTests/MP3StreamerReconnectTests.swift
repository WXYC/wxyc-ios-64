//
//  MP3StreamerReconnectTests.swift
//  Playback
//
//  Tests for MP3Streamer's reconnect ramp against connections that fail the way
//  the production client's do: connect() returns normally and the error arrives
//  on the event stream afterwards. A client that throws from connect() takes a
//  different path through the streamer, which hid the ramp stopping after one
//  attempt (#1254).
//
//  Created by Jake Bromberg on 12/29/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Testing
import PlaybackTestUtilities
import Foundation
import Core
@testable import MP3StreamerModule
@testable import PlaybackCore

#if !os(watchOS)

@Suite("MP3Streamer Reconnect Ramp")
@MainActor
struct MP3StreamerReconnectTests {
    /// The ways a session can lose its connection and enter the ramp.
    enum ConnectionLoss: CaseIterable {
        case initialConnectFails
        case errorWhileBuffering
        case serverClosesWhileBuffering
    }

    private static let maximumAttempts: UInt = 4

    private let mockHTTP: MockHTTPStreamClient
    private let gate: StartupWatchdogGate
    private let streamer: MP3Streamer

    init() throws {
        try self.init(backoffWait: 0.01)
    }

    private init(backoffWait: TimeInterval) throws {
        let mockHTTP = MockHTTPStreamClient()
        let mockPlayer = MockAudioEnginePlayer()
        mockPlayer.immediatelyRequestMoreBuffers = false
        let gate = StartupWatchdogGate()
        self.mockHTTP = mockHTTP
        self.gate = gate
        // The startup deadline is gated, so only the tests that release it can time out.
        streamer = MP3Streamer(
            configuration: MP3StreamerConfiguration(
                url: try #require(URL(string: "https://audio-mp3.ibiblio.org/wxyc.mp3")),
                minimumBuffersBeforePlayback: 2
            ),
            httpClient: mockHTTP,
            audioPlayer: mockPlayer,
            backoffTimer: ExponentialBackoff(
                initialWaitTime: backoffWait,
                maximumWaitTime: backoffWait,
                maximumAttempts: Self.maximumAttempts
            ),
            startupWatchdogSleep: gate.sleep
        )
    }

    @Test("Asynchronous connection failures use every backoff attempt", arguments: ConnectionLoss.allCases)
    func asynchronousFailuresExhaustTheRamp(loss: ConnectionLoss) async {
        defer { tearDown() }
        let collector = Collector()
        let drains = startDraining(into: collector)
        defer { drains.forEach { $0.cancel() } }

        switch loss {
        case .initialConnectFails:
            mockHTTP.asyncError = HTTPStreamError.timeout
            streamer.play()
        case .errorWhileBuffering:
            await playUntilBuffering()
            mockHTTP.asyncError = HTTPStreamError.timeout
            mockHTTP.yield(.error(HTTPStreamError.timeout))
        case .serverClosesWhileBuffering:
            await playUntilBuffering()
            mockHTTP.asyncError = HTTPStreamError.timeout
            mockHTTP.yield(.disconnected)
        }

        await pollUntil { !collector.errors.isEmpty }
        // The ramp must also end there rather than start over.
        await pollUntilStable { mockHTTP.connectCallCount }

        #expect(mockHTTP.connectCallCount == 1 + Int(Self.maximumAttempts),
                "The initial connect should be followed by one connect per backoff attempt")
        #expect(collector.errors.count == 1, "Only exhaustion should surface an error")
        #expect(streamer.streamingState == .error(HTTPStreamError.connectionFailed))
        // The controller treats .error as a request that has ended, so it must not
        // appear while there are attempts left.
        let errorStates = collector.states.filter(\.isError)
        #expect(errorStates.count == 1, "Published states: \(collector.states)")
        #expect(collector.states.last?.isError == true)
        #expect(collector.stallCount == 0, "A start that never produced audio is not a stall")
    }

    /// The controller recovers from `.stall` and only records `.error`, so this is what
    /// keeps a long outage from ending in permanent silence.
    @Test("A ramp that cannot restore audio hands the outage to the controller as one stall", arguments: [false, true])
    func exhaustionAfterAudioYieldsOneStall(serverCloses: Bool) async throws {
        defer { tearDown() }
        let collector = Collector()
        let drains = startDraining(into: collector)
        defer { drains.forEach { $0.cancel() } }

        mockHTTP.testData = try TestAudioBufferFactory.loadMP3TestData()
        streamer.play()
        await pollUntil { streamer.streamingState == .playing }
        try #require(streamer.streamingState == .playing)

        mockHTTP.asyncError = HTTPStreamError.timeout
        mockHTTP.yield(serverCloses ? .disconnected : .error(HTTPStreamError.timeout))
        await pollUntil { collector.stallCount > 0 }
        await pollUntilStable { mockHTTP.connectCallCount }

        #expect(collector.stallCount == 1)
        #expect(mockHTTP.connectCallCount == 1 + Int(Self.maximumAttempts),
                "The streamer's own ramp should run first, and stop once it hands over")
        #expect(collector.errors.isEmpty, "The controller reports the outage if it cannot recover either")
        let errorStates = collector.states.filter(\.isError)
        #expect(errorStates.isEmpty, "Published states: \(collector.states)")
    }

    /// The deadline belongs to an attempt. One left armed through the wait would end an
    /// attempt that has not started, and use up the ramp early.
    @Test("No startup deadline is armed during a backoff wait")
    func backoffWaitHasNoStartupDeadline() async throws {
        let fixture = try Self(backoffWait: 600)
        defer { fixture.tearDown() }
        fixture.mockHTTP.asyncError = HTTPStreamError.timeout
        fixture.streamer.play()

        // The first reconnect is immediate; the second waits.
        await pollUntil { fixture.streamer.backoffTimer.numberOfAttempts == 2 }
        #expect(fixture.streamer.backoffTimer.numberOfAttempts == 2, "Precondition: waiting for the second reconnect")
        await pollUntil({ !fixture.gate.hasPendingArm }, timeout: .seconds(3))

        #expect(!fixture.gate.hasPendingArm)
        #expect(fixture.streamer.streamingState == .reconnecting)
        #expect(fixture.mockHTTP.connectCallCount == 2)
    }

    @Test("A connection that comes back partway through the ramp resumes buffering")
    func recoversPartwayThroughTheRamp() async {
        defer { tearDown() }
        let collector = Collector()
        let drains = startDraining(into: collector)
        defer { drains.forEach { $0.cancel() } }

        mockHTTP.asyncError = HTTPStreamError.timeout
        mockHTTP.onConnect = { [mockHTTP] in
            if mockHTTP.connectCallCount == 4 { mockHTTP.asyncError = nil }
        }
        streamer.play()

        await pollUntil { isBuffering }
        await pollUntilStable { mockHTTP.connectCallCount }

        #expect(isBuffering, "Expected .buffering, got \(streamer.streamingState)")
        #expect(mockHTTP.connectCallCount == 4)
        #expect(collector.errors.isEmpty, "A drop that recovers should not surface an error")
    }

    /// A reconnect can also produce nothing at all: no response and no error. The
    /// startup watchdog is what ends that attempt.
    @Test("The startup watchdog ends a reconnect attempt that never gets a response")
    func watchdogEndsAnUnansweredReconnect() async throws {
        defer { tearDown() }
        await playUntilBuffering()
        try await gate.waitForArm()
        let armsBeforeReconnect = gate.requestedDurations.count

        mockHTTP.nextConnectDelay = .seconds(60)
        mockHTTP.yield(.error(HTTPStreamError.timeout))
        await pollUntil { mockHTTP.connectCallCount == 2 && gate.requestedDurations.count > armsBeforeReconnect }
        #expect(mockHTTP.connectCallCount == 2, "Precondition: the reconnect was issued")
        #expect(streamer.streamingState == .reconnecting)

        gate.release()
        await pollUntil { mockHTTP.connectCallCount == 3 }

        #expect(mockHTTP.connectCallCount == 3, "The timed-out attempt should be followed by another")
    }

    // MARK: - Helpers

    /// Everything the controller would see: published states and internal events.
    @MainActor
    private final class Collector {
        var states: [PlayerState] = []
        var errors: [any Error] = []
        var stallCount = 0
    }

    private func startDraining(into collector: Collector) -> [Task<Void, Never>] {
        [
            Task { @MainActor [streamer] in
                for await state in streamer.stateStreamInternal {
                    collector.states.append(state)
                }
            },
            Task { @MainActor [streamer] in
                for await event in streamer.eventStreamInternal {
                    switch event {
                    case .error(let error): collector.errors.append(error)
                    case .stall: collector.stallCount += 1
                    default: break
                    }
                }
            },
        ]
    }

    private var isBuffering: Bool {
        if case .buffering = streamer.streamingState { return true }
        return false
    }

    private func playUntilBuffering() async {
        streamer.play()
        await pollUntil { isBuffering }
        #expect(isBuffering, "Precondition: expected .buffering, got \(streamer.streamingState)")
    }

    private func tearDown() {
        mockHTTP.onConnect = nil
        streamer.stop()
        gate.releaseAll()
    }
}

#endif // !os(watchOS)
