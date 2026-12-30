//
//  WXYCTVApp.swift
//  WXYC
//
//  App entry point for tvOS.
//
//  Created by Jake Bromberg on 03/02/25.
//  Copyright © 2025 WXYC. All rights reserved.
//

import Analytics
import Artwork
import Logger
import Playback
import Playlist
import AppServices
import SwiftUI

@main
struct WXYCTVApp: App {
    @Environment(\.scenePhase) private var scenePhase

    private let playlistService = PlaylistService()

    /// Owned here rather than by a view, so it keeps publishing while the app is in the background.
    private let nowPlayingPublisher = NowPlayingPublisher(
        manager: NowPlayingInfoCenterManager(
            boundsSize: CGSize(
                width: ArtworkCacheConfiguration.targetWidth,
                height: ArtworkCacheConfiguration.targetWidth
            )
        )
    )

    var body: some Scene {
        WindowGroup {
            ContentView(playbackController: AudioPlayerController.shared)
                .environment(\.playlistService, playlistService)
        }
        // Not `initial: true`: a launch can pass through `.background` while `PlayerPage` starts
        // playback, which would record a background CPU session for an app that is on screen.
        .onChange(of: scenePhase) { _, newPhase in
            AudioPlayerController.shared.scenePhaseDidChange(to: newPhase)
        }
    }

    init() {
        setUpAnalytics()
        // tvOS links no Sentry, so PostHog is the only sink, as on watchOS.
        // Left at its `NoOpErrorReporter` default, every error the shared
        // packages report through `ErrorReporting` is discarded on this
        // platform.
        ErrorReporting.shared = PostHogErrorReporter.shared
        StructuredPostHogAnalytics.shared.capture(AppLaunchSimple())
        startNowPlaying()
    }

    /// Tells the system what is playing. `AudioPlayerController` registers the remote commands itself.
    private func startNowPlaying() {
        let nowPlayingService = NowPlayingService(
            playlistService: playlistService,
            artworkService: MultisourceArtworkService()
        )
        nowPlayingPublisher.start(
            playlists: playlistService.updates(),
            songItem: { await nowPlayingService.item(for: $0) },
            isPlaying: { AudioPlayerController.shared.isPlaying }
        )
    }

    private func setUpAnalytics() {
        AnalyticsBootstrap.start(
            apiKey: AppConfiguration.defaults.posthogApiKey,
            host: AppConfiguration.defaults.posthogHost
        )
    }
}

#Preview {
    // Matches the scene above: `ContentView` hosts `PlayerPage`, whose
    // `\.playlistService` read is non-optional as of #768 and asserts on a
    // missed injection.
    ContentView(playbackController: AudioPlayerController.shared)
        .environment(\.playlistService, .preview)
}
