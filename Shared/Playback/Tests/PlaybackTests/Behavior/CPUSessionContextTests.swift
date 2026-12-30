//
//  CPUSessionContextTests.swift
//  Playback
//
//  Tests that a CPU session is split when the app changes context while a play
//  is still connecting. The session opens at `play()`, before any audio, so a
//  switch in that window has to reach it just as one during playback does.
//
//  No sample is injected: the monitor takes its first one as soon as its task
//  runs, so draining the main actor gives each side of a switch something to
//  report.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

#if os(iOS) || os(tvOS)
import AnalyticsTesting
import PlaybackTestUtilities
import SwiftUI
import Testing
@testable import Playback
@testable import PlaybackCore

/// Scene phases around a `play()` that never reaches audio, and the CPU
/// sessions they owe.
struct ConnectingPhaseCase: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var phasesBeforePlay: [ScenePhase] = []
    let phasesWhileConnecting: [ScenePhase]
    let expected: [CPUSessionSummary]
}

/// The part of a `CPUSessionEvent` that a context switch determines.
struct CPUSessionSummary: Equatable, Sendable {
    let context: PlaybackContext
    let endReason: CPUSessionEndReason
}

private nonisolated let connectingPhaseCases = [
    ConnectingPhaseCase(
        testDescription: "backgrounded while connecting",
        phasesWhileConnecting: [.inactive, .background],
        expected: [
            CPUSessionSummary(context: .foreground, endReason: .backgrounded),
            CPUSessionSummary(context: .background, endReason: .userStopped),
        ]
    ),
    ConnectingPhaseCase(
        testDescription: "backgrounded and back while connecting",
        phasesWhileConnecting: [.background, .active],
        expected: [
            CPUSessionSummary(context: .foreground, endReason: .backgrounded),
            CPUSessionSummary(context: .background, endReason: .foregrounded),
            CPUSessionSummary(context: .foreground, endReason: .userStopped),
        ]
    ),
    ConnectingPhaseCase(
        testDescription: "started in the background, foregrounded while connecting",
        phasesBeforePlay: [.background],
        phasesWhileConnecting: [.active],
        expected: [
            CPUSessionSummary(context: .background, endReason: .foregrounded),
            CPUSessionSummary(context: .foreground, endReason: .userStopped),
        ]
    ),
]

@Suite("CPU Session Context Tests")
@MainActor
struct CPUSessionContextTests {

    /// A harness whose player stays in `.loading` after `play()`.
    private func makeConnectingHarness() async -> PlayerControllerTestHarness {
        let harness = PlayerControllerTestHarness.make(for: .audioPlayerController)
        await harness.reset()
        harness.mockPlayer.shouldAutoUpdateState = false
        harness.mockPlayer.state = .loading
        return harness
    }

    private func summaries(_ harness: PlayerControllerTestHarness) -> [CPUSessionSummary] {
        harness.mockAnalytics.typedEvents(ofType: CPUSessionEvent.self).map {
            CPUSessionSummary(context: $0.context, endReason: $0.endReason)
        }
    }

    @Test("A scene phase entered before the first audio splits the CPU session", arguments: connectingPhaseCases)
    func scenePhaseWhileConnectingSplitsSession(testCase: ConnectingPhaseCase) async {
        let harness = await makeConnectingHarness()
        testCase.phasesBeforePlay.forEach(harness.enterScenePhase)

        harness.controller.play()
        await harness.waitForAsync()
        #expect(!harness.controller.isPlaying, "The scenario needs a play that has not reached audio")

        for phase in testCase.phasesWhileConnecting {
            harness.enterScenePhase(phase)
            await harness.waitForAsync()
        }
        harness.controller.stop()

        #expect(summaries(harness) == testCase.expected)
    }

    @Test("Scene phases record no CPU session when none is open")
    func scenePhaseWithoutSessionRecordsNothing() async throws {
        let harness = await makeConnectingHarness()

        for phase in [ScenePhase.background, .active, .background] {
            harness.enterScenePhase(phase)
            await harness.waitForAsync()
        }

        #expect(try !#require(harness.audioController).cpuSessionIsActive)
        #expect(summaries(harness).isEmpty)
    }

    #if os(iOS)
    @Test("The iOS lifecycle handlers split the CPU session before the first audio too")
    func lifecycleHandlersWhileConnectingSplitSession() async {
        let harness = await makeConnectingHarness()

        harness.controller.play()
        await harness.waitForAsync()
        harness.controller.handleAppDidEnterBackground()
        await harness.waitForAsync()
        harness.controller.handleAppWillEnterForeground()
        await harness.waitForAsync()
        harness.controller.stop()

        #expect(summaries(harness) == [
            CPUSessionSummary(context: .foreground, endReason: .backgrounded),
            CPUSessionSummary(context: .background, endReason: .foregrounded),
            CPUSessionSummary(context: .foreground, endReason: .userStopped),
        ])
    }
    #endif
}
#endif
