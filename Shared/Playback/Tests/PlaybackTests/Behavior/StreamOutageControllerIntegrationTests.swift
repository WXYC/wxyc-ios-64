//
//  StreamOutageControllerIntegrationTests.swift
//  Playback
//
//  A real MP3Streamer under a real AudioPlayerController, through a connection
//  that is lost and keeps failing (#1254). The streamer has a bounded reconnect
//  ramp and the controller has another, plus an uncapped holding pattern. What
//  the listener gets depends on how the first hands over to the second, which
//  neither layer's own suite can see.
//
//  Created by Jake Bromberg on 12/29/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Testing
import Foundation
import PlaybackTestUtilities
import AnalyticsTesting
import Analytics
import Core
@testable import Playback
@testable import PlaybackCore
@testable import MP3StreamerModule

#if os(iOS) || os(tvOS)

@Suite("Stream Outage Controller Integration")
@MainActor
struct StreamOutageControllerIntegrationTests {
    /// The two layers wired together, with both startup watchdogs held closed so that
    /// only the connection failures drive recovery.
    @MainActor
    private struct Fixture {
        let mockHTTP = MockHTTPStreamClient()
        let analytics = MockStructuredAnalytics()
        let gate = StartupWatchdogGate()
        let streamer: MP3Streamer
        let controller: AudioPlayerController

        init(streamerBackoffWait: TimeInterval) throws {
            let mockPlayer = MockAudioEnginePlayer()
            mockPlayer.immediatelyRequestMoreBuffers = false
            streamer = MP3Streamer(
                configuration: MP3StreamerConfiguration(
                    url: try #require(URL(string: "https://audio-mp3.ibiblio.org/wxyc.mp3")),
                    minimumBuffersBeforePlayback: 2
                ),
                httpClient: mockHTTP,
                audioPlayer: mockPlayer,
                backoffTimer: ExponentialBackoff(
                    initialWaitTime: streamerBackoffWait,
                    maximumWaitTime: streamerBackoffWait,
                    maximumAttempts: 3
                ),
                startupWatchdogSleep: gate.sleep
            )
            controller = AudioPlayerController(
                player: streamer,
                audioSession: MockAudioSession(),
                remoteCommandCenter: MockRemoteCommandCenter(),
                notificationCenter: NotificationCenter(),
                analytics: analytics,
                backoffTimer: ExponentialBackoff(initialWaitTime: 0.05, maximumWaitTime: 0.05, maximumAttempts: 2),
                startupWatchdogSleep: gate.sleep
            )
            mockHTTP.testData = try TestAudioBufferFactory.loadMP3TestData()
        }

        func playUntilPlaying() async throws {
            controller.play(reason: .test)
            await pollUntil { controller.isPlaying }
            try #require(controller.isPlaying, "Precondition: the stream must be playing before it is lost")
        }

        /// Fails every connect from now on, and drops the current connection.
        func loseConnection(serverCloses: Bool) {
            mockHTTP.asyncError = HTTPStreamError.timeout
            mockHTTP.yield(serverCloses ? .disconnected : .error(HTTPStreamError.timeout))
        }

        func tearDown() {
            controller.tearDown(reason: .test)
            gate.releaseAll()
        }
    }

    @Test("An outage longer than the streamer's ramp keeps being retried, and recovers", arguments: [false, true])
    func longOutageReachesTheHoldingPatternAndRecovers(serverCloses: Bool) async throws {
        let fixture = try Fixture(streamerBackoffWait: 0.01)
        defer { fixture.tearDown() }
        try await fixture.playUntilPlaying()

        fixture.loseConnection(serverCloses: serverCloses)
        await pollUntil { fixture.controller.debugState.holdingPatternEngaged }
        try #require(fixture.controller.debugState.holdingPatternEngaged,
                     "The controller never took over: \(fixture.controller.debugStateSnapshot)")

        fixture.mockHTTP.asyncError = nil
        await pollUntil { fixture.controller.isPlaying }
        #expect(fixture.controller.isPlaying, "The stream came back but playback did not")

        // One outage, reported once by the layer that owned its recovery.
        await pollUntil { !fixture.analytics.typedEvents(ofType: StallRecoveryEvent.self).isEmpty }
        #expect(fixture.analytics.typedEvents(ofType: StallRecoveryEvent.self).count == 1)
        let exhaustions = fixture.analytics.typedEvents(ofType: StreamErrorEvent.self)
            .filter { $0.errorType == .backoffExhausted }
        #expect(exhaustions.count == 1)
    }

    /// Parks the streamer in a long backoff wait, which is most of a real outage.
    @Test("Between reconnect attempts the control still cancels, and foregrounding does not restart the ramp")
    func backoffWaitLeavesThePlayRequestStanding() async throws {
        let fixture = try Fixture(streamerBackoffWait: 600)
        defer { fixture.tearDown() }
        try await fixture.playUntilPlaying()

        fixture.loseConnection(serverCloses: false)
        await pollUntil { fixture.streamer.backoffTimer.numberOfAttempts == 2 }
        #expect(fixture.streamer.backoffTimer.numberOfAttempts == 2, "Precondition: waiting for the second reconnect")
        // Watches for the violation: the controller's mirror trails the streamer.
        await pollUntil({ !fixture.controller.isPlaybackRequested }, timeout: .seconds(1))
        #expect(fixture.controller.isPlaybackRequested, "The control offered play during a reconnect")

        let connects = fixture.mockHTTP.connectCallCount
        fixture.controller.handleAppWillEnterForeground()
        await pollUntil({ fixture.mockHTTP.connectCallCount > connects }, timeout: .seconds(1))
        #expect(fixture.mockHTTP.connectCallCount == connects, "Foregrounding restarted a running ramp")

        fixture.controller.toggle(reason: .test)
        #expect(!fixture.controller.isPlaybackRequested, "A tap during a reconnect must cancel it")
        #expect(fixture.streamer.streamingState == .idle)
    }
}

#endif // os(iOS) || os(tvOS)
