//
//  ConcertEntityTests.swift
//  WXYCIntents
//
//  Verifies that ConcertEntity mirrors the source Concert's identity and
//  displayable fields (headliner, venue, date), that the id-bridging
//  initializer guards a negative backend id rather than crashing on the
//  UInt64(negative) conversion, and that the CoreSpotlight attribute set
//  links back to the entity id for OpenConcert routing and surfaces the
//  concert's poster image as the Spotlight thumbnail.
//
//  Created by Jake Bromberg on 07/24/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import Testing
import Concerts
import ConcertsTesting
import Core
@testable import WXYCIntents
#if !os(watchOS) && !os(tvOS)
import CoreSpotlight
#endif

@Suite("ConcertEntity")
struct ConcertEntityTests {
    @Test("mirrors the source concert's id")
    func mirrorsSourceConcertID() throws {
        let concert = Concert.stub(id: 42)
        let entity = try #require(ConcertEntity(concert: concert))

        #expect(entity.id.concertID == 42)
        #expect(entity.id == ConcertID(concertID: 42))
    }

    @Test("round-trips its id through the EntityIdentifier string form")
    func roundTripsIdentifierViaString() throws {
        let entity = try #require(ConcertEntity(concert: .stub(id: 12345)))
        let identifierString = entity.id.entityIdentifierString

        let decoded = ConcertID.entityIdentifier(for: identifierString)

        #expect(decoded == entity.id)
    }

    @Test("fails to build an entity for a negative concert id rather than crashing")
    func failsForNegativeID() {
        let concert = Concert.stub(id: -1)

        #expect(ConcertEntity(concert: concert) == nil)
    }

    @Test("EntityID.concertID bridges a constructed id back to the backend's Int id space")
    func concertIDBridgeRoundTrips() {
        let id = ConcertID(concertID: 4821)

        #expect(id?.concertID == 4821)
    }

    @Test("ConcertID(concertID:) rejects a negative backend id rather than trapping")
    func concertIDInitializerRejectsNegative() {
        #expect(ConcertID(concertID: -1) == nil)
    }

    @Test("copies displayable metadata from the source concert")
    func copiesDisplayFields() throws {
        let concert = Concert.stub(
            id: 7,
            venue: .stub(name: "Cat's Cradle", city: "Carrboro", state: "NC"),
            headliningArtistRaw: "Jessica Pratt"
        )
        let entity = try #require(ConcertEntity(concert: concert))

        #expect(entity.headlinerName == "Jessica Pratt")
        #expect(entity.venueName == "Cat's Cradle")
    }

    @Test("prefers the concert's own title over the billed headliner when both are present")
    func headlinerPrefersConcertTitle() throws {
        let concert = Concert.stub(headliningArtistRaw: "Jessica Pratt", title: "Cat's Cradle Presents")
        let entity = try #require(ConcertEntity(concert: concert))

        #expect(entity.headlinerName == "Cat's Cradle Presents")
    }

    @Test("carries the source concert's starts-on date")
    func carriesStartsOn() throws {
        let concert = Concert.stub(startsOn: Concert.defaultStartsOn)
        let entity = try #require(ConcertEntity(concert: concert))

        #expect(entity.startsOn == Concert.defaultStartsOn)
    }

    @Test("composes the subtitle as venue — city, state")
    func subtitleComposesVenueLocation() throws {
        let concert = Concert.stub(venue: .stub(name: "Cat's Cradle", city: "Carrboro", state: "NC"))
        let entity = try #require(ConcertEntity(concert: concert))

        #expect(entity.subtitleText == "Cat's Cradle — Carrboro, NC")
    }

    @Test("leaves a city that carries no real place out of the subtitle", arguments: ["", "Unknown"])
    func subtitleOmitsMissingCity(city: String) throws {
        let concert = Concert.stub(venue: .stub(name: "Cat's Cradle", city: city, state: "NC"))
        let entity = try #require(ConcertEntity(concert: concert))

        #expect(entity.subtitleText == "Cat's Cradle — NC")
    }

    @Test("uses the headliner name as the display representation title")
    func displayRepresentationUsesHeadlinerName() throws {
        let concert = Concert.stub(headliningArtistRaw: "Chuquimamani-Condori")
        let entity = try #require(ConcertEntity(concert: concert))

        let representation = entity.displayRepresentation
        let titleString = String(localized: representation.title)

        #expect(titleString == "Chuquimamani-Condori")
    }

    @Test("the display subtitle leads with the station-zone day, so two nights at one venue differ")
    func displayRepresentationSubtitleCarriesDate() throws {
        let venue = Venue.stub(name: "Cat's Cradle", city: "Carrboro", state: "NC")
        let secondNight = try #require(
            Calendar.wxycStation.date(byAdding: .day, value: 1, to: Concert.defaultStartsOn)
        )

        let subtitles = try [Concert.defaultStartsOn, secondNight].map { startsOn in
            let entity = try #require(ConcertEntity(concert: .stub(venue: venue, startsOn: startsOn)))
            return String(localized: try #require(entity.displayRepresentation.subtitle))
        }

        #expect(subtitles == ["Sat, Aug 1 · Cat's Cradle — Carrboro, NC", "Sun, Aug 2 · Cat's Cradle — Carrboro, NC"])
    }

    #if !os(watchOS) && !os(tvOS)
    @Test("populates the CoreSpotlight attribute set with Spotlight-visible metadata")
    func attributeSetCarriesSpotlightFields() throws {
        let concert = Concert.stub(
            id: 4821,
            venue: .stub(name: "Cat's Cradle", city: "Carrboro", state: "NC"),
            startsOn: Concert.defaultStartsOn,
            headliningArtistRaw: "Jessica Pratt"
        )
        let entity = try #require(ConcertEntity(concert: concert))

        let set = entity.attributeSet

        #expect(set.title == "Jessica Pratt")
        #expect(set.contentDescription == entity.subtitleText)
        #expect(set.contentCreationDate == Concert.defaultStartsOn)
        #expect(set.relatedUniqueIdentifier == "4821")
    }

    @Test("surfaces the source concert's poster image as the Spotlight thumbnail")
    func attributeSetCarriesPosterThumbnail() throws {
        let poster = URL(string: "https://example.com/jessica-pratt-poster.jpg")
        let concert = Concert.stub(imageURL: poster)
        let entity = try #require(ConcertEntity(concert: concert))

        #expect(entity.attributeSet.thumbnailURL == poster)
    }

    @Test("attribute set thumbnail is nil when the source concert has no poster image")
    func attributeSetThumbnailNilWithoutPoster() throws {
        let concert = Concert.stub(imageURL: nil)
        let entity = try #require(ConcertEntity(concert: concert))

        #expect(entity.attributeSet.thumbnailURL == nil)
    }
    #endif
}
