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
import Synchronization
import Testing
import Concerts
import ConcertsTesting
import Core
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

    @Test("the zero-argument query fetches a single concert without waiting for the curated window")
    func defaultQueryFetchesSingleConcertDirectly() async throws {
        let fetcher = StubConcertsFetcher(
            pages: [.window([.stub(id: 2, headliningArtistRaw: "Juana Molina")])],
            concertsByID: [2: .stub(id: 2, headliningArtistRaw: "Juana Molina")]
        )
        let juanaID = try #require(ConcertID(concertID: 2))

        let entities = try await makeDefaultQuery(fetcher).entities(for: [juanaID])

        #expect(entities.map(\.headlinerName) == ["Juana Molina"])
        #expect(fetcher.requests.isEmpty)
        #expect(fetcher.concertIDRequests == [2])
    }

    @Test("the zero-argument query looks a large batch up in the curated window without fetching each id")
    func defaultQueryResolvesLargeBatchFromCuratedWindow() async throws {
        let fetcher = StubConcertsFetcher(pages: [.window((1...7).map { .stub(id: $0) })])
        let ids = try (1...6).map { try #require(ConcertID(concertID: $0)) }

        let entities = try await makeDefaultQuery(fetcher).entities(for: ids)

        #expect(entities.map(\.id) == ids)
        #expect(fetcher.requests.map(\.curated) == [true])
        #expect(fetcher.concertIDRequests.isEmpty)
    }

    @Test("the zero-argument query fetches ids outside the window, and one missing id doesn't fail the rest")
    func defaultQueryFallsBackToFetchingByID() async throws {
        let fetcher = StubConcertsFetcher(
            pages: [.window((1...5).map { .stub(id: $0) })],
            concertsByID: [6: .stub(id: 6)]
        )
        let ids = try [6, 999, 1, 2, 3, 4, 5].map { try #require(ConcertID(concertID: $0)) }

        let entities = try await makeDefaultQuery(fetcher).entities(for: ids)

        #expect(entities.map(\.id.concertID) == [6, 1, 2, 3, 4, 5])
        #expect(Set(fetcher.concertIDRequests) == [6, 999])
    }

    @Test("the zero-argument query still resolves a cancelled concert by id")
    func defaultQueryResolvesCancelledConcert() async throws {
        let fetcher = StubConcertsFetcher(pages: [], concertsByID: [1: .stub(id: 1, status: .cancelled)])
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

    @Test(
        "a lookup that fails for any reason but a 404 throws instead of dropping the concert",
        arguments: [
            URLError(.notConnectedToInternet),
            URLError(.timedOut),
            HTTPStatusError(statusCode: 401),
            HTTPStatusError(statusCode: 503),
            CancellationError(),
        ] as [any Error]
    )
    func defaultQueryReportsFailedLookup(error: any Error) async throws {
        // Id 1 resolves, so what fails the batch is id 2's own lookup.
        let fetcher = ScriptedConcertsFetcher(
            window: .success([]),
            byID: [1: .success(.stub(id: 1)), 2: .failure(error)]
        )
        let ids = try [1, 2].map { try #require(ConcertID(concertID: $0)) }

        await #expect(throws: (any Error).self) {
            try await makeDefaultQuery(fetcher).entities(for: ids)
        }
    }

    @Test("a large batch reports a failed window fetch instead of requesting every id")
    func defaultQueryReportsFailedWindowFetch() async throws {
        let fetcher = ScriptedConcertsFetcher(
            window: .failure(URLError(.timedOut)),
            byID: Dictionary(uniqueKeysWithValues: (1...6).map { ($0, .success(.stub(id: $0))) })
        )
        let ids = try (1...6).map { try #require(ConcertID(concertID: $0)) }

        await #expect(throws: URLError(.timedOut)) {
            try await makeDefaultQuery(fetcher).entities(for: ids)
        }
    }

    @Test("ids missing from the window are fetched at most five at a time")
    func defaultQueryCapsConcurrentLookups() async throws {
        let fetcher = InFlightCountingFetcher()
        let ids = try (1...20).map { try #require(ConcertID(concertID: $0)) }

        let entities = try await makeDefaultQuery(fetcher).entities(for: ids)

        #expect(entities.map(\.id) == ids)
        #expect(fetcher.mostInFlight <= 5)
    }

    @Test("in the widget process, ids and suggestions both report the failure")
    func defaultQueryHandlesWidgetFetcher() async throws {
        let query = makeDefaultQuery(WidgetSafeConcertsFetching())
        let id = try #require(ConcertID(concertID: 1))

        await #expect(throws: WidgetSafeConcertsFetching.Error.unavailable) {
            try await query.entities(for: [id])
        }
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

/// Answers the window and each by-id lookup with its own result, which
/// `StubConcertsFetcher` can't: its error fails every call.
private struct ScriptedConcertsFetcher: ConcertsFetching {
    let window: Result<[Concert], any Error>
    let byID: [Int: Result<Concert, any Error>]

    func fetchConcerts(curated: Bool, from: Date?, to: Date?, page: Int, limit: Int) async throws -> ConcertsResponse {
        .window(try window.get())
    }

    func fetchConcert(id: Int) async throws -> Concert {
        guard let result = byID[id] else { throw HTTPStatusError(statusCode: 404) }
        return try result.get()
    }
}

/// Has an empty window, and records the most by-id lookups that overlapped.
private final class InFlightCountingFetcher: ConcertsFetching {
    private let counts = Mutex((current: 0, most: 0))

    var mostInFlight: Int { counts.withLock { $0.most } }

    func fetchConcerts(curated: Bool, from: Date?, to: Date?, page: Int, limit: Int) async throws -> ConcertsResponse {
        .window([])
    }

    func fetchConcert(id: Int) async throws -> Concert {
        counts.withLock {
            $0.current += 1
            $0.most = max($0.most, $0.current)
        }
        // Long enough for every lookup the query starts together to overlap.
        try await Task.sleep(for: .milliseconds(20))
        counts.withLock { $0.current -= 1 }
        return .stub(id: id)
    }
}
