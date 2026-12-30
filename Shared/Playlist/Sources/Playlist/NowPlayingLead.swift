//
//  NowPlayingLead.swift
//  Playlist
//
//  The pure rule that decides what leads the now-playing surfaces: a song, a who's-on
//  entry, a specialty show's card, a DJ's handle, or nothing.
//
//  Created by Jake Bromberg on 10/21/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation

/// What leads now playing. See ``Playlist/nowPlayingLead``.
public enum NowPlayingLead: Sendable, Equatable {
    /// The open show's current song.
    case song(Playcut)
    /// The open show's current who's-on entry, newer than its current song (or with no song yet).
    case spotlight(SpotlightEntry)
    /// A specialty show with no song yet; the card carries the show's `tagline`.
    case specialtyCard(SpecialtyShowRef)
    /// A freeform show with no song yet.
    case djHandle(String)
    /// Nothing leads: automation, or no song and no on-air information. Named `nothing`, not
    /// `none`, so `.none` on an optional lead is never ambiguous with `Optional.none`.
    case nothing
}

public extension Playlist {
    /// What leads now playing, given the newest song (``currentPlaycut``) and who is on the air.
    ///
    /// A song leads only when it belongs to the open show, so a new show with no song yet does
    /// not inherit the previous show's last song. A playcut with no show id (an old cache
    /// entry) cannot be shown to belong, so it never leads once the open show's id is known.
    /// A who's-on entry of the open show leads when it is newer than the show's current song, or
    /// the show has no song yet; the next song takes the lead back. A `host` entry never leads,
    /// and an entry from another show, or on a show with no id, cannot be placed and does not.
    /// Automation leads with nothing. When the backend does not say which show is open
    /// (`unknown`, or a show with no id) the newest song leads, falling back to the show's
    /// specialty card or the DJ handle when there is no song.
    ///
    var nowPlayingLead: NowPlayingLead {
        let newest = currentPlaycut
        switch onAir {
        case .automation:
            return .nothing
        case .unknown:
            return newest.map { .song($0) } ?? .nothing
        case .dj(let name, let show):
            let fallback: NowPlayingLead = show?.specialty.map { .specialtyCard($0) } ?? .djHandle(name)
            guard let showID = show?.id else {
                return newest.map { .song($0) } ?? fallback
            }
            let spotlight = openShowSpotlight
            if let newest, newest.showID == showID {
                if let spotlight, spotlight.chronOrderID > newest.chronOrderID {
                    return .spotlight(spotlight)
                }
                return .song(newest)
            }
            return spotlight.map { .spotlight($0) } ?? fallback
        }
    }
}

public extension Playlist {
    /// Whether a specialty program's tagline shows: only while the program leads, in the label's
    /// place (#1175). The one rule, read by ``specialtyCard`` and ``programHeadline``.
    var showsProgramTagline: Bool {
        if case .specialtyCard = nowPlayingLead { true } else { false }
    }
}

/// What the system Now Playing info and the widget say while a who's-on entry leads.
public struct NowPlayingSpotlight: Sendable, Equatable {
    /// Where the artwork comes from: never the previous song's album art.
    public enum Artwork: Sendable, Equatable {
        /// A specialty show keeps the program first, with the program's own artwork.
        case program(SpecialtyShowRef)
        /// A freeform show uses the app's station artwork.
        case station
    }

    public let title: String
    public let artist: String
    /// The album line outside a song.
    public let album: String
    public let artwork: Artwork

    public init(title: String, artist: String, album: String, artwork: Artwork) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artwork = artwork
    }
}

public extension Playlist {
    /// The Now Playing info strings for every lead but a song, or `nil` when a song or nothing leads.
    /// The one table of this copy, read by the system Now Playing info and the widget.
    ///
    /// A specialty show keeps the program as the title, over the person on a who's-on entry or the
    /// DJ handle; a freeform show puts the role line over the DJ handle, or the DJ handle over the
    /// station line when it has no entry. The album line outside a song is always the station.
    var nowPlayingSpotlight: NowPlayingSpotlight? {
        guard case .dj(let handle, let show) = onAir else { return nil }
        let station = Self.stationName
        switch nowPlayingLead {
        case .spotlight(let entry):
            guard let roleLine = entry.roleLine else { return nil }
            if let program = show?.specialty {
                return NowPlayingSpotlight(title: program.name, artist: entry.name, album: station, artwork: .program(program))
            }
            return NowPlayingSpotlight(title: roleLine, artist: handle, album: station, artwork: .station)
        case .specialtyCard:
            guard let headline = programHeadline else { return nil }
            return NowPlayingSpotlight(title: headline.program.name, artist: headline.person, album: station, artwork: .program(headline.program))
        case .djHandle(let name):
            return NowPlayingSpotlight(title: name, artist: station, album: station, artwork: .station)
        case .song, .nothing:
            return nil
        }
    }
}
