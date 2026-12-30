//
//  PlayPausePressGate.swift
//  Playback
//
//  Tells one press of the Apple TV remote's Play/Pause button, delivered to the
//  app twice, from two presses.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

/// Spots the second delivery of one Play/Pause press.
///
/// On tvOS a press can reach the app through the focused view's `onPlayPauseCommand` and through the
/// remote command center. Apple does not say whether one press uses both. If it does, the two toggles
/// cancel out and the button seems dead, so a delivery soon after one from the *other* path is treated
/// as the same press. Two deliveries from the same path are always two presses.
///
/// Only the TV app has a view path, so on every other platform nothing is ever a second delivery.
struct PlayPausePressGate {
    /// How a press reached the controller.
    enum Path {
        /// The focused view's `onPlayPauseCommand`.
        case view
        /// A play, pause or toggle command from the remote command center.
        case remoteCommand
    }

    /// How soon after a press the other path's delivery still belongs to it.
    static let window: Duration = .milliseconds(500)

    private let now: @Sendable () -> ContinuousClock.Instant
    private var lastPress: (path: Path, time: ContinuousClock.Instant, cancelledStart: Bool)?

    init(now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.now = now
    }

    /// Whether a delivery through `path` belongs to a press already handled through the other one.
    func isSecondDelivery(via path: Path) -> Bool {
        guard let lastPress, lastPress.path != path else { return false }
        return lastPress.time.duration(to: now()) < Self.window
    }

    /// Whether a remote play belongs to a press whose view toggle has just cancelled a start.
    ///
    /// While a stream connects, the view's toggle means stop, but the system shows paused and sends play.
    /// The explicit command says what the button offered, so the start has to go on.
    var remotePlayRestoresStart: Bool {
        isSecondDelivery(via: .remoteCommand) && lastPress?.cancelledStart == true
    }

    /// Records a press that was acted on. Call it after acting: starting playback can hold the main actor
    /// longer than the window, and the second delivery waits behind it.
    ///
    /// - Parameter cancelledStart: Whether the press stopped a stream that was not playing yet.
    mutating func recordPress(via path: Path, cancelledStart: Bool = false) {
        lastPress = (path, now(), cancelledStart)
    }
}
