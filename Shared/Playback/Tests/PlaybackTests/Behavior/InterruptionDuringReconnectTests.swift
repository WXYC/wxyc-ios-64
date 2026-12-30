//
//  InterruptionDuringReconnectTests.swift
//  Playback
//
//  Unplugging headphones and audio session interruptions that arrive while a play
//  request stands but no audio is coming out: connecting, reconnecting, or out of
//  retries. The stream can come back by itself in the first two, and in the holding
//  pattern, so all of them have to be stopped as if audio were playing (#1254).
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

#if os(iOS)
import Testing
import Foundation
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
        /// `AudioPlayerController` is in its holding pattern over an errored player;
        /// `RadioPlayerController` has given up, with the request still standing.
        case retriesExhausted
    }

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
            backoffTimer: ExponentialBackoff(initialWaitTime: 600, maximumWaitTime: 600, maximumAttempts: 1)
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
        case .retriesExhausted:
            await startPlaying(harness)
            harness.simulateStall()
            harness.mockPlayer.simulateStateChange(to: .error(.connectionFailed("lost")))
            await harness.waitUntil { harness.streamErrorEvents.contains { $0.errorType == .backoffExhausted } }
            try #require(harness.streamErrorEvents.contains { $0.errorType == .backoffExhausted })
        }
        await harness.waitForAsync()
        try #require(!harness.controller.isPlaying)
        return harness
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

    @Test("Unplugging stops a silent play request, and replugging resumes it", arguments: PlayerControllerTestCase.allCases, SilentPhase.allCases)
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

    @Test("An interruption stops a silent play request, and its end resumes it once", arguments: PlayerControllerTestCase.allCases, SilentPhase.allCases)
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

    // MARK: - A start waiting for the audio session

    /// A play made while another app holds the session, parked between retries.
    private static func makeDeferredStart() throws -> PlayerControllerTestHarness {
        let harness = PlayerControllerTestHarness.make(
            for: .audioPlayerController,
            sessionActivationRetryDelay: .seconds(600)
        )
        harness.mockSession.setActiveError = MockAudioSession.cannotInterruptOthersError()
        harness.mockSession.shouldThrowOnSetActive = true
        harness.controller.play()
        try #require(harness.audioController?.debugState.sessionActivationRetryInFlight == true)
        try #require(harness.playCallCount == 0)
        return harness
    }

    @Test("An interruption keeps a start that is waiting for the session, and its end starts it once", arguments: [true, false])
    func interruptionKeepsADeferredStart(shouldResume: Bool) async throws {
        let harness = try Self.makeDeferredStart()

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

    @Test("Unplugging cancels a start that is waiting for the session")
    func unplugCancelsADeferredStart() async throws {
        let harness = try Self.makeDeferredStart()

        harness.postRouteChange(reason: .oldDeviceUnavailable)
        await harness.waitForAsync()
        #expect(!harness.controller.isPlaybackRequested)

        harness.mockSession.shouldThrowOnSetActive = false
        harness.postInterruptionEnded(shouldResume: false)
        await harness.waitForAsync()
        #expect(harness.playCallCount == 0, "The deferred start came back on the speaker")
    }
}
#endif
