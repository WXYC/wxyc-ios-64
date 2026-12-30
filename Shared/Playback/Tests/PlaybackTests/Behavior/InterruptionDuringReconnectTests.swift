//
//  InterruptionDuringReconnectTests.swift
//  Playback
//
//  Unplugging headphones and audio session interruptions that arrive while a play
//  request stands but no audio is coming out. While the stream can still come back by
//  itself, they have to stop it as if audio were playing. Once it has failed for good
//  they have to leave it alone (#1254).
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

#if os(iOS)
import Testing
import Foundation
import AVFoundation
import AnalyticsTesting
import Core
import PlaybackTestUtilities
@testable import Playback
@testable import PlaybackCore

@Suite("Interruption During Reconnect Tests")
@MainActor
struct InterruptionDuringReconnectTests {
    /// A play request that stands while the player is silent.
    enum SilentPhase: CaseIterable {
        case firstConnect
        case reconnecting
        /// The player has errored and the controller's next attempt is waiting its turn.
        case waitingToRetry
        /// Over an errored player. Only `AudioPlayerController` has one.
        case holdingPattern
    }

    private nonisolated static let silentRequests: [(PlayerControllerTestCase, SilentPhase)] =
        PlayerControllerTestCase.allCases.flatMap { testCase in
            SilentPhase.allCases.map { (testCase, $0) }
        }
        .filter { $0 != (.radioPlayerController, .holdingPattern) }

    /// How a player comes to be in an error with nothing left to bring audio back.
    enum SettledFailure: CaseIterable {
        case startFailed
        /// A reconnect ran and finished earlier in the listen.
        case failedAfterARecovery
        /// Only `RadioPlayerController` gives up.
        case retriesExhausted
    }

    private nonisolated static let settledFailures: [(PlayerControllerTestCase, SettledFailure)] =
        PlayerControllerTestCase.allCases.flatMap { testCase in
            SettledFailure.allCases.map { (testCase, $0) }
        }
        .filter { $0 != (.audioPlayerController, .retriesExhausted) }

    /// A state in which nothing is requested, so there is nothing to stop.
    enum NoRequest: CaseIterable {
        case neverPlayed
        case stoppedDuringReconnect
    }

    private static func makeHarness(
        _ testCase: PlayerControllerTestCase,
        in phase: SilentPhase
    ) async throws -> PlayerControllerTestHarness {
        let harness = PlayerControllerTestHarness.make(
            for: testCase,
            backoffTimer: ExponentialBackoff(
                initialWaitTime: 600,
                maximumWaitTime: 600,
                maximumAttempts: phase == .waitingToRetry ? 2 : 1
            )
        )
        switch phase {
        case .firstConnect:
            harness.mockPlayer.shouldAutoUpdateState = false
            harness.controller.play()
            enterLoading(harness)
        case .reconnecting:
            await startPlaying(harness)
            harness.mockPlayer.shouldAutoUpdateState = false
            enterLoading(harness)
        case .waitingToRetry:
            await startPlaying(harness)
            harness.simulateStall()
            harness.mockPlayer.simulateStateChange(to: .error(.connectionFailed("lost")))
            // The first attempt is immediate; the second waits.
            await harness.waitUntil { harness.getBackoffAttempts() == 2 }
            try #require(harness.getBackoffAttempts() == 2)
        case .holdingPattern:
            try await exhaustRetries(harness)
            try #require(harness.audioController?.debugState.holdingPatternEngaged == true)
        }
        await harness.waitForAsync()
        try #require(!harness.controller.isPlaying)
        return harness
    }

    private static func makeSettledHarness(
        _ testCase: PlayerControllerTestCase,
        after failure: SettledFailure
    ) async throws -> PlayerControllerTestHarness {
        let harness = PlayerControllerTestHarness.make(
            for: testCase,
            backoffTimer: ExponentialBackoff(initialWaitTime: 600, maximumWaitTime: 600, maximumAttempts: 1)
        )
        switch failure {
        case .startFailed:
            harness.mockPlayer.shouldAutoUpdateState = false
            harness.controller.play()
            fail(harness)
        case .failedAfterARecovery:
            await startPlaying(harness)
            harness.mockPlayer.simulateLateStall()
            if testCase == .radioPlayerController {
                harness.notificationCenter.post(name: .AVPlayerItemPlaybackStalled, object: nil)
            }
            let hasRecovered: @MainActor () -> Bool = { !harness.mockAnalytics.typedEvents(ofType: StallRecoveryEvent.self).isEmpty }
            await harness.waitUntil(hasRecovered)
            try #require(hasRecovered())
            await harness.waitForAsync()
            harness.mockPlayer.shouldAutoUpdateState = false
            fail(harness)
        case .retriesExhausted:
            try await exhaustRetries(harness)
        }
        await harness.waitUntil { harness.controller.state.isError }
        await harness.waitForAsync()
        try #require(harness.controller.state.isError)
        try #require(!harness.controller.isPlaybackRequested)
        return harness
    }

    /// Reports an error the way `MP3Streamer` does: as state and as an event.
    private static func fail(_ harness: PlayerControllerTestHarness) {
        harness.mockPlayer.simulateStateChange(to: .error(.connectionFailed("lost")))
        harness.simulateError(TestStreamError.networkFailure)
    }

    private static func exhaustRetries(_ harness: PlayerControllerTestHarness) async throws {
        await startPlaying(harness)
        harness.simulateStall()
        harness.mockPlayer.simulateStateChange(to: .error(.connectionFailed("lost")))
        let isExhausted: @MainActor () -> Bool = { harness.streamErrorEvents.contains { $0.errorType == .backoffExhausted } }
        await harness.waitUntil(isExhausted)
        try #require(isExhausted())
    }

    private static func startPlaying(_ harness: PlayerControllerTestHarness) async {
        harness.controller.play()
        harness.simulatePlaybackStarted()
        await harness.waitForAsync()
    }

    /// The mock counts `.loading` as playing, which neither real player does.
    private static func enterLoading(_ harness: PlayerControllerTestHarness) {
        harness.mockPlayer.simulateStateChange(to: .loading)
        harness.mockPlayer.isPlaying = false
    }

    private static func stops(_ harness: PlayerControllerTestHarness) -> [PlaybackStoppedEvent] {
        harness.mockAnalytics.typedEvents(ofType: PlaybackStoppedEvent.self)
    }

    /// Exactly one pause, for the listen that was started, no longer than that listen.
    private static func expectOnePause(
        _ harness: PlayerControllerTestHarness,
        reason: PlaybackReason,
        startedAt: ContinuousClock.Instant
    ) throws {
        try #require(stops(harness).count == 1)
        let stop = stops(harness)[0]
        #expect(stop.reason == reason.rawValue)
        #expect(stop.duration >= 0)
        #expect(.seconds(stop.duration) <= ContinuousClock.now - startedAt)
        let sessionID = try #require(stop.sessionID)
        #expect(sessionID == harness.mockAnalytics.typedEvents(ofType: PlaybackStartedEvent.self).first?.sessionID)
    }

    @Test("Unplugging stops a silent play request, and replugging resumes it", arguments: silentRequests)
    func unplugStopsASilentRequest(testCase: PlayerControllerTestCase, phase: SilentPhase) async throws {
        let startedAt = ContinuousClock.now
        let harness = try await Self.makeHarness(testCase, in: phase)
        let stopCalls = harness.stopCallCount

        harness.postRouteChange(reason: .oldDeviceUnavailable)
        await harness.waitForAsync()

        #expect(harness.stopCallCount > stopCalls, "The stream was left to come back on the speaker")
        #expect(!harness.controller.isPlaybackRequested)
        try Self.expectOnePause(harness, reason: .routeDisconnected, startedAt: startedAt)

        let playCalls = harness.playCallCount
        harness.postRouteChange(reason: .newDeviceAvailable)
        await harness.waitForAsync()
        #expect(harness.playCallCount == playCalls + 1)
        #expect(harness.lastAnalyticsPlayReason == PlaybackReason.resumeAfterRouteReconnect.rawValue)
    }

    @Test("An interruption stops a silent play request, and its end resumes it once", arguments: silentRequests)
    func interruptionStopsASilentRequest(testCase: PlayerControllerTestCase, phase: SilentPhase) async throws {
        let startedAt = ContinuousClock.now
        let harness = try await Self.makeHarness(testCase, in: phase)
        let stopCalls = harness.stopCallCount

        harness.postInterruptionBegan(shouldResume: false)
        await harness.waitForAsync()

        #expect(harness.stopCallCount > stopCalls, "The stream was left to come back during the interruption")
        try Self.expectOnePause(harness, reason: .interruptionBegan, startedAt: startedAt)

        let playCalls = harness.playCallCount
        harness.postInterruptionEnded(shouldResume: true)
        await harness.waitForAsync()
        #expect(harness.playCallCount == playCalls + 1)
        #expect(harness.lastAnalyticsPlayReason == PlaybackReason.resumeAfterInterruption.rawValue)
    }

    @Test("With nothing requested, neither reports a pause or starts playback", arguments: PlayerControllerTestCase.allCases, NoRequest.allCases)
    func nothingRequestedIsLeftAlone(testCase: PlayerControllerTestCase, state: NoRequest) async throws {
        let harness: PlayerControllerTestHarness
        switch state {
        case .neverPlayed:
            harness = .make(for: testCase)
        case .stoppedDuringReconnect:
            harness = try await Self.makeHarness(testCase, in: .reconnecting)
            harness.controller.stop()
            harness.simulatePlaybackStopped()
            await harness.waitForAsync()
        }
        let playCalls = harness.playCallCount

        harness.postRouteChange(reason: .oldDeviceUnavailable)
        harness.postInterruptionBegan(shouldResume: false)
        await harness.waitForAsync()
        harness.postInterruptionEnded(shouldResume: true)
        harness.postRouteChange(reason: .newDeviceAvailable)
        await harness.waitForAsync()

        #expect(Self.stops(harness).isEmpty)
        #expect(harness.playCallCount == playCalls)
    }

    // MARK: - A player that has failed for good

    @Test("A player that has failed for good is not paused or restarted by an interruption or an unplug", arguments: settledFailures)
    func settledFailureIsLeftAlone(testCase: PlayerControllerTestCase, failure: SettledFailure) async throws {
        let harness = try await Self.makeSettledHarness(testCase, after: failure)
        let playCalls = harness.playCallCount

        harness.postInterruptionBegan(shouldResume: false)
        harness.postInterruptionEnded(shouldResume: true)
        harness.postRouteChange(reason: .oldDeviceUnavailable)
        harness.postRouteChange(reason: .newDeviceAvailable)
        await harness.waitForAsync()

        #expect(Self.stops(harness).isEmpty, "Reported a pause for a listen that had already ended")
        #expect(harness.playCallCount == playCalls, "Playback started by itself")
        #expect(!harness.controller.isPlaybackRequested)
    }

    @Test("Returning to the app restarts a player that has failed for good", arguments: settledFailures)
    func foregroundRestartsASettledFailure(testCase: PlayerControllerTestCase, failure: SettledFailure) async throws {
        let harness = try await Self.makeSettledHarness(testCase, after: failure)
        let playCalls = harness.playCallCount

        harness.controller.handleAppDidEnterBackground()
        harness.controller.handleAppWillEnterForeground()
        await harness.waitForAsync()

        #expect(harness.playCallCount == playCalls + 1)
        #expect(harness.lastAnalyticsPlayReason == PlaybackReason.resumeAfterForeground.rawValue)
    }

    // MARK: - A start waiting for the audio session

    /// A play made while another app holds the session, parked between retries.
    private static func makeDeferredStart(afterAnError: Bool = false) async throws -> PlayerControllerTestHarness {
        let harness = PlayerControllerTestHarness.make(
            for: .audioPlayerController,
            sessionActivationRetryDelay: .seconds(600)
        )
        if afterAnError {
            harness.mockPlayer.shouldAutoUpdateState = false
            harness.controller.play()
            fail(harness)
            await harness.waitUntil { !harness.streamErrorEvents.isEmpty && harness.controller.state.isError }
            try #require(!harness.streamErrorEvents.isEmpty && harness.controller.state.isError)
        }
        let playCalls = harness.playCallCount
        harness.mockSession.setActiveError = MockAudioSession.cannotInterruptOthersError()
        harness.mockSession.shouldThrowOnSetActive = true
        harness.controller.play()
        try #require(harness.audioController?.debugState.sessionActivationRetryInFlight == true)
        try #require(harness.playCallCount == playCalls)
        return harness
    }

    @Test("An interruption keeps a start that is waiting for the session, and its end starts it once", arguments: [true, false])
    func interruptionKeepsADeferredStart(shouldResume: Bool) async throws {
        let harness = try await Self.makeDeferredStart()

        harness.postInterruptionBegan(shouldResume: false)
        await harness.waitForAsync()
        #expect(harness.controller.isPlaybackRequested)
        #expect(Self.stops(harness).isEmpty)

        harness.mockSession.shouldThrowOnSetActive = false
        harness.postInterruptionEnded(shouldResume: shouldResume)
        await harness.waitUntil { harness.playCallCount > 0 }
        await harness.waitForAsync()
        #expect(harness.playCallCount == 1)
    }

    /// After an error, the player has not been started again and still reports it.
    @Test("Unplugging cancels a start that is waiting for the session", arguments: [false, true])
    func unplugCancelsADeferredStart(afterAnError: Bool) async throws {
        let harness = try await Self.makeDeferredStart(afterAnError: afterAnError)
        let playCalls = harness.playCallCount

        harness.postRouteChange(reason: .oldDeviceUnavailable)
        await harness.waitForAsync()
        #expect(!harness.controller.isPlaybackRequested)

        harness.mockSession.shouldThrowOnSetActive = false
        harness.postInterruptionEnded(shouldResume: false)
        await harness.waitForAsync()
        #expect(harness.playCallCount == playCalls, "The deferred start came back on the speaker")
    }
}
#endif
