//
//  MP3Streamer.swift
//  Playback
//
//  Low-latency MP3 streaming player using AVAudioEngine.
//
//  Created by Jake Bromberg on 12/07/25.
//  Copyright © 2025 WXYC. All rights reserved.
//

import Foundation
import Logger
import Observation
@preconcurrency import AVFoundation
import Core
import PlaybackCore
import Analytics

/// Main audio streaming player that coordinates all components
@MainActor
@Observable
public final class MP3Streamer {
    // MARK: - Streams

    /// Creates a fresh stream of audio buffers for visualization.
    /// Yields at render rate (~60 times/sec). Each call returns a new stream.
    public func makeAudioBufferStream() -> AsyncStream<AVAudioPCMBuffer> {
        audioPlayer.makeRenderTapStream()
    }

    // MARK: - AudioPlayerProtocol Streams

    /// Internal state stream for AudioPlayerProtocol conformance
    internal let stateStreamInternal: AsyncStream<PlayerState>
    private let stateContinuationInternal: AsyncStream<PlayerState>.Continuation

    /// Internal event stream for AudioPlayerProtocol conformance
    internal let eventStreamInternal: AsyncStream<AudioPlayerInternalEvent>
    internal let eventContinuationInternal: AsyncStream<AudioPlayerInternalEvent>.Continuation

    public private(set) var streamingState: StreamingAudioState = .idle {
        didSet {
            if streamingState != oldValue {
                Log(.info, category: .playback, "State: \(oldValue) → \(streamingState)")
                stateContinuationInternal.yield(state)
            }
        }
    }

    /// The current player state (AudioPlayerProtocol)
    public var state: PlayerState {
        switch streamingState {
        case .idle, .paused:
            return .idle
        case .connecting, .buffering, .reconnecting:
            return .loading
        case .playing:
            return .playing
        case .stalled:
            return .stalled
        case .error(let error):
            return .error(.unknown(error.localizedDescription))
        }
    }

    public var volume: Float {
        get { audioPlayer.volume }
        set { audioPlayer.volume = newValue }
    }

    /// Output gain applied to the stream, in decibels. `0` is unity (no boost).
    /// Forwarded to the underlying `AudioEnginePlayer`'s gain stage.
    public var gainDecibels: Float {
        get { audioPlayer.gainDecibels }
        set { audioPlayer.gainDecibels = newValue }
    }

    /// The stream URL this streamer is configured for
    private let streamURL: URL

    // MARK: - Private Properties

    @ObservationIgnored
    public let configuration: MP3StreamerConfiguration
    @ObservationIgnored
    private let httpClient: any HTTPStreamClientProtocol
    /// The decoder generation currently attached to the stream. `internal`, not
    /// part of the public API — readable so tests (`@testable import`) can tell
    /// by identity whether a recovery path replaced it. See issue #1130.
    @ObservationIgnored
    internal private(set) var mp3Decoder: MP3StreamDecoder
    @ObservationIgnored
    private let bufferQueue: PCMBufferQueue
    @ObservationIgnored
    internal let audioPlayer: any AudioEnginePlayerProtocol

    @ObservationIgnored
    internal var backoffTimer: ExponentialBackoff
    @ObservationIgnored
    private var reconnectTask: Task<Void, Never>?
    /// The deferred connect Task enqueued by `play()`. Stored so a racing `stop()`
    /// (or a superseding `play()`) can cancel it before it connects — otherwise a
    /// stopped streamer gets resurrected into `.buffering` with a live watchdog.
    /// See issue #488.
    @ObservationIgnored
    private var startupConnectTask: Task<Void, Never>?
    @ObservationIgnored
    private var startupWatchdogTask: Task<Void, Never>?
    /// The sleep behind the startup watchdog's deadline. Defaults to the real
    /// wall clock; tests substitute a gate so the deadline is driven by an
    /// explicit signal instead of racing scheduler latency against whatever
    /// async event the watchdog's outcome depends on (e.g.
    /// `isWaitingForConnectivity`). See issue #787.
    ///
    /// Must throw only on cancellation: `armStartupWatchdog()` cannot tell a
    /// deadline that elapsed from a sleep that failed, so it treats every thrown
    /// error as "no deadline" and declines to escalate.
    @ObservationIgnored
    private let startupWatchdogSleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored
    private var httpEventTask: Task<Void, Never>?
    @ObservationIgnored
    private var playerEventTask: Task<Void, Never>?
    @ObservationIgnored
    private var decoderConsumerTask: Task<Void, Never>?

    /// Per-kind forwarded-error counts for the CURRENT decoder generation, keyed on
    /// ``MP3DecoderError/Kind`` so a flood of one failure kind cannot mask the first
    /// occurrence of another. Cleared by `startDecoderConsumer()`. See #1036.
    @ObservationIgnored
    private var decoderErrorCounts: [MP3DecoderError.Kind: Int] = [:]
    @ObservationIgnored
    private let analytics: AnalyticsService?
    @ObservationIgnored
    private var playbackTimer = Timer.start()
    /// Whether this instance holds a live analytics sink. `internal`, not part
    /// of the public API — exposed so tests (`@testable import`) can assert
    /// that a controller-wrapped instance was constructed with `analytics:
    /// nil`, since the wrapping `AudioPlayerController` is expected to be the
    /// sole emitter of playback analytics (#669).
    var hasAnalyticsSink: Bool { analytics != nil }
    /// Whether the `.firstAudio` success event has already been emitted for the
    /// current playback session. Set once when buffering first crosses into
    /// `.playing`; it deliberately survives reconnect recovery (so a reconnect
    /// does not double-count a start) and is reset only on a fresh `play()` or
    /// `stop()`. See issue #513.
    @ObservationIgnored
    private var hasEmittedFirstAudio = false
    /// Whether the engine is still playing audio from a connection that was lost during
    /// `.playing`, so chunks of it that are still being decoded can join on without a gap.
    /// Read only while `.reconnecting`. Ends when the engine runs dry, when stream I/O is
    /// reset, or when the next connection opens.
    @ObservationIgnored
    private var isPlayingOutLostConnection = false
    /// Whether the HTTP layer's outstanding task is currently parked waiting for
    /// network connectivity (`URLSession`'s `taskIsWaitingForConnectivity`
    /// delegate callback, surfaced as `HTTPStreamEvent.waitingForConnectivity`).
    /// Gates the startup watchdog: a task known to be parked on a down network
    /// is left alone to self-resume rather than torn down and reconnected into
    /// another park. Cleared whenever the outstanding task resolves one way or
    /// another (`.connected`/`.disconnected`/`.error`) or a fresh session begins
    /// (`play()`/`stop()`). `internal`, not part of the public API — exposed so
    /// tests (`@testable import`) can assert the gate. See issue #697.
    @ObservationIgnored
    internal private(set) var isWaitingForConnectivity = false
    /// Monotonic clock started the moment the current park episode began (the
    /// first `.waitingForConnectivity` observed since the last resolution).
    /// `nil` when not parked. Backs the `duration` reported on
    /// `.extendedOfflinePark`. See issue #699.
    @ObservationIgnored
    private var offlineParkTimer: Core.Timer?
    /// Number of times `handleStartupTimeout()` has deferred while parked for
    /// the current episode. Reset alongside `offlineParkTimer`. See issue #699.
    @ObservationIgnored
    private var offlineParkReArmCount = 0
    /// Whether `.extendedOfflinePark` has already fired for the current park
    /// episode. Keeps the signal to at most one emission per episode — not one
    /// per ~`startupTimeout`-second re-arm — so it stays low-rate. See #699.
    @ObservationIgnored
    private var hasEmittedExtendedOfflinePark = false
    /// Number of watchdog re-arms while parked before `.extendedOfflinePark`
    /// fires. Two re-arms means the park has outlasted roughly two
    /// `startupTimeout` windows — long enough to call it "extended" rather
    /// than the brief park a route handover or a momentary Wi-Fi drop
    /// produces. See issue #699.
    private static let extendedParkReArmThreshold = 2

    // Output format for decoded audio
    private static let outputFormat: AVAudioFormat = {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 44100,
            channels: 2,
            interleaved: false
        ) else {
            fatalError("Failed to create audio format")
        }
        return format
    }()

    // MARK: - Initialization

    public init(
        configuration: MP3StreamerConfiguration,
        httpClient: (any HTTPStreamClientProtocol)? = nil,
        audioPlayer: (any AudioEnginePlayerProtocol)? = nil,
        backoffTimer: ExponentialBackoff = .default,
        analytics: AnalyticsService? = nil,
        startupWatchdogSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.configuration = configuration
        self.backoffTimer = backoffTimer
        self.analytics = analytics
        self.startupWatchdogSleep = startupWatchdogSleep

        // Initialize state stream for AudioPlayerProtocol
        (self.stateStreamInternal, self.stateContinuationInternal) = AsyncStream.makeStream(of: PlayerState.self)

        // Initialize event stream for AudioPlayerProtocol
        (self.eventStreamInternal, self.eventContinuationInternal) = AsyncStream.makeStream(of: AudioPlayerInternalEvent.self)

        // Create buffer queue
        self.bufferQueue = PCMBufferQueue(
            capacity: configuration.bufferQueueSize,
            minimumBuffersBeforePlayback: configuration.minimumBuffersBeforePlayback
        )

        // Use injected dependencies or create defaults
        self.audioPlayer = audioPlayer ?? AudioEnginePlayer(format: Self.outputFormat)

        self.mp3Decoder = MP3StreamDecoder()

        self.httpClient = httpClient ?? HTTPStreamClient(
            url: configuration.url,
            configuration: configuration
        )

        self.streamURL = configuration.url

        // Start listening to event streams
        startEventListeners()
    }

    private func startEventListeners() {
        // Listen to HTTP events
        httpEventTask = Task { [weak self] in
            guard let self else { return }
            for await event in self.httpClient.eventStream {
                guard !Task.isCancelled else { break }
                await self.handleHTTPEvent(event)
            }
        }

        // Listen to audio player events
        playerEventTask = Task { [weak self] in
            guard let self else { return }
            for await event in self.audioPlayer.eventStream {
                guard !Task.isCancelled else { break }
                await self.handlePlayerEvent(event)
            }
        }

        startDecoderConsumer()
    }

    private func startDecoderConsumer() {
        // Pin the generation being consumed. `resetStreamIO()` replaces `mp3Decoder`
        // wholesale, so re-reading `self.mp3Decoder` inside the loop could drift onto a
        // successor mid-stream.
        // Bind the STREAMS, not the decoder. `AsyncStream` is a value type sharing storage
        // with its continuation, so the child loops below hold no reference to the decoder
        // itself. Capturing the decoder strongly would invert the ownership `resetStreamIO()`
        // relies on — its comment argues the old decoder's `deinit` finishes the buffer
        // continuation and so ends the loop, which cannot happen if the loop is what keeps
        // the decoder alive.
        let bufferStream = mp3Decoder.decodedBufferStream
        let errorStream = mp3Decoder.errorStream

        // The throttle counts belong to this decoder generation. A post-reset decoder is a
        // fresh failure episode — and, per #1036, the generation most likely to be in
        // trouble — so it must not inherit its predecessor's suppression.
        //
        // Approximate rather than exact: cancelling the old consumer is not synchronous
        // teardown, so a handler already suspended when this runs can credit the new
        // generation with at most a handful of its predecessor's occurrences. Harmless —
        // occurrence 2 is still a power of two, so a straggler can shift the series but
        // never suppress the new generation's first forwarded event.
        decoderErrorCounts.removeAll()

        // Both decoder streams are consumed by ONE task, so `resetStreamIO()`'s existing
        // cancel-and-restart covers the error consumer for free. A separately tracked error
        // task would outlive a decoder replacement and leave every post-reset decoder
        // unheard — which is the #1036 bug itself, recreated one layer up.
        decoderConsumerTask = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    for await buffer in bufferStream {
                        guard !Task.isCancelled, let self else { break }
                        await self.handleDecodedBuffer(buffer)
                    }
                }
                group.addTask {
                    for await error in errorStream {
                        guard !Task.isCancelled, let self else { break }
                        await self.handleDecoderError(error)
                    }
                }
            }
        }
    }

    /// Forwards a decoder failure to the controller as an `.error` internal event, on a
    /// geometric throttle.
    ///
    /// `bufferAllocationFailed` is raised inside `convertToPCM()`, which runs once per
    /// packet callback, so an unthrottled forward would emit one analytics event per failed
    /// conversion for the life of the session. The 1st, 2nd, 4th, 8th … occurrence of each
    /// kind is forwarded — the same geometric shape `MP3StreamDecoder` already uses for its
    /// backlog reports, rather than a third pattern — so volume stays bounded while a
    /// worsening failure still reads as worse.
    ///
    /// These forwards are informational: unlike every other `.error` yield in this type they
    /// set no state and trigger no recovery. `AudioPlayerController` does disarm its
    /// silent-startup watchdog on any `.error` (#518), which is harmless here only because
    /// this streamer's own startup watchdog fires first and owns the recovery for the
    /// nil-converter case. That rests on an unasserted ordering — `MP3StreamerConfiguration`
    /// `.startupTimeout` defaults to 12s against the controller's 15s deadline — so raising
    /// the former past the latter would let a decoder error disarm the controller's
    /// escalation without this streamer's own having fired yet. Recovery for these failures
    /// belongs there, not here. See #1036.
    private func handleDecoderError(_ decoderError: MP3DecoderError) {
        // `backlogOverflow` is deliberately NOT forwarded: it already reports itself to
        // `ErrorReporting.shared` on a geometric throttle of its own, so forwarding it here
        // too would report one occurrence through two channels and double-count the ones
        // that pass that throttle. One path, counted once.
        //
        // Note this is an accounting argument, not a severity one — a dropped 4 MB backlog
        // is a far larger audio gap than a single failed PCM allocation, which IS forwarded.
        // The exclusion is about where overflow is counted, not about it mattering less.
        guard decoderError.kind != .backlogOverflow else { return }

        // Counts occurrences the consumer OBSERVES, which under a real flood is fewer
        // than the decoder raises: `errorStream` is `.bufferingNewest(4)`, so it already
        // sheds load before this point. The throttle bounds what survives that; the two
        // compose, and neither alone is a guarantee about decoder-side volume.
        let occurrence = (decoderErrorCounts[decoderError.kind] ?? 0) + 1
        decoderErrorCounts[decoderError.kind] = occurrence
        guard occurrence & (occurrence - 1) == 0 else { return }

        eventContinuationInternal.yield(.error(decoderError))
    }

    /// Pushes `error` through the live decoder's error stream, exercising the real
    /// consume-throttle-forward path rather than mocking past it.
    ///
    /// A test seam; see ``MP3StreamDecoder/deliverSyntheticError(_:)``.
    func deliverSyntheticDecoderError(_ error: MP3DecoderError) {
        mp3Decoder.deliverSyntheticError(error)
    }

    // MARK: - Public Methods

    /// Start streaming and playing audio
    public func play() {
        Log(.info, category: .playback, "MP3Streamer play() called (current state: \(streamingState))")
        if streamingState == .playing {
            analytics?.capture(PlaybackStartedEvent(reason: "already playing (local)"))
            return
        }

        // If paused, just resume playback
        if case .paused = streamingState {
            do {
                analytics?.capture(PlaybackStartedEvent(reason: "mp3Streamer play"))
                try audioPlayer.play()
                streamingState = .playing
            } catch {
                Log(.error, category: .playback, "Failed to resume from pause: \(error)")
                streamingState = .error(error)
                eventContinuationInternal.yield(.error(error))
            }
            return
        }

        // If in a stuck state (connecting, buffering, stalled, reconnecting, error),
        // perform a non-blocking teardown before reconnecting. The teardown is moved
        // into the async Task to avoid blocking the main thread — previously stop()
        // was called synchronously here, which could deadlock when the decoder queue
        // was busy with a long conversion loop (0x8BADF00D watchdog kill).
        let needsTeardown = streamingState != .idle
        if needsTeardown {
            Log(.info, category: .playback, "Resetting from \(streamingState) to reconnect")
            // Cancel any pending reconnect task eagerly to prevent it from racing
            // with the new connection attempt. This is safe and non-blocking.
            reconnectTask?.cancel()
            reconnectTask = nil
        }

        // Connect and start streaming
        analytics?.capture(PlaybackStartedEvent(reason: "mp3Streamer play"))
        playbackTimer = Timer.start()
        // Fresh session: the next buffering→playing crossing should count as a
        // new successful start.
        hasEmittedFirstAudio = false
        resetOfflineParkTracking()
        streamingState = .connecting

        // Supersede any deferred connect Task still pending from a prior play(),
        // then store this one so a racing stop() can cancel it (issue #488).
        startupConnectTask?.cancel()
        startupConnectTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            if needsTeardown {
                // Tear down stream I/O without cancelling this Task (resetStreamIO
                // does not touch startupConnectTask — a self-cancel here would defeat
                // the purpose). Then restore .connecting and reset the backoff ramp:
                // resetStreamIO() does not reset the backoff, and this branch no
                // longer routes through stop() which used to, so without this an
                // interrupted mid-reconnect ramp would carry over.
                resetStreamIO()
                streamingState = .connecting
                backoffTimer.reset()
            }
            // A stop() (or superseding play()) that landed while this Task was
            // pending cancels it; connect() is not cancellation-aware, so re-check
            // here before doing any I/O. Guarding on .connecting also aborts a Task
            // whose state was torn out from under it. See issue #488, Sentry IOS-31.
            guard streamingState == .connecting, !Task.isCancelled else { return }
            // Arm the startup watchdog once the (possibly torn-down) state has
            // settled back to .connecting, immediately before connecting.
            armStartupWatchdog()
            do {
                try await connectUnlessStopped()
                // State will transition to buffering as data arrives
            } catch {
                Log(.error, category: .playback, "Connection failed: \(error)")
                streamingState = .error(error)
                eventContinuationInternal.yield(.error(error))
            }
        }
    }

    /// Stop playback and disconnect from stream
    public func stop() {
        Log(.info, category: .playback, "MP3Streamer stop() called")
        cancelStartupWatchdog()
        // Cancel a deferred connect Task still pending from play() so a stop() that
        // races it can't leave the streamer resurrected (issue #488).
        startupConnectTask?.cancel()
        startupConnectTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil

        // .idle is assigned in exactly one place in this file: below, once a stop()
        // has run to completion. So streamingState != .idle means precisely "there is
        // still stream I/O to tear down" — an already-idle streamer has none, and a
        // redundant stop() must not repeat the decoder allocation and consumer Task
        // spawn resetStreamIO() does (issue #937). Same predicate, same name, as
        // play()'s stuck-state teardown check above.
        let needsTeardown = streamingState != .idle
        if needsTeardown {
            resetStreamIO()
        }

        streamingState = .idle
        backoffTimer.reset()
        // The session is over; the next play() starts a fresh first-audio window.
        hasEmittedFirstAudio = false
        resetOfflineParkTracking()
    }

    /// Connects, then disconnects again if `stop()` ran while the connect was in flight.
    ///
    /// `connect()` does not run on the main actor, so its request can start after
    /// `stop()` has already disconnected. An idle streamer drops that connection's events
    /// (see `handleHTTPEvent(_:)`), and the next `stop()` has nothing to tear down (#937),
    /// so nothing else would close it.
    private func connectUnlessStopped() async throws {
        try await httpClient.connect()
        if streamingState == .idle {
            httpClient.disconnect()
        }
    }

    /// Tears down the active stream I/O — disconnects HTTP, stops the audio engine,
    /// clears the buffer queue, and replaces the decoder with a fresh instance —
    /// without touching `startupConnectTask`, `streamingState`, or the backoff timer.
    /// Shared by `stop()` and `play()`'s stuck-state teardown so the latter does not
    /// self-cancel its own deferred connect Task. See issue #488. Also run by the
    /// startup watchdog's escalation, so its reconnect gets a fresh decoder (#1130).
    private func resetStreamIO() {
        httpClient.disconnect()
        audioPlayer.stop()
        bufferQueue.clear()
        replaceDecoder()
    }

    /// Discards the decoder, with everything it has not delivered yet, for a fresh one.
    private func replaceDecoder() {
        isPlayingOutLostConnection = false
        // Cancel the old decoder consumer and replace the decoder with a fresh instance.
        // This eliminates stale decoded buffers that may remain in the old decoder's
        // AsyncStream buffer (up to 32 frames with .bufferingOldest policy).
        // The old decoder's deinit calls bufferContinuation.finish(), cleanly terminating
        // the old consumer's for-await loop.
        decoderConsumerTask?.cancel()
        mp3Decoder.reset()
        mp3Decoder = MP3StreamDecoder()
        startDecoderConsumer()
    }

    /// Clears `isWaitingForConnectivity` together with the park-episode
    /// tracking it gates (`offlineParkTimer`, `offlineParkReArmCount`,
    /// `hasEmittedExtendedOfflinePark`) — they all describe the same episode
    /// and must go stale in lockstep, so a resolved park (or a fresh session)
    /// always starts the next episode from a clean slate. See issue #699.
    ///
    /// When it clears an in-progress park it also announces the falling park
    /// edge to the controller (`.connectivityWaitChanged(isWaiting: false)`), so
    /// the controller re-arms its deferred `silent_startup` watchdog and a
    /// genuine post-resume starve is caught rather than deferred forever.
    private func resetOfflineParkTracking() {
        let wasParked = isWaitingForConnectivity
        isWaitingForConnectivity = false
        offlineParkTimer = nil
        offlineParkReArmCount = 0
        hasEmittedExtendedOfflinePark = false
        if wasParked {
            eventContinuationInternal.yield(.connectivityWaitChanged(isWaiting: false))
        }
    }

    // MARK: - Event Handlers

    private func handleHTTPEvent(_ event: HTTPStreamEvent) async {
        // `stop()` cannot retract events the client has already queued, so a stopped
        // streamer still receives them. They belong to the session that ended: acting on
        // a queued `.connected` would restart buffering, and the `.disconnected` queued
        // behind it by `stop()` itself would then look like a lost connection and
        // reconnect (#1254). A connection that opens after `stop()` is closed by
        // `connectUnlessStopped()`.
        guard streamingState != .idle else { return }

        switch event {
        case .connected:
            Log(.info, category: .playback, "HTTP connected, starting buffering")
            // Whatever park the task was in has resolved into a real connection.
            resetOfflineParkTracking()
            // The server's response is the first evidence that an attempt worked.
            // `connect()` returning is not: it only starts the request, so resetting there
            // would restart the ramp on every attempt. Whether the reset should wait
            // longer still, for audio to play, is open in #1134.
            backoffTimer.reset()
            // Whatever the old connection's decoder still holds must not count toward
            // the new connection's threshold, or be parsed together with its data.
            if streamingState == .reconnecting {
                replaceDecoder()
            }
            streamingState = .buffering(bufferedCount: 0, requiredCount: configuration.minimumBuffersBeforePlayback)

        case .data(let data):
            mp3Decoder.decode(data: data)

        case .waitingForConnectivity:
            // The connect layer's authoritative "offline, not stalled" signal
            // (#697): the outstanding task is parked by the OS, not abandoned.
            // Recorded so the startup watchdog can tell this apart from a
            // connected-but-starved stream (Sentry IOS-31) and let the task
            // self-resume instead of tearing it down.
            Log(.warning, category: .playback, "Waiting for network connectivity")
            // The OS may redeliver this callback more than once for the same
            // still-parked task; only the first observation starts a fresh
            // episode's clock and announces the rising park edge to the
            // controller so it can defer its own watchdog (#699).
            if !isWaitingForConnectivity {
                offlineParkTimer = Timer.start()
                eventContinuationInternal.yield(.connectivityWaitChanged(isWaiting: true))
            }
            isWaitingForConnectivity = true

        case .disconnected:
            // Only reconnect from states where an unexpected disconnect is meaningful.
            // States like .connecting, .reconnecting, .idle, .paused, and .error must
            // not trigger reconnect — this prevents spurious reconnects from stale
            // .disconnected events that arrive after stop()/play() recovery cycles.
            resetOfflineParkTracking()
            switch streamingState {
            case .playing, .buffering, .stalled:
                Log(.warning, category: .playback, "HTTP disconnected unexpectedly")
                attemptReconnect()
            default:
                break
            }

        case .error(let error):
            Log(.error, category: .playback, "HTTP error: \(error)")
            resetOfflineParkTracking()
            // Same staleness gate as .disconnected above, for the same reason:
            // an .error that was already in flight when stop() ran must not
            // clobber .idle back to .error and start an unguarded reconnect
            // (#936). The admissible set is deliberately NOT identical to
            // .disconnected's, though: an .error during .connecting or
            // .reconnecting is a live, meaningful connect failure — the
            // ordinary connect-failure path — not a stale event, and must
            // still drive the backoff ramp.
            switch streamingState {
            case .playing, .buffering, .stalled, .connecting, .reconnecting:
                // Deliberately NOT yielded to the internal event stream (#486): this is
                // the transient pre-reconnect drop that usually recovers on the next
                // connect. Emitting a StreamErrorEvent here would count a routine blip
                // as a failure. The terminal outcome — recovery (.firstAudio/.recovery)
                // or backoff exhaustion (yielded in attemptReconnect) — is what counts.
                // Nor is it published as state: see attemptReconnect().
                attemptReconnect()
            default:
                // Stale: the session this error belongs to is already over.
                break
            }
        }
    }

    private func handlePlayerEvent(_ event: AudioPlayerEvent) async {
        // Same reasoning as `handleHTTPEvent(_:)`: these were queued before `stop()`.
        guard streamingState != .idle else { return }

        switch event {
        case .started:
            Log(.debug, category: .playback, "Audio engine started")

        case .paused:
            Log(.debug, category: .playback, "Audio engine paused")

        case .stopped:
            Log(.debug, category: .playback, "Audio engine stopped")

        case .error(let error):
            Log(.error, category: .playback, "Audio engine error: \(error)")
            streamingState = .error(error)
            eventContinuationInternal.yield(.error(error))

        case .needsMoreBuffers:
            scheduleBuffers()

        case .stalled:
            isPlayingOutLostConnection = false
            if case .playing = streamingState {
                Log(.warning, category: .playback, "Buffer underrun detected (stalled)")
                streamingState = .stalled
                eventContinuationInternal.yield(.stall)
            }

        case .recoveredFromStall:
            if case .stalled = streamingState {
                Log(.info, category: .playback, "Recovered from stall")
                streamingState = .playing
                eventContinuationInternal.yield(.recovery)
            }
        }
    }

    private func handleDecodedBuffer(_ buffer: AVAudioPCMBuffer) async {
        // Runs in the consumer task. If that was cancelled while this call waited for the
        // main actor, the buffer comes from a decoder that has been replaced.
        guard !Task.isCancelled else { return }

        switch streamingState {
        case .playing:
            // Fast path: bypass queue entirely, schedule directly to audio player
            // This eliminates all lock acquisitions during steady-state playback
            audioPlayer.scheduleBuffer(buffer)

        case .buffering:
            // Use combined enqueue + state check (single lock acquisition)
            let result = bufferQueue.enqueue(buffer)
            if result.hasMinimumBuffers {
                Log(.info, category: .playback, "Buffer threshold reached (\(result.count)/\(configuration.minimumBuffersBeforePlayback)), starting playback")
                do {
                    try audioPlayer.play()
                    // Playback started — disarm the startup watchdog.
                    cancelStartupWatchdog()
                    streamingState = .playing
                    // Emit the "first audio" success signal exactly once per
                    // session. This is the denominator for the playback-start
                    // success rate (issue #513). It is forwarded through the
                    // internal event stream — not captured directly here — so
                    // MP3Streamer stays free of analytics and success/failure are
                    // counted at the same AudioPlayerController layer. Guarding on
                    // `hasEmittedFirstAudio` keeps reconnect recovery from
                    // double-counting a start (that is `stall_recovery`'s job).
                    if !hasEmittedFirstAudio {
                        hasEmittedFirstAudio = true
                        eventContinuationInternal.yield(.firstAudio(timeToAudio: playbackTimer.duration()))
                    }
                    scheduleBuffers()
                } catch {
                    Log(.error, category: .playback, "Failed to start audio engine: \(error)")
                    streamingState = .error(error)
                    // Terminal, non-recursive failure: the buffer threshold was
                    // crossed but the engine refused to start, so playback silently
                    // never begins. Surface it once through the internal event stream
                    // so the controller captures a StreamErrorEvent — this is the
                    // failure numerator against #513's first-audio denominator (#486).
                    eventContinuationInternal.yield(.error(error))
                }
            } else {
                // Still buffering - update progress using result from enqueue
                Log(.debug, category: .playback, "Buffering: \(result.count)/\(configuration.minimumBuffersBeforePlayback) buffers")
                streamingState = .buffering(
                    bufferedCount: result.count,
                    requiredCount: configuration.minimumBuffersBeforePlayback
                )
            }

        case .stalled:
            // Use combined enqueue + state check (single lock acquisition)
            let result = bufferQueue.enqueue(buffer)
            if result.hasMinimumBuffers {
                // Stall recovery - have enough buffers to resume
                Log(.info, category: .playback, "Stall recovery: buffer threshold reached")
                scheduleBuffers()
                streamingState = .playing
            }

        case .reconnecting where isPlayingOutLostConnection:
            // Received before the connection was lost, and decoded after. It only
            // extends what the engine is playing; it says nothing about the reconnect,
            // so no state changes. Once the engine has run dry these are dropped
            // instead: the listener has already heard the gap, and a fraction of a
            // second of old audio inside it would be a blip, not continuity.
            audioPlayer.scheduleBuffer(buffer)

        default:
            // idle, paused, connecting, reconnecting, error - ignore buffers
            break
        }
    }

    private func scheduleBuffers() {
        // Dequeue all available buffers at once and schedule as a batch
        // This reduces dispatch overhead by batching into a single GCD call
        let buffers = bufferQueue.dequeueAll()
        if !buffers.isEmpty {
            audioPlayer.scheduleBuffers(buffers)
        }
    }

    // MARK: - Startup Watchdog

    /// Arms a one-shot deadline spanning a fresh connect attempt through reaching
    /// `.playing`. If the deadline elapses while still `.connecting`, `.reconnecting`
    /// or `.buffering` — i.e. the stream connected but starved before playback began — the
    /// streamer escalates instead of hanging in a perpetual loading state.
    /// See Sentry IOS-31 ("Playback not starting").
    private func armStartupWatchdog() {
        startupWatchdogTask?.cancel()
        let timeout = configuration.startupTimeout
        let sleep = startupWatchdogSleep
        startupWatchdogTask = Task { @MainActor [weak self] in
            do {
                try await sleep(.seconds(timeout))
            } catch {
                // Cancellation — the ordinary disarm/re-arm path — or an
                // injected sleep that failed outright. Neither means "the
                // deadline elapsed", so neither may escalate. A `try?` here
                // would send a failed sleep straight into handleStartupTimeout()
                // and emit a startup_timeout that never happened.
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.handleStartupTimeout()
        }
    }

    private func cancelStartupWatchdog() {
        startupWatchdogTask?.cancel()
        startupWatchdogTask = nil
    }

    /// Fired when playback failed to begin within `startupTimeout`. Escalates only
    /// from a pre-playing state; emits a `startup_timeout` stream error (so the
    /// failure is visible in analytics/Sentry, where it was previously silent) and
    /// attempts a fresh reconnect.
    ///
    /// Gated on `isWaitingForConnectivity` (#697): a task the OS has told us is
    /// parked waiting for network connectivity is not "starved" in the IOS-31
    /// sense (connected, but no data) — it never connected, and tearing it down
    /// only parks a fresh task on the same dead network. Deferring here excludes
    /// the offline park from the `startup_timeout` metric and re-arms so a
    /// genuine post-resume starve is still caught.
    private func handleStartupTimeout() {
        startupWatchdogTask = nil
        switch streamingState {
        case .connecting, .reconnecting, .buffering:
            if isWaitingForConnectivity {
                Log(.info, category: .playback, "Startup watchdog fired while waiting for connectivity; deferring so the parked task can self-resume")
                offlineParkReArmCount += 1
                // Distinct, low-rate signal for a park extended enough to call
                // it more than a brief blip — fired at most once per episode,
                // not once per re-arm, so it stays observable without piling
                // onto the `startup_timeout`/stream-error counts #697
                // deliberately excludes this case from. See issue #699.
                if !hasEmittedExtendedOfflinePark && offlineParkReArmCount >= Self.extendedParkReArmThreshold {
                    hasEmittedExtendedOfflinePark = true
                    let duration = offlineParkTimer?.duration() ?? 0
                    eventContinuationInternal.yield(.extendedOfflinePark(duration: duration))
                }
                armStartupWatchdog()
                return
            }
            let error = StreamStartupError.timedOut(seconds: configuration.startupTimeout)
            Log(.error, category: .playback, "Startup watchdog fired: playback did not begin within \(configuration.startupTimeout)s (state: \(streamingState)); escalating to reconnect")
            // Surface the failure through the internal event stream so the
            // controller captures a StreamErrorEvent (classified as startupTimeout).
            eventContinuationInternal.yield(.error(error))
            // Cancel any reconnect already in flight (e.g. one scheduled by a
            // mid-startup HTTP disconnect) before starting a fresh one. Otherwise
            // attemptReconnect() would overwrite the single reconnectTask handle,
            // leaking the pending task to run to completion alongside the new one.
            reconnectTask?.cancel()
            reconnectTask = nil
            // Start the reconnect from clean stream I/O rather than the decoder that
            // just failed to produce audio. A failure local to a decoder lasts for that
            // decoder's lifetime — #1129's stopped converter is one instance — so
            // reusing it makes every reconnect another timeout (#1130). This
            // deliberately discards any buffers already queued: a slow but healthy
            // link refills from zero rather than from where it left off.
            //
            // The teardown yields `.disconnected`. It is handled after this method
            // returns, by which point the state is `.reconnecting` (or `.error`, if the
            // backoff is exhausted), where the reconnect guard ignores it; the
            // reconnect's own `.connected` is behind it in the same stream.
            resetStreamIO()
            attemptReconnect()
        default:
            // Already playing, stopped, or errored via another path — nothing to do.
            break
        }
    }

    /// Schedules the next attempt of the reconnect ramp, or ends the ramp if its
    /// attempts are used up.
    ///
    /// The state is `.reconnecting` from here until the attempt succeeds, through the
    /// backoff wait as well as the attempt itself. `.error` is kept for a ramp that has
    /// ended: the controller reads it as "nothing left to cancel", so publishing it
    /// between attempts would turn the listener's stop into a play, and would make
    /// foregrounding the app restart a ramp that is still running (#1254).
    ///
    /// A ramp that fails to restore audio the listener was already hearing ends in
    /// `.stall` instead of `.error`. That hands the outage to the controller, whose own
    /// ramp and uncapped holding pattern (#512) take over; it only records an `.error`,
    /// so reporting one here would leave the listener in silence for good. The two ramps
    /// run one after the other, and the controller's `play()` clears
    /// `hasEmittedFirstAudio`, so an outage is handed over once.
    private func attemptReconnect() {
        // Each attempt arms its own deadline when it starts. One left over from the
        // attempt that just failed would otherwise expire during the backoff wait and be
        // charged to an attempt that has not begun.
        cancelStartupWatchdog()
        // Only from `.playing`: in the other states the engine has run dry or the queue
        // holds earlier audio that these buffers would overtake.
        if streamingState == .playing {
            isPlayingOutLostConnection = true
        }

        guard let waitTime = backoffTimer.nextWaitTime() else {
            Log(.error, category: .playback, "Reconnect backoff exhausted after \(backoffTimer.numberOfAttempts) attempts")
            if hasEmittedFirstAudio {
                backoffTimer.reset()
                // Recovery is still under way, now driven by the controller.
                streamingState = .reconnecting
                eventContinuationInternal.yield(.stall)
                return
            }
            // Playback never started: give up and transition to error state.
            let error = HTTPStreamError.connectionFailed
            streamingState = .error(error)
            // Terminal, non-recursive failure: MP3Streamer has given up its HTTP
            // reconnects for this episode. Surface it exactly once through the
            // internal event stream so the controller captures a StreamErrorEvent
            // (#486). The exhaustion boundary is reached at most once per episode
            // (the ramp does not re-enter here), so no per-attempt over-counting.
            eventContinuationInternal.yield(.error(error))
            backoffTimer.reset()
            return
        }

        let attemptNumber = backoffTimer.numberOfAttempts
        Log(.info, category: .playback, "Reconnect attempt \(attemptNumber)/\(backoffTimer.maximumAttempts), waiting \(String(format: "%.1f", waitTime))s")

        streamingState = .reconnecting
        // A stale `.error` from a connection already torn down can arrive during the wait
        // and schedule another attempt; it must replace this one, not run beside it.
        reconnectTask?.cancel()
        reconnectTask = Task {
            try? await Task.sleep(for: .seconds(waitTime))

            guard !Task.isCancelled else { return }

            // Re-arm the startup watchdog so its deadline now spans reconnect connects
            // too, not just the initial connect in play(). A reconnect that connects
            // (HTTP 200 → .buffering) then starves before .playing would otherwise
            // park with no live deadline and hang silently (Sentry IOS-34). This is
            // idempotent — armStartupWatchdog() self-cancels any prior watchdog — and
            // the .playing transition disarms it on a successful reconnect.
            armStartupWatchdog()

            do {
                // Success is reported by the `.connected` event, not by this returning.
                try await connectUnlessStopped()
            } catch {
                Log(.warning, category: .playback, "Reconnect failed: \(error)")
                // Deliberately NOT yielded to the internal event stream (#486): this
                // catch recurses once per failed reconnect attempt, so yielding here
                // would emit one StreamErrorEvent PER attempt and over-count failures
                // against #513's first-audio denominator. The single terminal signal
                // is emitted once at backoff exhaustion (the guard above).
                attemptReconnect()
            }
        }
    }
}

#if !os(watchOS)

// MARK: - AudioPlayerProtocol Conformance

extension MP3Streamer: AudioPlayerProtocol {

    /// Whether audio is currently playing
    public var isPlaying: Bool {
        streamingState == .playing
    }

    /// Stream of player state changes
    public var stateStream: AsyncStream<PlayerState> {
        stateStreamInternal
    }

    /// Stream of internal player events
    public var eventStream: AsyncStream<AudioPlayerInternalEvent> {
        eventStreamInternal
    }

    // play() and stop() are already implemented directly in MP3Streamer

    /// Install the render tap for audio visualization
    public func installRenderTap() {
        audioPlayer.installRenderTap()
    }

    /// Remove the render tap when visualization is no longer needed
    public func removeRenderTap() {
        audioPlayer.removeRenderTap()
    }
}

// MARK: - GainBoostablePlayer Conformance

/// MP3Streamer supports a decibel output boost via its `AudioEnginePlayer` gain
/// stage. `gainDecibels` is declared on the main type; this marks the capability
/// for `as? GainBoostablePlayer` discovery at the controller layer.
extension MP3Streamer: GainBoostablePlayer {}

#endif // !os(watchOS)
