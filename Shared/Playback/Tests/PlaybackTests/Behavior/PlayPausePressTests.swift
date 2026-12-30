//
//  PlayPausePressTests.swift
//  Playback
//
//  One press of the Apple TV remote's Play/Pause button may arrive both as the
//  focused view's `onPlayPauseCommand` and as a remote command. It must count
//  once, while real second presses still count.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

#if os(iOS) || os(tvOS)
import os
import Testing
import PlaybackTestUtilities
@testable import Playback
@testable import PlaybackCore

/// One way a press reaches the controller.
enum PressDelivery: Sendable {
    case view, remoteToggle, remotePlay, remotePause, appButton

    @MainActor
    func send(to controller: AudioPlayerController) {
        switch self {
        case .view: controller.toggle(reason: .tvOSCommand)
        case .remoteToggle: controller.handleRemoteToggleCommand()
        case .remotePlay: controller.handleRemotePlayCommand()
        case .remotePause: controller.handleRemotePauseCommand()
        case .appButton: controller.toggle(reason: .test)
        }
    }
}

/// Deliveries at given milliseconds, and how many of them should count as presses.
struct PressCase: Sendable, CustomTestStringConvertible {
    let name: String
    var startsPlaying = true
    let deliveries: [(PressDelivery, at: Int)]
    let presses: Int
    var testDescription: String { name }
}

nonisolated private let oncePressed: [PressCase] = [
    PressCase(name: "playing: view, then remote toggle", deliveries: [(.view, 0), (.remoteToggle, 100)], presses: 1),
    PressCase(name: "playing: remote toggle, then view", deliveries: [(.remoteToggle, 0), (.view, 100)], presses: 1),
    PressCase(name: "stopped: view, then remote toggle", startsPlaying: false, deliveries: [(.view, 0), (.remoteToggle, 100)], presses: 1),
    PressCase(name: "stopped: remote toggle, then view", startsPlaying: false, deliveries: [(.remoteToggle, 0), (.view, 100)], presses: 1),
    PressCase(name: "playing: remote pause, then view", deliveries: [(.remotePause, 0), (.view, 100)], presses: 1),
    PressCase(name: "stopped: remote play, then view", startsPlaying: false, deliveries: [(.remotePlay, 0), (.view, 100)], presses: 1),
    PressCase(name: "stopped: view, then remote play", startsPlaying: false, deliveries: [(.view, 0), (.remotePlay, 100)], presses: 1),
    PressCase(name: "stopped: a remote pause with nothing to pause, then view", startsPlaying: false, deliveries: [(.remotePause, 0), (.view, 100)], presses: 1),
    PressCase(name: "at the end of the window", deliveries: [(.view, 0), (.remoteToggle, 499)], presses: 1),
]

nonisolated private let twicePressed: [PressCase] = [
    PressCase(name: "two quick presses, each delivered twice", deliveries: [(.view, 0), (.remoteToggle, 10), (.view, 200), (.remoteToggle, 210)], presses: 2),
    PressCase(name: "two quick presses, the second path late", deliveries: [(.view, 0), (.view, 200), (.remoteToggle, 210), (.remoteToggle, 220)], presses: 2),
    PressCase(name: "two quick view presses", deliveries: [(.view, 0), (.view, 100)], presses: 2),
    PressCase(name: "two quick remote toggles, as on iOS", deliveries: [(.remoteToggle, 0), (.remoteToggle, 100)], presses: 2),
    PressCase(name: "remote pause, then remote play, as on iOS", deliveries: [(.remotePause, 0), (.remotePlay, 100)], presses: 2),
    PressCase(name: "a remote toggle, then the app's own button", deliveries: [(.remoteToggle, 0), (.appButton, 100)], presses: 2),
    PressCase(name: "view, then remote, outside the window", deliveries: [(.view, 0), (.remoteToggle, 500)], presses: 2),
    PressCase(name: "remote, then view, outside the window", deliveries: [(.remoteToggle, 0), (.view, 500)], presses: 2),
]

/// What the player is doing when the button is pressed.
enum PressSituation: String, CaseIterable, Sendable {
    /// The first connect: asked for, no sound yet.
    case connecting
    /// A stall, with the controller retrying underneath.
    case reconnecting
    /// The player failed, and the request still stands.
    case errored
    case playing
}

/// One press, by the deliveries it arrives as, with the events and the outcome it should have.
struct UnsettledPressCase: Sendable, CustomTestStringConvertible {
    let situation: PressSituation
    let deliveries: [PressDelivery]
    let events: [String]
    let keepsPlaying: Bool
    var testDescription: String { "\(situation): \(deliveries.map { "\($0)" }.joined(separator: ", then "))" }
}

nonisolated private let unsettledPresses: [UnsettledPressCase] =
    [PressSituation.connecting, .reconnecting].flatMap { situation in [
        // A toggle alone cancels the start (Sentry IOS-4K/4M/4N).
        UnsettledPressCase(situation: situation, deliveries: [.view], events: ["stop"], keepsPlaying: false),
        UnsettledPressCase(situation: situation, deliveries: [.remoteToggle], events: ["stop"], keepsPlaying: false),
        UnsettledPressCase(situation: situation, deliveries: [.remoteToggle, .view], events: ["stop"], keepsPlaying: false),
        UnsettledPressCase(situation: situation, deliveries: [.view, .remoteToggle], events: ["stop"], keepsPlaying: false),
        UnsettledPressCase(situation: situation, deliveries: [.remotePause, .view], events: ["stop"], keepsPlaying: false),
        UnsettledPressCase(situation: situation, deliveries: [.view, .remotePause], events: ["stop"], keepsPlaying: false),
        // The system may show paused and send play, but the press still cancels the start and it stays stopped.
        // A remote play that comes first has already restarted the stream, so its event stands.
        UnsettledPressCase(situation: situation, deliveries: [.remotePlay, .view], events: ["play", "stop"], keepsPlaying: false),
        UnsettledPressCase(situation: situation, deliveries: [.view, .remotePlay], events: ["stop"], keepsPlaying: false),
        UnsettledPressCase(situation: situation, deliveries: [.view, .remotePlay, .remotePlay], events: ["stop"], keepsPlaying: false),
    ] } + [
        UnsettledPressCase(situation: .errored, deliveries: [.remotePause, .view], events: ["stop"], keepsPlaying: false),
        UnsettledPressCase(situation: .errored, deliveries: [.view, .remotePause], events: ["play"], keepsPlaying: true),
        UnsettledPressCase(situation: .errored, deliveries: [.remotePlay, .view], events: ["play"], keepsPlaying: true),
        UnsettledPressCase(situation: .errored, deliveries: [.view, .remotePlay], events: ["play"], keepsPlaying: true),
        UnsettledPressCase(situation: .errored, deliveries: [.remoteToggle, .view], events: ["play"], keepsPlaying: true),
        UnsettledPressCase(situation: .errored, deliveries: [.view, .remoteToggle], events: ["play"], keepsPlaying: true),
        // Playing already, a remote play changes nothing the listener hears, so the view's toggle still pauses.
        UnsettledPressCase(situation: .playing, deliveries: [.remotePlay, .view], events: ["play", "stop"], keepsPlaying: false),
    ]

@Suite("Play/Pause presses")
@MainActor
struct PlayPausePressTests {
    private let start = ContinuousClock.now
    private let clock: OSAllocatedUnfairLock<ContinuousClock.Instant>
    private let harness: PlayerControllerTestHarness
    private let controller: AudioPlayerController

    init() throws {
        let clock = OSAllocatedUnfairLock(initialState: start)
        self.clock = clock
        harness = .make(for: .audioPlayerController, now: { clock.withLock { $0 } })
        controller = try #require(harness.audioController)
    }

    private var recordedEvents: Int { harness.analyticsPlayCallCount + harness.analyticsStopCallCount }

    @Test("Each press counts once: it flips playback and records one event", arguments: oncePressed + twicePressed)
    func presses(_ testCase: PressCase) {
        // Playing starts as the TV app starts it, at the same instant as the first press, which it must not swallow.
        if testCase.startsPlaying { controller.play(reason: .tvOSCommand) }
        harness.mockAnalytics.reset()

        for (delivery, milliseconds) in testCase.deliveries {
            clock.withLock { $0 = start + .milliseconds(milliseconds) }
            delivery.send(to: controller)
        }

        #expect(recordedEvents == testCase.presses)
        let isFlipped = !testCase.presses.isMultiple(of: 2)
        #expect(controller.isPlaybackRequested == (testCase.startsPlaying != isFlipped))
        controller.tearDown(reason: .test)
    }

    @Test("One press while the player is not simply playing or stopped", arguments: unsettledPresses)
    func pressWhileUnsettled(_ testCase: UnsettledPressCase) async {
        await enter(testCase.situation)
        harness.mockAnalytics.reset()

        for (index, delivery) in testCase.deliveries.enumerated() {
            clock.withLock { $0 = start + .milliseconds(100 * index) }
            delivery.send(to: controller)
        }

        let events = harness.mockAnalytics.events.compactMap { event -> String? in
            switch event {
            case is PlaybackStartedEvent: "play"
            case is PlaybackStoppedEvent: "stop"
            default: nil
            }
        }
        #expect(events == testCase.events)
        #expect(controller.isPlaybackRequested == testCase.keepsPlaying)
        controller.tearDown(reason: .test)
    }

    /// Starts playback as the TV app does at launch, then brings the player to `situation`.
    private func enter(_ situation: PressSituation) async {
        let player = harness.mockPlayer
        if situation == .connecting {
            player.shouldAutoUpdateState = false
            player.state = .loading
        }
        controller.play(reason: .tvOSCommand)
        await harness.waitForAsync()

        switch situation {
        case .connecting:
            #expect(controller.isLoading)
        case .reconnecting:
            harness.simulateStall()
            await harness.waitUntil { controller.state == .stalled }
            #expect(controller.state == .stalled)
        case .errored:
            player.simulateStateChange(to: .error(.connectionFailed("lost")))
            await harness.waitUntil { !controller.isPlaybackRequested }
            #expect(!controller.isPlaybackRequested)
        case .playing:
            #expect(controller.isPlaying)
        }
    }

    @Test("A second delivery held up behind a slow start still belongs to the press")
    func slowStart() {
        let clock = clock
        harness.mockPlayer.onStateChange = { _, _ in clock.withLock { $0 += .seconds(2) } }

        controller.toggle(reason: .tvOSCommand)
        controller.handleRemoteToggleCommand()

        #expect(recordedEvents == 1)
        #expect(controller.isPlaybackRequested)
        controller.tearDown(reason: .test)
    }
}
#endif
