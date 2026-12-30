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

    private let mockHTTP = MockHTTPStreamClient()
    private let gate = StartupWatchdogGate()
    private let streamer: MP3Streamer

    init() throws {
        // The startup deadline is gated, so only the tests that release it can time out.
        streamer = MP3Streamer(
            configuration: MP3StreamerConfiguration(
                url: try #require(URL(string: "https://audio-mp3.ibiblio.org/wxyc.mp3"))
            ),
            httpClient: mockHTTP,
            audioPlayer: MockAudioEnginePlayer(),
            backoffTimer: ExponentialBackoff(
                initialWaitTime: 0.01,
                maximumWaitTime: 0.01,
                maximumAttempts: Self.maximumAttempts
            ),
            startupWatchdogSleep: gate.sleep
        )
    }

    @Test("Asynchronous connection failures use every backoff attempt", arguments: ConnectionLoss.allCases)
    func asynchronousFailuresExhaustTheRamp(loss: ConnectionLoss) async {
        defer { tearDown() }
        let collector = ErrorCollector()
        let drain = drainErrors(into: collector)
        defer { drain.cancel() }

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
    }

    @Test("A connection that comes back partway through the ramp resumes buffering")
    func recoversPartwayThroughTheRamp() async {
        defer { tearDown() }
        let collector = ErrorCollector()
        let drain = drainErrors(into: collector)
        defer { drain.cancel() }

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

    private final class ErrorCollector {
        var errors: [any Error] = []
    }

    private func drainErrors(into collector: ErrorCollector) -> Task<Void, Never> {
        Task { @MainActor [streamer] in
            for await event in streamer.eventStreamInternal {
                if case .error(let error) = event {
                    collector.errors.append(error)
                }
            }
        }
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
