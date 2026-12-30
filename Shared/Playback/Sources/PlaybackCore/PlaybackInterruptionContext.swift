//
//  PlaybackInterruptionContext.swift
//  PlaybackCore
//
//  The mandatory, non-divergent state `PlaybackInterruptionRouteHandler` reads
//  and writes on whichever controller owns it. `AudioPlayerController` and
//  `RadioPlayerController` each conform directly (#804), so a construction
//  site passes `context: self` instead of re-deriving seven individual
//  accessor closures. Deliberately narrow — this is not a general delegate
//  for the controllers' full surface (that's `PlaybackController`): the six
//  places the two controllers genuinely differ during interruption/route
//  handling stay separate optional hook closures on the handler's
//  initializer, not requirements here.
//
//  Created by Jake Bromberg on 08/10/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

#if os(iOS) || os(tvOS)
import Foundation

/// Narrow, package-scoped read/write surface `PlaybackInterruptionRouteHandler`
/// needs from its owning controller. See the handler's own doc comment for
/// which of `wasPlayingBeforeRouteDisconnect` / `sessionID` / `playbackDuration`
/// each existing call site threads through.
@MainActor
package protocol PlaybackInterruptionContext: AnyObject {
    /// Whether a play request stands: from `play(reason:)` until a teardown, through
    /// connecting, stalls, reconnects and errors.
    ///
    /// Not `isPlaying`, which is false while a reconnect is under way, and not
    /// `isPlaybackRequested`, which is false for an errored player. Audio can come back
    /// by itself in both, so an interruption or unplug has to stop both.
    var playbackIntended: Bool { get }

    /// Whether a requested start is still waiting for the audio session, so the player
    /// has not been started. The end of an interruption is what starts it.
    var isStartAwaitingSessionActivation: Bool { get }

    /// The controller's current per-listen session id (#665), for the shared `PlaybackStoppedEvent`.
    var sessionID: String? { get }

    /// The controller's current playback duration, for the shared `PlaybackStoppedEvent`.
    var playbackDuration: TimeInterval { get }

    /// Whether playback was active immediately before the last route disconnect.
    /// Stays controller-owned rather than handler-owned — `play()` and
    /// `PlaybackStopTeardown` also touch it — so this is threaded through
    /// as a get/set pair rather than the handler holding its own copy.
    var wasPlayingBeforeRouteDisconnect: Bool { get set }

    /// Tears playback down for the given reason (`.interruptionBegan` /
    /// `.routeDisconnected`).
    ///
    /// Deliberately the non-reporting half of the pair: this handler captures
    /// its own `PlaybackStoppedEvent` immediately before each call, so routing
    /// these through `stop(reason:)` would double-count the listen. That the
    /// handler's predicate differs from the controller's is #938, not this.
    func tearDown(reason: PlaybackReason)

    /// (Re)starts playback for the given reason (`.resumeAfterInterruption` / `.resumeAfterRouteReconnect`).
    func play(reason: PlaybackReason) throws
}
#endif
