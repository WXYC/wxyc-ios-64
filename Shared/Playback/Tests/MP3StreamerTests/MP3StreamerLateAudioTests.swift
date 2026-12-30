//
//  MP3StreamerLateAudioTests.swift
//  Playback
//
//  Audio that was received before the server disconnected, but finishes decoding when
//  the streamer is already reconnecting. It belongs to what the listener is hearing, and
//  to nothing after that (#1254).
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Testing
import PlaybackTestUtilities
import Foundation
import Core
@testable import MP3StreamerModule
@testable import PlaybackCore

#if !os(watchOS)

@Suite("MP3Streamer Late Audio")
@MainActor
struct MP3StreamerLateAudioTests {
    enum ReconnectPhase: CaseIterable {
        /// The first attempt has failed and the second is waiting its turn.
        case waitingToRetry
        /// The first attempt has had no answer yet.
        case connecting
    }

    private let mockHTTP = MockHTTPStreamClient()
    private let mockPlayer = MockAudioEnginePlayer()
    private let gate = StartupWatchdogGate()
    private let streamer: MP3Streamer

    init() throws {
        mockPlayer.immediatelyRequestMoreBuffers = false
        streamer = MP3Streamer(
            configuration: MP3StreamerConfiguration(
                url: try #require(URL(string: "https://audio-mp3.ibiblio.org/wxyc.mp3")),
                minimumBuffersBeforePlayback: 2
            ),
            httpClient: mockHTTP,
            audioPlayer: mockPlayer,
            backoffTimer: ExponentialBackoff(initialWaitTime: 600, maximumWaitTime: 600, maximumAttempts: 4),
            startupWatchdogSleep: gate.sleep
        )
    }

    @Test("Audio received before a disconnect is still played", arguments: ReconnectPhase.allCases)
    func lateAudioIsPlayed(phase: ReconnectPhase) async throws {
        defer { tearDown() }
        let events = EventLog()
        let drain = Task { @MainActor [streamer] in
            for await event in streamer.eventStreamInternal { events.record(event) }
        }
        defer { drain.cancel() }
        try await loseConnection(whilePlaying: phase)
        let scheduled = mockPlayer.scheduledBuffers.count
        let connects = mockHTTP.connectCallCount
        let attempts = streamer.backoffTimer.numberOfAttempts
        let isWatched = gate.hasPendingArm
        let eventsBefore = events.names

        deliverBuffers(3, from: streamer.mp3Decoder)
        await pollUntil { mockPlayer.scheduledBuffers.count == scheduled + 3 }

        #expect(mockPlayer.scheduledBuffers.count == scheduled + 3)
        #expect(streamer.streamingState == .reconnecting)
        #expect(streamer.backoffTimer.numberOfAttempts == attempts)
        #expect(mockHTTP.connectCallCount == connects)
        #expect(gate.hasPendingArm == isWatched)
        #expect(events.names == eventsBefore, "Late audio is not a recovery")
    }

    @Test("Late audio is dropped once the engine has run dry")
    func lateAudioAfterTheEngineRanDryIsDropped() async throws {
        defer { tearDown() }
        try await loseConnection(whilePlaying: .waitingToRetry)
        let scheduled = mockPlayer.scheduledBuffers.count
        mockPlayer.yield(.stalled)
        await letEventsDrain()

        deliverBuffers(3, from: streamer.mp3Decoder)
        await letEventsDrain()

        #expect(mockPlayer.scheduledBuffers.count == scheduled)
        #expect(streamer.streamingState == .reconnecting)
    }

    @Test("Late audio does not count toward the next connection's buffer")
    func lateAudioStaysOutOfTheNextConnection() async throws {
        defer { tearDown() }
        try await loseConnection(whilePlaying: .connecting)
        let scheduled = mockPlayer.scheduledBuffers.count
        let oldDecoder = streamer.mp3Decoder

        mockHTTP.yield(.connected)
        await pollUntil { isBuffering(0) }
        deliverBuffers(3, from: oldDecoder)
        await letEventsDrain()
        #expect(isBuffering(0), "Got \(streamer.streamingState)")
        #expect(mockPlayer.scheduledBuffers.count == scheduled)

        deliverBuffers(2, from: streamer.mp3Decoder)
        await pollUntil { streamer.streamingState == .playing }
        #expect(streamer.streamingState == .playing)
        #expect(mockPlayer.scheduledBuffers.count == scheduled + 2)
    }

    @Test("Late audio does not reach a new session")
    func lateAudioStaysOutOfANewSession() async throws {
        defer { tearDown() }
        try await loseConnection(whilePlaying: .waitingToRetry)
        let oldDecoder = streamer.mp3Decoder
        mockHTTP.asyncError = nil

        // One batch is already on its way when the session ends, the other is not.
        deliverBuffers(3, from: oldDecoder)
        streamer.stop()
        streamer.play()
        await pollUntil { isBuffering(0) }
        deliverBuffers(3, from: oldDecoder)
        await letEventsDrain()

        #expect(isBuffering(0), "Got \(streamer.streamingState)")
        #expect(mockPlayer.scheduledBuffers.isEmpty)
    }

    @Test("Late audio is discarded when the startup watchdog resets the stream")
    func watchdogResetDiscardsLateAudio() async throws {
        defer { tearDown() }
        try await loseConnection(whilePlaying: .connecting)
        let oldDecoder = streamer.mp3Decoder
        try await gate.waitForArm()

        gate.release()
        await pollUntil { streamer.mp3Decoder !== oldDecoder }
        try #require(streamer.mp3Decoder !== oldDecoder)
        // Neither the old decoder nor a stray buffer from the new one may restart audio.
        deliverBuffers(3, from: oldDecoder)
        deliverBuffers(3, from: streamer.mp3Decoder)
        await letEventsDrain()

        #expect(mockPlayer.scheduledBuffers.isEmpty)
        #expect(streamer.streamingState == .reconnecting)
    }

    // MARK: - Helpers

    @MainActor
    private final class EventLog {
        private(set) var names: [String] = []
        func record(_ event: AudioPlayerInternalEvent) { names.append(String(describing: event)) }
    }

    /// Plays, lets everything received so far finish decoding, then drops the connection.
    private func loseConnection(whilePlaying phase: ReconnectPhase) async throws {
        streamer.play()
        await pollUntil { isBuffering(0) }
        deliverBuffers(2, from: streamer.mp3Decoder)
        await pollUntil { mockPlayer.scheduledBuffers.count == 2 }
        try #require(streamer.streamingState == .playing)

        switch phase {
        case .waitingToRetry:
            mockHTTP.asyncError = HTTPStreamError.timeout
            mockHTTP.yield(.disconnected)
            // The first reconnect is immediate; the second waits.
            await pollUntil { streamer.backoffTimer.numberOfAttempts == 2 }
            try #require(streamer.backoffTimer.numberOfAttempts == 2)
        case .connecting:
            mockHTTP.nextConnectDelay = .seconds(600)
            mockHTTP.yield(.disconnected)
            await pollUntil { mockHTTP.connectCallCount == 2 && gate.hasPendingArm }
            try #require(mockHTTP.connectCallCount == 2)
        }
        await letEventsDrain()
        try #require(streamer.streamingState == .reconnecting)
    }

    private func deliverBuffers(_ count: Int, from decoder: MP3StreamDecoder) {
        for _ in 0..<count {
            decoder.deliverSyntheticBuffer(TestAudioBufferFactory.makeSilentBuffer())
        }
    }

    /// For events whose only correct effect is none, so there is nothing to poll for.
    private func letEventsDrain() async {
        await pollUntilStable { mockPlayer.scheduledBuffers.count }
    }

    private func isBuffering(_ count: Int) -> Bool {
        if case .buffering(let buffered, _) = streamer.streamingState { return buffered == count }
        return false
    }

    private func tearDown() {
        streamer.stop()
        gate.releaseAll()
    }
}

#endif // !os(watchOS)
