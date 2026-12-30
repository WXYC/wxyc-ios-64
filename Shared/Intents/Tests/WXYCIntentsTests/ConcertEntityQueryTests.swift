//
//  ConcertEntityQueryTests.swift
//  WXYCIntents
//
//  Verifies ConcertEntityQuery's identifier-lookup path, mirroring
//  PlaycutEntityQueryTests / ShowEntityQueryTests, and that the zero-argument
//  query the AppIntents runtime constructs resolves through its
//  `concertsFetching` dependency (#1281). Those tests assign the dependency on
//  the query itself: reading one that was only registered with
//  `AppDependencyManager` traps outside the runtime (#1135), and the manager is
//  shared by the whole process.
//  Includes an order-preservation guarantee so a source that resolves ids out
//  of order (dict lookup, DB query) still hands entities back in the caller's
//  order per the AppIntents contract.
//
//  Created by Jake Bromberg on 07/24/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Foundation
import Testing
import Concerts
import ConcertsTesting
@testable import WXYCIntents

@Suite("ConcertEntityQuery")
struct ConcertEntityQueryTests {
    @Test("resolves identifiers via the injected source")
    func entitiesForIdentifiersUsesSource() async throws {
        let jessica = Concert.stub(id: 1, headliningArtistRaw: "Jessica Pratt")
        let juana = Concert.stub(id: 2, headliningArtistRaw: "Juana Molina")
        let source: ConcertEntityQuery.ConcertSource = { ids in
            [jessica, juana].filter { ids.contains($0.id) }
        }
        let query = ConcertEntityQuery(source: source)

        let jessicaID = try #require(ConcertID(concertID: 1))
        let juanaID = try #require(ConcertID(concertID: 2))
        let entities = try await query.entities(for: [jessicaID, juanaID])

        #expect(entities.map(\.id) == [jessicaID, juanaID])
    }

    @Test("preserves the caller's identifier order even when the source returns them re-ordered")
    func entitiesForIdentifiersPreservesOrder() async throws {
        let jessica = Concert.stub(id: 1, headliningArtistRaw: "Jessica Pratt")
        let juana = Concert.stub(id: 2, headliningArtistRaw: "Juana Molina")
        // Source deliberately returns 2 before 1 to force the query's
        // dict-then-order-by-input path to do real work.
        let source: ConcertEntityQuery.ConcertSource = { _ in [juana, jessica] }
        let query = ConcertEntityQuery(source: source)

        let jessicaID = try #require(ConcertID(concertID: 1))
        let juanaID = try #require(ConcertID(concertID: 2))
        let entities = try await query.entities(for: [jessicaID, juanaID])

        #expect(entities.map(\.id) == [jessicaID, juanaID])
    }

    @Test("returns only the entities the source supplies")
    func entitiesForIdentifiersDropsUnknownIDs() async throws {
        let jessica = Concert.stub(id: 1, headliningArtistRaw: "Jessica Pratt")
        let source: ConcertEntityQuery.ConcertSource = { ids in
            [jessica].filter { ids.contains($0.id) }
        }
        let query = ConcertEntityQuery(source: source)

        let jessicaID = try #require(ConcertID(concertID: 1))
        let unknownID = try #require(ConcertID(concertID: 999))
        let entities = try await query.entities(for: [jessicaID, unknownID])

        #expect(entities.map(\.id) == [jessicaID])
    }

    // MARK: - Zero-argument query

    @Test("the zero-argument query looks ids up in the curated window without fetching them one by one")
    func defaultQueryResolvesFromCuratedWindow() async throws {
        let fetcher = StubConcertsFetcher(pages: [.window([
            .stub(id: 1, headliningArtistRaw: "Jessica Pratt"),
            .stub(id: 2, headliningArtistRaw: "Juana Molina"),
        ])])
        let juanaID = try #require(ConcertID(concertID: 2))

        let entities = try await makeDefaultQuery(fetcher).entities(for: [juanaID])

        #expect(entities.map(\.headlinerName) == ["Juana Molina"])
        #expect(fetcher.requests.map(\.curated) == [true])
        #expect(fetcher.concertIDRequests.isEmpty)
    }

    @Test("the zero-argument query fetches ids outside the window, and one missing id doesn't fail the rest")
    func defaultQueryFallsBackToFetchingByID() async throws {
        let fetcher = StubConcertsFetcher(
            pages: [.window([.stub(id: 1, headliningArtistRaw: "Jessica Pratt")])],
            concertsByID: [2: .stub(id: 2, headliningArtistRaw: "Juana Molina")]
        )
        let ids = try [2, 999, 1].map { try #require(ConcertID(concertID: $0)) }

        let entities = try await makeDefaultQuery(fetcher).entities(for: ids)

        #expect(entities.map(\.headlinerName) == ["Juana Molina", "Jessica Pratt"])
        #expect(Set(fetcher.concertIDRequests) == [2, 999])
    }

    @Test("the zero-argument query still resolves a cancelled concert by id")
    func defaultQueryResolvesCancelledConcert() async throws {
        let fetcher = StubConcertsFetcher(pages: [.window([.stub(id: 1, status: .cancelled)])])
        let id = try #require(ConcertID(concertID: 1))

        let entities = try await makeDefaultQuery(fetcher).entities(for: [id])

        #expect(entities.map(\.id) == [id])
    }

    @Test("the zero-argument query suggests the curated window without its cancelled concerts")
    func defaultQuerySuggestsActiveConcerts() async throws {
        let fetcher = StubConcertsFetcher(pages: [.window([
            .stub(id: 1, headliningArtistRaw: "Jessica Pratt"),
            .stub(id: 2, headliningArtistRaw: "Juana Molina", status: .cancelled),
            .stub(id: 3, headliningArtistRaw: "Stereolab", status: .soldOut),
        ])])

        let suggestions = try await makeDefaultQuery(fetcher).suggestedEntities()

        #expect(suggestions.map(\.headlinerName) == ["Jessica Pratt", "Stereolab"])
        #expect(fetcher.requests.map(\.curated) == [true])
    }

    @Test("in the widget process, ids resolve to nothing and suggestions report the failure")
    func defaultQueryHandlesWidgetFetcher() async throws {
        let query = makeDefaultQuery(WidgetSafeConcertsFetching())
        let id = try #require(ConcertID(concertID: 1))

        #expect(try await query.entities(for: [id]).isEmpty)
        await #expect(throws: WidgetSafeConcertsFetching.Error.unavailable) {
            try await query.suggestedEntities()
        }
    }

    /// The query as the AppIntents runtime builds it, with `fetcher` as its dependency.
    private func makeDefaultQuery(_ fetcher: any ConcertsFetching) -> ConcertEntityQuery {
        let query = ConcertEntityQuery()
        query.concertsFetching = fetcher
        return query
    }
}

// MARK: - Fixtures

private extension ConcertsResponse {
    /// A single, final page holding `concerts`.
    static func window(_ concerts: [Concert]) -> ConcertsResponse {
        ConcertsResponse(
            concerts: concerts,
            pagination: PaginationInfo(page: 1, limit: 100, total: concerts.count, hasMore: false)
        )
    }
}
