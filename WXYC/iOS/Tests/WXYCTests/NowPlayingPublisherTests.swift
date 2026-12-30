//
//  NowPlayingPublisherTests.swift
//  WXYC
//
//  Tests that playlist and playback changes reach the info center, and that
//  repeated playback values do not.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import AppServices
import Foundation
import MediaPlayer
import Observation
import Playlist
import PlaylistTesting
import Testing
@testable import WXYC

/// Stands in for the player: several states read as not playing.
@MainActor
@Observable
private final class PlayerStub {
    enum State { case idle, loading, playing, stalled }
    var state = State.idle
    var isPlaying: Bool { state == .playing }
}

@Suite("Now Playing publisher")
@MainActor
struct NowPlayingPublisherTests {
    private let infoCenter = GetterCountingNowPlayingInfoCenter()
    private let player = PlayerStub()
    private let playlists = AsyncStream.makeStream(of: Playlist.self)

    private func startPublisher() -> NowPlayingPublisher {
        let publisher = NowPlayingPublisher(
            manager: NowPlayingInfoCenterManager(infoCenter: infoCenter, boundsSize: CGSize(width: 100, height: 100))
        )
        publisher.start(
            playlists: playlists.stream,
            songItem: { NowPlayingItem(playcut: $0, artwork: nil) },
            isPlaying: { [player] in player.isPlaying }
        )
        return publisher
    }

    private var title: String? { infoCenter.storedInfo?[MPMediaItemPropertyTitle] as? String }
    private var rate: Double? { infoCenter.storedInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double }

    /// Polls until `condition` holds, and fails the test if it never does.
    private func expectEventually(
        _ condition: () -> Bool,
        _ comment: Comment,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition(), comment, sourceLocation: sourceLocation)
    }

    @Test("Each playlist update writes the song that leads")
    func playlistUpdatesWriteTheLead() async {
        let publisher = startPublisher()

        for (id, song) in [(UInt64(1), "la paradoja"), (2, "Back, Baby")] {
            playlists.continuation.yield(.stub(playcuts: [.stub(id: id, songTitle: song)]))
            await expectEventually({ title == song }, "\(song) should be written")
        }
        #expect(infoCenter.storedInfo?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork)
        withExtendedLifetime(publisher) {}
    }

    @Test("A playback change writes the state, and a repeat of the same value writes nothing")
    func playbackChangesWriteTheState() async {
        let publisher = startPublisher()
        await expectEventually({ rate == 0 }, "The initial state should be written")
        #expect(infoCenter.playbackState == .paused)

        for state in [PlayerStub.State.loading, .stalled] {
            player.state = state
            try? await Task.sleep(for: .milliseconds(50))
        }
        #expect(infoCenter.setterWriteCount == 1, "Loading and stalled repeat the paused value")

        player.state = .playing
        await expectEventually({ rate == 1 }, "Playing should be written")
        #expect(infoCenter.playbackState == .playing)

        player.state = .stalled
        await expectEventually({ rate == 0 }, "A reconnect reads as paused, as on iOS")
        #expect(infoCenter.playbackState == .paused)
        #expect(infoCenter.setterWriteCount == 3)
        withExtendedLifetime(publisher) {}
    }
}
