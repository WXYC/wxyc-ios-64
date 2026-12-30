//
//  NowPlayingInfoCenterManager.swift
//  WXYC
//
//  Manages MPNowPlayingInfoCenter metadata updates.
//
//  Created by Jake Bromberg on 02/15/25.
//  Copyright © 2025 WXYC. All rights reserved.
//

import AppServices
import Artwork
import Foundation
import Logger
import MediaPlayer
import Playlist
import SwiftUI
import WXUI

// MARK: - NowPlayingInfoCenter Protocol

/// Protocol abstracting MPNowPlayingInfoCenter for testability.
@MainActor
protocol NowPlayingInfoCenterProtocol {
    var nowPlayingInfo: [String: Any]? { get set }
    var playbackState: MPNowPlayingPlaybackState { get set }
}

extension MPNowPlayingInfoCenter: NowPlayingInfoCenterProtocol {}

// MARK: - NowPlayingInfoCenterManager

/// Manages the system's Now Playing info center, updating playback state and track metadata.
/// This class is a simple processor - callers are responsible for observing streams and
/// calling the handler methods.
@MainActor
final class NowPlayingInfoCenterManager {
    private var infoCenter: NowPlayingInfoCenterProtocol
    private let boundsSize: CGSize
    private let programLogo: @Sendable (SpecialtyShowRef) async -> CGImage?

    /// Local mirror of the dictionary this manager last wrote to `infoCenter`.
    ///
    /// Reading `MPNowPlayingInfoCenter.nowPlayingInfo` is a synchronous cross-process
    /// (XPC) round-trip to `mediaserverd` that can block the main thread for seconds
    /// under contention — the cause of the IOS-3P AppHang. Because this manager is the
    /// sole writer of the app's Now Playing info, mutating this cache and writing it back
    /// is equivalent to the read-modify-write the getter used to perform, without ever
    /// blocking the main thread on the getter.
    private var cachedInfo: [String: Any]?

    init(
        infoCenter: NowPlayingInfoCenterProtocol = MPNowPlayingInfoCenter.default(),
        boundsSize: CGSize,
        programLogo: @escaping @Sendable (SpecialtyShowRef) async -> CGImage? = { await SpecialtyArtwork.logo(for: $0) }
    ) {
        self.infoCenter = infoCenter
        self.boundsSize = boundsSize
        self.programLogo = programLogo
    }

    /// Write `info` to both the local cache and the system info center in one place,
    /// so the two never diverge and the getter is never consulted.
    private func commit(_ info: [String: Any]) {
        cachedInfo = info
        infoCenter.nowPlayingInfo = info
    }

    /// Seed a mutable copy from the cache, apply `body`, and commit the result in a
    /// single info-center write. Centralizes the read-modify-write the getter used to
    /// perform so every mutation stays one XPC round-trip on the main thread.
    private func mutate(_ body: (inout [String: Any]) -> Void) {
        var info = cachedInfo ?? [:]
        body(&info)
        commit(info)
    }

    // MARK: - Public API

    /// Update the track metadata and artwork in the Now Playing info center.
    ///
    /// Metadata and artwork land in a single `commit`, so a track change is one
    /// info-center write rather than two back-to-back XPC round-trips on the main thread.
    func handleNowPlayingItem(_ item: NowPlayingItem) {
        mutate { info in
            info.update(with: item.playcut.playcutMediaItems)
            info[MPMediaItemPropertyArtwork] = self.mediaItemArtwork(from: item.artwork, boundsSize: self.boundsSize)
        }
    }

    /// The one writer of what leads: switches over ``Playlist/nowPlayingLead`` and writes title, artist,
    /// album and artwork from it. A song resolves its artwork through `songItem`; every other lead takes
    /// its strings from ``Playlist/nowPlayingSpotlight``. Leaving a lead clears it, so the previous
    /// song or who's-on entry is never left standing.
    func handleLead(of playlist: Playlist, songItem: (Playcut) async -> NowPlayingItem) async {
        switch playlist.nowPlayingLead {
        case .song(let playcut):
            handleNowPlayingItem(await songItem(playcut))
        case .spotlight, .specialtyCard, .djHandle:
            guard let lead = playlist.nowPlayingSpotlight else { return clearTrack() }
            await write(lead)
        case .nothing:
            clearTrack()
        }
    }

    /// Reflect the current playback state in MPNowPlayingInfoCenter.
    ///
    /// On macOS / Mac Catalyst this is required for the app to be selected as the
    /// active Now Playing source: the system can't infer it from AVAudioSession the
    /// way it does on iOS. Without it, Control Center's Now Playing widget stays
    /// empty and the Music app receives the media keys instead.
    func setPlaybackState(isPlaying: Bool) {
        mutate { $0[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0 }
        infoCenter.playbackState = isPlaying ? .playing : .paused
    }

    /// Update the playback position for the Lock Screen scrub bar.
    /// Setting `isLiveStream` to false enables the scrub bar in Control Center and Lock Screen.
    func updatePlaybackPosition(secondsBehindLive: TimeInterval, maxLookback: TimeInterval) {
        mutate { info in
            info[MPMediaItemPropertyPlaybackDuration] = maxLookback
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = maxLookback - secondsBehindLive
            info[MPNowPlayingInfoPropertyPlaybackRate] = 1.0
            info[MPNowPlayingInfoPropertyIsLiveStream] = false
        }
    }

    /// Reset to live stream mode (no scrub bar).
    ///
    /// Mirrors the previous optional-chained semantics: if nothing has been set yet,
    /// there is no position to clear, so this is a no-op.
    func clearPlaybackPosition() {
        guard var info = cachedInfo else { return }
        info[MPNowPlayingInfoPropertyIsLiveStream] = true
        info.removeValue(forKey: MPMediaItemPropertyPlaybackDuration)
        info.removeValue(forKey: MPNowPlayingInfoPropertyElapsedPlaybackTime)
        commit(info)
    }

    // MARK: - Private

    private func clearTrack() {
        mutate { info in
            for key in [MPMediaItemPropertyTitle, MPMediaItemPropertyArtist, MPMediaItemPropertyAlbumTitle, MPMediaItemPropertyArtwork] {
                info.removeValue(forKey: key)
            }
        }
    }

    /// Writes `lead` with the station artwork or the program's text tile at once, then swaps in the
    /// program's logo if it loads and `lead` is still what is showing. A missing logo is never a broken image.
    private func write(_ lead: NowPlayingSpotlight) async {
        var program: SpecialtyShowRef?
        if case .program(let show) = lead.artwork { program = show }
        let tile = program.flatMap { Self.tileImage(for: $0) }
        mutate { info in
            info[MPMediaItemPropertyTitle] = lead.title
            info[MPMediaItemPropertyArtist] = lead.artist
            info[MPMediaItemPropertyAlbumTitle] = lead.album
            info[MPMediaItemPropertyArtwork] = self.mediaItemArtwork(from: tile, boundsSize: self.boundsSize)
        }
        guard let program, let logo = await programLogo(program),
              cachedInfo?[MPMediaItemPropertyTitle] as? String == lead.title else { return }
        mutate { $0[MPMediaItemPropertyArtwork] = self.mediaItemArtwork(from: Self.platformImage(logo, scale: 1), boundsSize: self.boundsSize) }
    }

    /// The tile is drawn at the in-app tile size (`SpecialtyCardView`'s 72 points), where the shared tile's
    /// fixed `.title2` text is a legible share of the square, and rendered at 6x so the bitmap is 432 pixels,
    /// the logo's own width (`ArtworkCacheConfiguration.targetWidth`). `MPMediaItemArtwork` scales it to
    /// whatever the Lock Screen or CarPlay asks for.
    #if os(tvOS)
    static let tilePointSize = tvTilePointSize
    #else
    static let tilePointSize: CGFloat = 72
    #endif
    /// `.title2` is 57 points on tvOS and 22 on iOS, so the tile grows by about as much (57 / 22 * 72 is
    /// 187) to keep the text the same share of the square. Declared on every platform for the tests, which
    /// no tvOS bundle runs.
    nonisolated static let tvTilePointSize: CGFloat = 192
    private static let tilePixelSize: CGFloat = 432

    /// The shared Artwork tile, rendered on the device so it needs no server asset.
    static func tileImage(for program: SpecialtyShowRef, pointSize: CGFloat = tilePointSize) -> PlatformImage? {
        let scale = tilePixelSize / pointSize
        let renderer = ImageRenderer(content: SpecialtyTileView(program: program).frame(width: pointSize, height: pointSize))
        renderer.scale = scale
        return renderer.cgImage.map { platformImage($0, scale: scale) }
    }

    private static func platformImage(_ image: CGImage, scale: CGFloat) -> PlatformImage {
        #if canImport(UIKit)
        PlatformImage(cgImage: image, scale: scale, orientation: .up)
        #else
        PlatformImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
        #endif
    }

    private func mediaItemArtwork(from image: PlatformImage?, boundsSize: CGSize) -> MPMediaItemArtwork {
        // Capture the resolved image on MainActor before creating the artwork.
        // The closure will be called by the system on an arbitrary queue.
        let resolvedImage = image ?? PlaceholderArtwork.image
        return MPMediaItemArtwork(boundsSize: boundsSize) { @Sendable _ in
            resolvedImage
        }
    }
}
        
extension Playcut {
    var playcutMediaItems: [String: Any] {
        return [
            MPMediaItemPropertyArtist : self.artistName,
            MPMediaItemPropertyTitle : self.songTitle,
            MPMediaItemPropertyAlbumTitle : self.releaseTitle ?? "",
        ]
    }
}

extension Dictionary {
    // TODO: Replace with new `mutating func merging` method
    mutating func update(with dict: Dictionary<Key, Value>) {
        for (key, value) in dict {
            self[key] = value
        }
    }
}
