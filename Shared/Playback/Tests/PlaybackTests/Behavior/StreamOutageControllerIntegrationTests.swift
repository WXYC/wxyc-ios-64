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
import AVFoundation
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
        let notificationCenter = NotificationCenter()
        let mockPlayer = MockAudioEnginePlayer()
        let streamer: MP3Streamer
        let controller: AudioPlayerController

        init(
            streamerBackoffWait: TimeInterval,
            streamerMaximumAttempts: UInt = 3,
            controllerBackoff: ExponentialBackoff = ExponentialBackoff(initialWaitTime: 0.05, maximumWaitTime: 0.05, maximumAttempts: 2),
            reachability: MockNetworkReachability? = nil
        ) throws {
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
                    maximumAttempts: streamerMaximumAttempts
                ),
                startupWatchdogSleep: gate.sleep
            )
            controller = AudioPlayerController(
                player: streamer,
                audioSession: MockAudioSession(),
                remoteCommandCenter: MockRemoteCommandCenter(),
                notificationCenter: notificationCenter,
                analytics: analytics,
                backoffTimer: controllerBackoff,
                reachability: reachability,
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

        func postRouteChange(_ reason: AVAudioSession.RouteChangeReason) {
            notificationCenter.post(
                name: AVAudioSession.routeChangeNotification,
                object: nil,
                userInfo: [AVAudioSessionRouteChangeReasonKey: NSNumber(value: reason.rawValue)]
            )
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

    /// Where the controller is sleeping when the connection comes back.
    enum ControllerWait: CaseIterable {
        case boundedRamp, holdingAfterFallback, holdingAfterReachabilityEdge

        var expectedMethod: RecoveryMethod {
            switch self {
            case .boundedRamp: .retryWithBackoff
            case .holdingAfterFallback: .holdingFallback
            case .holdingAfterReachabilityEdge: .reachabilityResume
            }
        }
    }

    /// The controller watches each attempt for three seconds, then sleeps, while the
    /// streamer ramp that attempt started keeps going. The controller's waits are long
    /// enough here that only the streamer can restore the audio.
    @Test("Audio the streamer restores between two controller attempts closes the stall", arguments: ControllerWait.allCases)
    func recoveryDuringControllerWaitClosesTheStall(wait: ControllerWait) async throws {
        let reachability = MockNetworkReachability(initialSatisfied: wait != .holdingAfterReachabilityEdge)
        let fixture = try Fixture(
            streamerBackoffWait: 0.02,
            streamerMaximumAttempts: 100_000,
            controllerBackoff: ExponentialBackoff(
                initialWaitTime: 600,
                maximumWaitTime: 600,
                maximumAttempts: wait == .boundedRamp ? 2 : 1
            ),
            reachability: reachability
        )
        let controller = fixture.controller
        defer { fixture.tearDown() }
        try await fixture.playUntilPlaying()

        // An underrun reaches the controller at once; a streamer ramp this long would
        // take far too long to exhaust and hand over. Audio still being decoded would
        // refill the buffer and end the underrun, so let it drain first.
        await pollUntilStable { fixture.mockPlayer.scheduledBuffers.count }
        fixture.mockHTTP.asyncError = HTTPStreamError.timeout
        fixture.mockPlayer.simulateStall()
        switch wait {
        case .boundedRamp:
            await pollUntil { controller.backoffTimer.numberOfAttempts == 2 }
            try #require(controller.backoffTimer.numberOfAttempts == 2)
        case .holdingAfterFallback, .holdingAfterReachabilityEdge:
            if wait == .holdingAfterReachabilityEdge {
                await pollUntil { controller.debugState.reachabilitySatisfied == false }
                reachability.send(satisfied: true)
            }
            await pollUntil { controller.debugState.holdingReconnectInFlight }
            try #require(controller.debugState.holdingReconnectInFlight, "\(controller.debugStateSnapshot)")
            await pollUntil { !controller.debugState.holdingReconnectInFlight }
            try #require(controller.debugState.holdingPatternEngaged, "\(controller.debugStateSnapshot)")
        }
        try #require(controller.state == .stalled)

        fixture.mockHTTP.asyncError = nil
        await pollUntil { controller.isPlaying }
        try #require(controller.isPlaying, "The stream came back but playback did not")
        await pollUntil({ controller.state == .playing }, timeout: .seconds(2))
        #expect(controller.state == .playing, "Audio is playing but the stall is still open")
        let recoveries = fixture.analytics.typedEvents(ofType: StallRecoveryEvent.self)
        try #require(recoveries.count == 1)
        #expect(recoveries[0].recoveryMethod == wait.expectedMethod)

        // The next stall is its own episode: a fresh ramp, and its own duration.
        let secondStall = Date()
        fixture.mockPlayer.simulateStall()
        await pollUntil { fixture.analytics.typedEvents(ofType: StallRecoveryEvent.self).count == 2 }
        let allRecoveries = fixture.analytics.typedEvents(ofType: StallRecoveryEvent.self)
        try #require(allRecoveries.count == 2)
        #expect(allRecoveries[1].recoveryMethod == .retryWithBackoff)
        #expect(allRecoveries[1].stallDuration <= Date().timeIntervalSince(secondStall))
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

    @Test("Unplugging headphones between reconnect attempts stops the stream, and replugging resumes it")
    func unplugDuringBackoffWaitStopsTheStream() async throws {
        let fixture = try Fixture(streamerBackoffWait: 600)
        defer { fixture.tearDown() }
        try await fixture.playUntilPlaying()
        fixture.loseConnection(serverCloses: false)
        await pollUntil { fixture.streamer.backoffTimer.numberOfAttempts == 2 }
        try #require(fixture.streamer.streamingState == .reconnecting)

        fixture.postRouteChange(.oldDeviceUnavailable)
        await pollUntil({ fixture.streamer.streamingState == .idle }, timeout: .seconds(2))
        try #require(fixture.streamer.streamingState == .idle, "The stream was left to come back on the speaker")

        fixture.mockHTTP.asyncError = nil
        fixture.postRouteChange(.newDeviceAvailable)
        await pollUntil { fixture.controller.isPlaying }
        #expect(fixture.controller.isPlaying)
    }
}

#endif // os(iOS) || os(tvOS)
