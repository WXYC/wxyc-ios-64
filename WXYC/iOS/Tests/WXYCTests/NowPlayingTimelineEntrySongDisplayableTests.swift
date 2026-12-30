//
//  NowPlayingTimelineEntrySongDisplayableTests.swift
//  WXYC
//
//  Guards `NowPlayingTimelineEntry`'s `SongDisplayable` conformance — the
//  bridge that lets the widget's `Header`/`Medium`/`Small` rows feed the
//  timeline entry straight into the shared `SongInfoColumn` text column
//  instead of hand-rolling their own title/artist `Text` stack (issue #771).
//
//  Created by Jake Bromberg on 08/06/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import AppServices
import Playlist
import PlaylistTesting
import SwiftUI
import Testing
import UIKit
import WidgetKit
@testable import WXYC

@Suite("NowPlayingTimelineEntry SongDisplayable bridge")
struct NowPlayingTimelineEntrySongDisplayableTests {
    private func playcut(artist: String, title: String) -> Playcut {
        Playcut(
            id: 1,
            hour: 0,
            chronOrderID: 0,
            timeCreated: 0,
            songTitle: title,
            labelName: nil,
            artistName: artist,
            releaseTitle: nil
        )
    }

    @Test("artistName mirrors the entry's artist")
    func artistNameMirrorsArtist() {
        let item = NowPlayingItem(playcut: playcut(artist: "Chuquimamani-Condori", title: "Call Your Name"))
        let entry = NowPlayingTimelineEntry(nowPlayingItem: item, recentItems: [], family: .systemSmall)
        #expect(entry.artistName == entry.artist)
        #expect(entry.artistName == "Chuquimamani-Condori")
    }

    @Test("songTitle is unchanged (the entry already declares it)")
    func songTitleUnchanged() {
        let item = NowPlayingItem(playcut: playcut(artist: "Juana Molina", title: "la paradoja"))
        let entry = NowPlayingTimelineEntry(nowPlayingItem: item, recentItems: [], family: .systemMedium)
        #expect(entry.songTitle == "la paradoja")
    }

    @Test("releaseTitle is always nil — the timeline entry carries no release field")
    func releaseTitleIsNil() {
        let item = NowPlayingItem(playcut: playcut(artist: "Stereolab", title: "Miss Modular"))
        let entry = NowPlayingTimelineEntry(nowPlayingItem: item, recentItems: [], family: .systemLarge)
        #expect(entry.releaseTitle == nil)
    }

    @Test("The empty-state entry still bridges its synthetic copy")
    func emptyStateBridges() {
        let entry = NowPlayingTimelineEntry.emptyState(family: .systemSmall)
        #expect(entry.artistName == "No Data Available")
        #expect(entry.songTitle == Playlist.stationName)
    }

    @Test("The station-line entry leads with the station line it is handed, not the empty-state text", arguments: [
        WidgetStationLine(title: "Auto DJ", subtitle: "WXYC 89.3 FM"),
        WidgetStationLine(title: "Cat Power Hour", subtitle: "WXYC 89.3 FM"),
        WidgetStationLine(title: "WXYC 89.3 FM", subtitle: ""),
    ])
    func stationLineLeads(line: WidgetStationLine) {
        let entry = NowPlayingTimelineEntry.stationLine(line, recentItems: [], family: .systemLarge)
        #expect(entry.artistName == line.title)
        #expect(entry.songTitle == line.subtitle)
    }

    @Test("A freeform who's-on entry puts the role line on the bold line over the DJ handle, with no artwork", arguments: [WidgetFamily.systemSmall, .systemMedium, .systemLarge])
    func whosOnLeads(family: WidgetFamily) {
        let spotlight = NowPlayingSpotlight(title: "In the studio: Ana Lucía Ríos", artist: "DJ Sidechain", album: "WXYC 89.3 FM", artwork: .station)
        let entry = NowPlayingTimelineEntry.whosOn(spotlight, recentItems: [], family: family)
        #expect(entry.artistName == "In the studio: Ana Lucía Ríos")
        #expect(entry.songTitle == "DJ Sidechain")
        #expect(entry.artwork == nil)
        #expect(entry.roleLabel == nil)
        #expect(!entry.programLeads)
    }
}

nonisolated private let taggedProgram = SpecialtyShowRef.taggedStub

@Suite("NowPlayingTimelineEntry specialty program entries")
struct NowPlayingTimelineEntryProgramTests {
    private var headline: NowPlayingHeadline { NowPlayingHeadline(program: taggedProgram, person: "DJ Hog") }

    private func recents(_ count: Int) -> [NowPlayingItem] {
        (0..<count).map { id in
            NowPlayingItem(playcut: Playcut(
                id: UInt64(id), hour: 0, chronOrderID: UInt64(id), timeCreated: 0,
                songTitle: "Song \(id)", labelName: nil, artistName: "Artist \(id)", releaseTitle: nil
            ))
        }
    }

    @Test("The headline entry names the program over the person and leads with the program")
    func headlineEntry() {
        let entry = NowPlayingTimelineEntry(headline: headline, logo: nil, recentItems: [], family: .systemSmall)
        #expect(entry.artist == "Hogwash")
        #expect(entry.songTitle == "DJ Hog")
        #expect(entry.headline?.tagline == "Weird and wonderful")
        #expect(entry.programLeads)
        #expect(entry.artwork == nil)
    }

    @Test("A specialty show's entries drop to two recents; a song outside a program keeps all it is given", arguments: [WidgetFamily.systemSmall, .systemMedium, .systemLarge])
    func rowCounts(family: WidgetFamily) {
        let item = NowPlayingItem(playcut: recents(1)[0].playcut)
        let program = NowPlayingTimelineEntry(headline: headline, logo: nil, recentItems: recents(3), family: family)
        let song = NowPlayingTimelineEntry(nowPlayingItem: item, recentItems: recents(3), family: family, headline: headline)
        let freeform = NowPlayingTimelineEntry(nowPlayingItem: item, recentItems: recents(3), family: family)
        #expect(program.recentItems.count == 2)
        #expect(song.recentItems.count == 2)
        #expect(!song.programLeads)
        #expect(freeform.recentItems.count == 3)
        #expect(freeform.headline == nil)
    }

    @Test("The tagline shows while the program leads and is dropped once a song leads")
    func taglineByLead() {
        let onAir = OnAir.dj("DJ Hog", show: OnAirShow(id: 42, title: nil, specialty: taggedProgram))
        let playlist = Playlist.stub(onAir: onAir)
        let withSong = Playlist.stub(playcuts: [Playcut.stub(id: 12, showID: 42)], onAir: onAir)
        let item = NowPlayingItem(playcut: recents(1)[0].playcut)
        let programLeads = NowPlayingTimelineEntry(headline: playlist.programHeadline!, logo: nil, recentItems: [], family: .systemLarge)
        let songLeads = NowPlayingTimelineEntry(nowPlayingItem: item, recentItems: [], family: .systemLarge, headline: withSong.programHeadline)
        #expect(programLeads.supportingLine == "Weird and wonderful")
        #expect(songLeads.headline?.tagline == nil)
        #expect(songLeads.headline?.program.name == "Hogwash")
    }

    @Test("The recents label defaults to Recently Played and carries a specialty entry's Before label")
    func recentsLabel() {
        let item = NowPlayingItem(playcut: recents(1)[0].playcut)
        #expect(NowPlayingTimelineEntry(nowPlayingItem: item, recentItems: [], family: .systemLarge).recentsLabel == "Recently Played")
        #expect(NowPlayingTimelineEntry(headline: headline, logo: nil, recentItems: [], family: .systemLarge, recentsLabel: "Before HW").recentsLabel == "Before HW")
        #expect(NowPlayingTimelineEntry(nowPlayingItem: item, recentItems: [], family: .systemLarge, headline: headline, recentsLabel: "Before HW").recentsLabel == "Before HW")
    }
}

@Suite("NowPlayingTimelineEntry who's-on and guest lines")
struct NowPlayingTimelineEntryWhosOnTests {
    private let song = NowPlayingItem(playcut: Playcut(
        id: 1, hour: 0, chronOrderID: 1, timeCreated: 0,
        songTitle: "la paradoja", labelName: nil, artistName: "Juana Molina", releaseTitle: nil
    ))

    private func program(person: String, roleLabel: String?, family: WidgetFamily) -> NowPlayingTimelineEntry {
        NowPlayingTimelineEntry(
            headline: NowPlayingHeadline(program: taggedProgram, person: person), logo: nil, recentItems: [], family: family, roleLabel: roleLabel
        )
    }

    @Test("A specialty who's-on entry uses the program layout: program bold, the entry's name second, the role label beside them", arguments: [WidgetFamily.systemSmall, .systemMedium, .systemLarge])
    func specialtyWhosOn(family: WidgetFamily) {
        let entry = program(person: "Weirs", roleLabel: "Live in the studio", family: family)
        #expect(entry.artistName == "Hogwash")
        #expect(entry.songTitle == "Weirs")
        #expect(entry.programLeads)
        #expect(entry.roleLabel == "Live in the studio")
    }

    @Test("Without a who's-on entry the role label is absent and the tagline fills its place")
    func specialtyWithoutEntry() {
        let entry = program(person: "DJ Hog", roleLabel: nil, family: .systemMedium)
        #expect(entry.roleLabel == nil)
        #expect(entry.headline?.tagline == "Weird and wonderful")
        #expect(entry.supportingLine == "Weird and wonderful")
        #expect(program(person: "Weirs", roleLabel: "Reading now", family: .systemMedium).supportingLine == "Reading now")
    }

    @Test("A song leading under a guest carries the guest line without touching the song's lines", arguments: [WidgetFamily.systemSmall, .systemMedium, .systemLarge])
    func guestLine(family: WidgetFamily) {
        let entry = NowPlayingTimelineEntry(nowPlayingItem: song, recentItems: [], family: family, guestLine: "In the studio: Ana Lucía Ríos")
        #expect(entry.guestLine == "In the studio: Ana Lucía Ríos")
        #expect(entry.artistName == "Juana Molina")
        #expect(entry.songTitle == "la paradoja")
    }

    @Test("A song with no guest carries no guest line")
    func noGuestLine() {
        #expect(NowPlayingTimelineEntry(nowPlayingItem: song, recentItems: [], family: .systemMedium).guestLine == nil)
    }
}

@Suite("NowPlayingTimelineEntry line limits")
struct NowPlayingTimelineEntryLineLimitsTests {
    private let song = NowPlayingItem(playcut: Playcut(
        id: 1, hour: 0, chronOrderID: 1, timeCreated: 0,
        songTitle: "la paradoja", labelName: nil, artistName: "Juana Molina", releaseTitle: nil
    ))
    private let headline = NowPlayingHeadline(program: taggedProgram, person: "DJ Hog")
    private let untaggedHeadline = NowPlayingHeadline(program: .untaggedStub, person: "DJ Hog")

    @Test("Small widgets stay compact at single-line song fields and 2+1 program hero")
    func smallStaysCompact() {
        let songEntry = NowPlayingTimelineEntry(nowPlayingItem: song, recentItems: [], family: .systemSmall)
        #expect(songEntry.lineLimits == .init(leading: 1, trailing: 1, supporting: 1, context: 1))

        let programEntry = NowPlayingTimelineEntry(headline: headline, logo: nil, recentItems: [], family: .systemSmall)
        #expect(programEntry.lineLimits == .init(leading: 2, trailing: 1, supporting: 1, context: 1))
    }

    @Test("Medium and up wrap both artist and title to two lines when no extra context line shares the stack", arguments: [WidgetFamily.systemMedium, .systemLarge, .systemExtraLarge])
    func mediumAndUpWrapSong(family: WidgetFamily) {
        let entry = NowPlayingTimelineEntry(nowPlayingItem: song, recentItems: [], family: family)
        #expect(entry.lineLimits.leading == 2)
        #expect(entry.lineLimits.trailing == 2)
    }

    @Test("Medium and up wrap single-line station entries up to three lines when the subtitle is empty", arguments: [WidgetFamily.systemMedium, .systemLarge, .systemExtraLarge])
    func singleLineStationWrapsFurther(family: WidgetFamily) {
        let singleLine = NowPlayingTimelineEntry.stationLine(
            WidgetStationLine(title: Playlist.stationName, subtitle: ""),
            recentItems: [],
            family: family
        )
        #expect(singleLine.lineLimits.leading == 3)

        let autoDJ = NowPlayingTimelineEntry.stationLine(
            WidgetStationLine(title: "Auto DJ", subtitle: Playlist.stationName),
            recentItems: [],
            family: family
        )
        #expect(autoDJ.lineLimits.leading == 2)
        #expect(autoDJ.lineLimits.trailing == 2)
    }

    @Test("Medium trims wrapping to stay within its height budget when a program or guest context line shares the stack")
    func mediumTrimsWithContextLine() {
        let withProgram = NowPlayingTimelineEntry(nowPlayingItem: song, recentItems: [], family: .systemMedium, headline: headline)
        #expect(withProgram.lineLimits.context == 2)
        #expect(withProgram.lineLimits.leading == 1)
        #expect(withProgram.lineLimits.trailing == 1)

        let withGuest = NowPlayingTimelineEntry(nowPlayingItem: song, recentItems: [], family: .systemMedium, guestLine: "In the studio: Ana Lucía Ríos")
        #expect(withGuest.lineLimits.context == 1)
        #expect(withGuest.lineLimits.leading == 2)
        #expect(withGuest.lineLimits.trailing == 1)
    }

    @Test("Large keeps two-line song wrapping in Header because programCard and guestLine sit above it")
    func largeHeaderKeepsWrappingWithContextAbove() {
        let withProgram = NowPlayingTimelineEntry(nowPlayingItem: song, recentItems: [], family: .systemLarge, headline: headline)
        #expect(withProgram.lineLimits.leading == 2)
        #expect(withProgram.lineLimits.trailing == 2)

        let withGuest = NowPlayingTimelineEntry(nowPlayingItem: song, recentItems: [], family: .systemLarge, guestLine: "In the studio: Ana Lucía Ríos")
        #expect(withGuest.lineLimits.context == 1)
        #expect(withGuest.lineLimits.leading == 2)
        #expect(withGuest.lineLimits.trailing == 2)
    }

    @Test("Program-leading entries allow the person line to wrap when no supporting line is present, and cap supporting lines by family", arguments: [
        (WidgetFamily.systemMedium, 1),
        (.systemLarge, 2),
        (.systemExtraLarge, 2),
    ])
    func programLeadsLineLimits(family: WidgetFamily, expectedSupporting: Int) {
        let withTagline = NowPlayingTimelineEntry(headline: headline, logo: nil, recentItems: [], family: family)
        #expect(withTagline.lineLimits.leading == 2)
        #expect(withTagline.lineLimits.trailing == 1)
        #expect(withTagline.lineLimits.supporting == expectedSupporting)

        let withoutTagline = NowPlayingTimelineEntry(headline: untaggedHeadline, logo: nil, recentItems: [], family: family)
        #expect(withoutTagline.lineLimits.leading == 2)
        #expect(withoutTagline.lineLimits.trailing == 2)
    }

    @Test("SongInfoColumn omits an empty trailing line instead of reserving a blank row")
    @MainActor
    func songInfoColumnOmitsEmptyTrailingLine() {
        let singleLine = NowPlayingTimelineEntry.stationLine(
            WidgetStationLine(title: Playlist.stationName, subtitle: ""),
            recentItems: [],
            family: .systemMedium
        )
        let twoLine = NowPlayingTimelineEntry.stationLine(
            WidgetStationLine(title: "Auto DJ", subtitle: Playlist.stationName),
            recentItems: [],
            family: .systemMedium
        )

        let singleSize = Self.fittedSize(of: SongInfoColumn(
            song: singleLine,
            leadingField: .artistName,
            leadingFont: .headline,
            trailingFont: .subheadline,
            leadingLineLimit: singleLine.lineLimits.leading,
            trailingLineLimit: singleLine.lineLimits.trailing,
            spacing: 2
        ) { EmptyView() }, width: 170)

        let twoSize = Self.fittedSize(of: SongInfoColumn(
            song: twoLine,
            leadingField: .artistName,
            leadingFont: .headline,
            trailingFont: .subheadline,
            leadingLineLimit: twoLine.lineLimits.leading,
            trailingLineLimit: twoLine.lineLimits.trailing,
            spacing: 2
        ) { EmptyView() }, width: 170)

        #expect(singleSize.height < twoSize.height)
    }

    @Test("Wrapping long text fits inside a standard medium widget alongside a bordered PlayButton across all Medium layouts")
    @MainActor
    func mediumWrappingFitsWithPlayButton() {
        let longSong = NowPlayingItem(playcut: Playcut(
            id: 2, hour: 0, chronOrderID: 2, timeCreated: 0,
            songTitle: "Sleep (Murray Ostril: They Don't Sleep Anymore on the Beach)",
            labelName: nil,
            artistName: "A Silver Mt. Zion Memorial Orchestra & Tra-La-La Band",
            releaseTitle: nil
        ))
        let songEntry = NowPlayingTimelineEntry(nowPlayingItem: longSong, recentItems: [], family: .systemMedium)
        let songLimits = songEntry.lineLimits

        let singleLineHeight = Self.fittedSize(of: SongInfoColumn(
            song: songEntry,
            leadingField: .artistName,
            leadingFont: .headline,
            trailingFont: .subheadline,
            leadingLineLimit: 1,
            trailingLineLimit: 1,
            spacing: 2
        ) { EmptyView() }, width: 170).height

        let wrappedHeight = Self.fittedSize(of: SongInfoColumn(
            song: songEntry,
            leadingField: .artistName,
            leadingFont: .headline,
            trailingFont: .subheadline,
            leadingLineLimit: songLimits.leading,
            trailingLineLimit: songLimits.trailing,
            spacing: 2
        ) { EmptyView() }, width: 170).height

        let songStackHeight = Self.fittedSize(of: VStack(alignment: .leading, spacing: 6) {
            SongInfoColumn(
                song: songEntry,
                leadingField: .artistName,
                leadingFont: .headline,
                trailingFont: .subheadline,
                leadingLineLimit: songLimits.leading,
                trailingLineLimit: songLimits.trailing,
                spacing: 2
            ) { EmptyView() }
            PlayButton()
                .buttonStyle(.bordered)
                .layoutPriority(1)
        }, width: 170).height

        // Specialty song with a long 2-line program name
        let longProgram = SpecialtyShowRef.untaggedStub
        let longHeadline = NowPlayingHeadline(program: longProgram, person: "DJ Sidechain")
        let programSongEntry = NowPlayingTimelineEntry(nowPlayingItem: longSong, recentItems: [], family: .systemMedium, headline: longHeadline)
        let programSongLimits = programSongEntry.lineLimits
        let programSongHeight = Self.fittedSize(of: VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(longHeadline.program.name)
                    .font(.caption)
                    .lineLimit(programSongLimits.context)
                SongInfoColumn(
                    song: programSongEntry,
                    leadingField: .artistName,
                    leadingFont: .headline,
                    trailingFont: .subheadline,
                    leadingLineLimit: programSongLimits.leading,
                    trailingLineLimit: programSongLimits.trailing,
                    spacing: 2
                ) { EmptyView() }
            }
            PlayButton()
                .buttonStyle(.bordered)
                .layoutPriority(1)
        }, width: 170).height

        // Program-leading entry with a supporting tagline
        let programLeadsEntry = NowPlayingTimelineEntry(headline: headline, logo: nil, recentItems: [], family: .systemMedium)
        let programLeadsLimits = programLeadsEntry.lineLimits
        let programLeadsHeight = Self.fittedSize(of: VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Nothing Special Eventually Radio Hour")
                    .font(.headline)
                    .lineLimit(programLeadsLimits.leading)
                Text("DJ Hog")
                    .font(.subheadline)
                    .lineLimit(programLeadsLimits.trailing)
                Text("Weird and wonderful experimental cuts all night long")
                    .font(.caption)
                    .lineLimit(programLeadsLimits.supporting)
            }
            PlayButton()
                .buttonStyle(.bordered)
                .layoutPriority(1)
        }, width: 170).height

        // Actually wraps beyond 1+1 lines, and every Medium layout stays inside ~123pt inner height with a bordered PlayButton.
        #expect(wrappedHeight > singleLineHeight)
        #expect(songStackHeight <= 123)
        #expect(programSongHeight <= 123)
        #expect(programLeadsHeight <= 123)
    }

    @MainActor
    private static func fittedSize<V: View>(of view: V, width: CGFloat) -> CGSize {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }
}
