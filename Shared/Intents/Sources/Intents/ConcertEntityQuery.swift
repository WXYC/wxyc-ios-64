//
//  ConcertEntityQuery.swift
//  Intents
//
//  AppEntity query for ConcertEntity, mirroring `PlaycutEntityQuery`. The
//  query the AppIntents runtime builds with `init()` resolves ids and
//  suggestions through the `concertsFetching` `@Dependency`; tests can inject
//  a source instead. F3 wires the iOS 27-gated `IndexedEntityQuery` reindex
//  handlers (`ConcertEntityQuery+IndexedEntityQuery.swift`), which read the
//  `reindexer`/`concertsFetching`/`analytics` `@Dependency` properties below.
//
//  All three `@Dependency`-backed properties are declared here — not in the
//  F3 extension file — because a Swift extension cannot add stored
//  properties, and `@Dependency`'s backing storage is a stored property.
//  `reindexer`/`analytics` are unused outside the iOS 27 reindex extension
//  but must live on the primary struct declaration for that extension to
//  reach them, mirroring `PlaycutEntityQuery`'s properties exactly.
//
//  Created by Jake Bromberg on 07/24/26.
//  Copyright © 2026 WXYC. All rights reserved.
//

import Analytics
import AppIntents
import Concerts
import Core
import Foundation

public struct ConcertEntityQuery: EntityQuery {
    public typealias ConcertSource = @Sendable ([Int]) async -> [Concert]

    /// Donation seam the F3 reindex handlers use to re-donate entities to
    /// Spotlight. See the stored-property-in-an-extension rationale above.
    @Dependency
    var reindexer: any SpotlightReindexer<Concert>

    /// Production concert source for `entities(for:)`, `suggestedEntities()`,
    /// and the F3 reindex handlers. Injected the same way
    /// `PlaycutEntityQuery.historyStore` is — there's no app-level call site
    /// between the system and a query through which to pass one as a
    /// parameter, unlike `ToursNearMe.perform()` (app target), which builds
    /// its own via `AppIntentServices.concertsFetcher()`.
    @Dependency
    var concertsFetching: any ConcertsFetching

    /// Analytics seam the F3 reindex handlers use to report
    /// `SpotlightReindexRequested` (#445). See the stored-property-in-an-
    /// extension rationale above.
    @Dependency
    var analytics: any AnalyticsService

    /// Injectable seam for tests. `nil` in production, where `init()` (the
    /// AppIntents runtime's entry point) leaves it unset and the query falls
    /// back to `concertsFetching`.
    private let source: ConcertSource?

    public init() {
        self.source = nil
    }

    public init(source: @escaping ConcertSource) {
        self.source = source
    }

    /// Resolves `identifiers` to entities via the injected source (tests) or
    /// `concertsFetching` (production). A cancelled show still resolves, so a
    /// saved shortcut or an already-indexed result can open it. `identifiers`
    /// bridges to the backend's `Int` id space first (see `EntityID.concertID`),
    /// dropping any entry that doesn't fit — defensive, never the case for an
    /// id this app itself constructed. The result preserves the input order and
    /// drops ids that don't exist, matching the AppIntents `entities(for:)`
    /// contract; a lookup that failed for any other reason throws, so a saved
    /// shortcut doesn't lose its concert while offline. If the source returns duplicate ids the first
    /// one wins — the query never traps. See `EntityQueryResolution.swift` for
    /// the shared keyed-by-backend-id resolution this delegates to.
    public func entities(for identifiers: [ConcertID]) async throws -> [ConcertEntity] {
        try await resolveEntities(
            identifiers: identifiers,
            rawID: \.concertID,
            from: resolveConcerts(for:),
            id: \.id,
            makeEntity: ConcertEntity.init(concert:)
        )
    }

    /// The upcoming curated concerts a Shortcuts picker or Siri offers, leaving
    /// out cancelled shows. A failed fetch throws rather than claiming there
    /// are no concerts.
    public func suggestedEntities() async throws -> [ConcertEntity] {
        guard source == nil else { return [] }
        return try await curatedWindow()
            .filter { $0.status != .cancelled }
            .compactMap(ConcertEntity.init(concert:))
    }

    /// The most ids fetched directly, without trying the curated window first,
    /// and the most by-id requests in flight at once.
    private static let directLookupLimit = 5

    /// Fetches a few `ids` directly, so opening one concert doesn't wait for the
    /// whole curated window. A larger batch is looked up in the window first,
    /// and only the rest are fetched by id: a past, uncurated, or later-page
    /// concert is still a valid id. A failed window fetch throws rather than
    /// sending a request per id to a server that is already failing.
    private func resolveConcerts(for ids: [Int]) async throws -> [Concert] {
        if let source {
            return await source(ids)
        }
        guard !ids.isEmpty else { return [] }

        let requested = Set(ids)
        guard requested.count > Self.directLookupLimit else {
            return try await fetchConcerts(requested)
        }

        let found = try await curatedWindow().filter { requested.contains($0.id) }
        return try await found + fetchConcerts(requested.subtracting(found.map(\.id)))
    }

    /// Fetches `ids` by id, up to `directLookupLimit` at a time. Only a 404
    /// leaves an id out; any other error is thrown.
    private func fetchConcerts(_ ids: Set<Int>) async throws -> [Concert] {
        let fetcher = concertsFetching
        return try await withThrowingTaskGroup(of: Concert?.self) { group in
            var concerts: [Concert] = []
            for (index, id) in ids.enumerated() {
                // Each request past the limit waits for an earlier one to finish.
                if index >= Self.directLookupLimit, let concert = try await group.next() ?? nil {
                    concerts.append(concert)
                }
                group.addTask {
                    do {
                        return try await fetcher.fetchConcert(id: id)
                    } catch let error as HTTPStatusError where error.statusCode == 404 {
                        return nil
                    }
                }
            }
            for try await case let concert? in group {
                concerts.append(concert)
            }
            return concerts
        }
    }

    /// Fetches the same curated window `ToursNearMeQuery` answers from.
    private func curatedWindow() async throws -> [Concert] {
        let params = ToursNearMeQuery.fetchRequestParameters(now: Date())
        return try await concertsFetching.fetchConcerts(
            curated: params.curated,
            from: params.from,
            to: params.to,
            page: params.page,
            limit: params.limit
        ).concerts
    }
}
