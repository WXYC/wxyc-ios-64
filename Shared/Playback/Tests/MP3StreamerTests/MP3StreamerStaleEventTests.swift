//
//  MP3StreamerStaleEventTests.swift
//  Playback
//
//  Tests that a stopped MP3Streamer stays stopped when events from the session
//  that ended are still queued, or when a connect that was in flight completes
//  after stop() (#1254). The HTTP `.error` case is covered by
//  MP3StreamerStaleHTTPErrorTests.
//
//  Created by Jake Bromberg on 12/29/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Testing
import PlaybackTestUtilities
import Foundation
@testable import MP3StreamerModule

#if !os(watchOS)

@Suite("MP3Streamer Stale Events")
@MainActor
struct MP3StreamerStaleEventTests {
    private let mockHTTP = MockHTTPStreamClient()
    private let mockPlayer = MockAudioEnginePlayer()
    private let streamer: MP3Streamer

    init() throws {
        mockPlayer.immediatelyRequestMoreBuffers = false
        streamer = MP3Streamer(
            configuration: MP3StreamerConfiguration(
                url: try #require(URL(string: "https://audio-mp3.ibiblio.org/wxyc.mp3")),
                minimumBuffersBeforePlayback: 2
            ),
            httpClient: mockHTTP,
            audioPlayer: mockPlayer
        )
    }

    /// The queue at the moment of the stop is `.connected`, optionally audio, and then
    /// the `.disconnected` that `stop()` adds itself.
    @Test("HTTP events queued before stop() do not restart the stream", arguments: [false, true])
    func queuedHTTPEventsDoNotRestartTheStream(includesAudio: Bool) async throws {
        let audio = includesAudio ? try TestAudioBufferFactory.loadMP3TestData() : Data()
        streamer.play()
        await pollUntil { mockHTTP.connectCompletedCount == 1 }

        // No suspension point between these, so nothing is delivered until after stop().
        mockHTTP.yield(.connected)
        mockHTTP.feedData(audio)
        streamer.stop()

        await expectStreamerStaysStopped()
        #expect(mockHTTP.disconnectCallCount == 1)
    }

    @Test("An audio engine error queued before stop() does not put a stopped streamer in .error")
    func queuedPlayerErrorIsDropped() async {
        streamer.play()
        await pollUntil { mockHTTP.connectCompletedCount == 1 }

        mockPlayer.yield(.error(AudioPlayerError.engineStartFailed))
        streamer.stop()

        await expectStreamerStaysStopped()
    }

    /// The connection opens after `stop()` disconnected, so ignoring its events is not
    /// enough: it has to be closed, or it would keep downloading with nobody listening.
    @Test("A connect that completes after stop() is disconnected")
    func connectCompletingAfterStopIsDisconnected() async throws {
        mockHTTP.testData = try TestAudioBufferFactory.loadMP3TestData()
        mockHTTP.onConnect = { [streamer] in streamer.stop() }
        defer { mockHTTP.onConnect = nil }

        streamer.play()
        await pollUntil { mockHTTP.connectCompletedCount == 1 }

        await expectStreamerStaysStopped()
        #expect(mockHTTP.disconnectCallCount == 2,
                "Expected one disconnect from stop() and one for the connection that opened after it")
    }

    // MARK: - Helpers

    /// Waits for the streamer to leave `.idle` or connect again, and reports it if it does.
    ///
    /// Dropping an event leaves nothing to wait for, so this watches for the violation over
    /// a window long enough for the queue to drain on a loaded machine.
    private func expectStreamerStaysStopped(sourceLocation: SourceLocation = #_sourceLocation) async {
        await pollUntil({
            streamer.streamingState != .idle || mockHTTP.connectCallCount > 1 || mockPlayer.playCallCount > 0
        }, timeout: .seconds(3))

        #expect(streamer.streamingState == .idle, sourceLocation: sourceLocation)
        #expect(mockHTTP.connectCallCount == 1, "A stopped streamer reconnected", sourceLocation: sourceLocation)
        #expect(mockPlayer.playCallCount == 0, "A stopped streamer started audio", sourceLocation: sourceLocation)
        streamer.stop()
    }
}

#endif // !os(watchOS)
