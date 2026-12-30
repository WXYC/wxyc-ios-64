//
//  NowPlayingPublisher.swift
//  WXYC
//
//  Keeps the system's Now Playing info in step with the playlist and the
//  player. The TV app runs it; `Singletonia` still has its own two loops, which
//  also feed Handoff.
//
//  Created by Jake Bromberg on 12/30/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import AppServices
import Core
import Playlist

/// Runs the two loops that drive ``NowPlayingInfoCenterManager``: one per playlist update, one per
/// playback change.
///
/// The app entry point owns it, not a view, so the updates carry on in the background. Releasing it
/// ends both loops.
@MainActor
final class NowPlayingPublisher {
    private let manager: NowPlayingInfoCenterManager
    private var tasks: [Task<Void, Never>] = []

    init(manager: NowPlayingInfoCenterManager) {
        self.manager = manager
    }

    deinit {
        tasks.forEach { $0.cancel() }
    }

    /// Starts publishing. Call it once.
    ///
    /// - Parameters:
    ///   - playlists: The playlist updates; each one rewrites what leads.
    ///   - songItem: Resolves the artwork of a song that leads.
    ///   - isPlaying: Whether audio is playing. Read inside `Observations`, so it must derive from
    ///     `@Observable` state.
    func start(
        playlists: AsyncStream<Playlist>,
        songItem: @escaping @Sendable (Playcut) async -> NowPlayingItem,
        isPlaying: @escaping @MainActor @Sendable () -> Bool
    ) {
        tasks.append(Task { [manager] in
            await Self.composeFallbackArtwork()
            for await playlist in playlists {
                guard !Task.isCancelled else { break }
                await manager.handleLead(of: playlist) { await songItem($0) }
            }
        })
        tasks.append(Task { [manager] in
            // Loading, stalled and failed all read as not playing, so most player changes repeat the
            // last value. Each write is a round-trip to another process, so repeats are skipped.
            var last: Bool?
            for await isPlaying in Observations(isPlaying) {
                guard !Task.isCancelled else { break }
                guard isPlaying != last else { continue }
                last = isPlaying
                manager.setPlaybackState(isPlaying: isPlaying)
            }
        })
    }

    /// Composites the fallback artwork off the main actor before the manager, which runs on it, first
    /// needs the image (#740).
    @concurrent
    private nonisolated static func composeFallbackArtwork() async {
        _ = PlaceholderArtwork.image
    }
}
