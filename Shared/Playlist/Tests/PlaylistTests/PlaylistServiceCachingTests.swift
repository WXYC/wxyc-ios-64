//
//  PlaylistServiceCachingTests.swift
//  Playlist
//
//  Tests for PlaylistService caching functionality including:
//  - Loading cached playlists on initialization
//  - Cache expiration handling
//  - Background refresh always fetching fresh data
//  - Regular fetching caching results
//  - fetchPlaylist(), the widget read, never caching a failed or cancelled fetch
//
//  Created by Jake Bromberg on 12/04/25.
//  Copyright © 2025 WXYC. All rights reserved.
//

import Testing
import Foundation
import PlaylistTesting
@testable import Playlist
@testable import Caching

// MARK: - Tests

@Suite("PlaylistService Caching Tests")
struct PlaylistServiceCachingTests {

    // MARK: - Cache Loading Tests
    
    @Test("Loads cached playlist on initialization if available", .timeLimit(.minutes(1)))
    func loadsCachedPlaylistOnInit() async throws {
        // Given - Set up cache with a playlist
        let mockCache = InMemoryCache()
        let cacheCoordinator = CacheCoordinator(cache: mockCache)
        let cachedPlaylist = Playlist.stub(playcuts: [.stub(songTitle: "Cached Song", artistName: "Cached Artist")])

        // Cache the playlist
        await cacheCoordinator.set(
            value: cachedPlaylist,
            for: PlaylistCacheKey.playlist,
            lifespan: 15 * 60
        )

        // When - Create service (should load from cache)
        let mockFetcher = MockPlaylistFetcher()
        let service = PlaylistService(
            fetcher: mockFetcher,
            interval: 30,
            cacheCoordinator: cacheCoordinator
        )

        // Wait a bit for async cache loading
        try await Task.sleep(for: .milliseconds(100))

        // Then - Should yield cached playlist immediately
        var iterator = service.updates().makeAsyncIterator()
        let firstPlaylist = await iterator.next()

        #expect(firstPlaylist?.playcuts.first?.songTitle == "Cached Song")
        // Note: fetcher may have been called by the time we check, so we just verify we got cached data
    }

    @Test("Does not load expired cached playlist", .timeLimit(.minutes(1)))
    func doesNotLoadExpiredCache() async throws {
        // Given - Set up cache with expired playlist
        let mockCache = InMemoryCache()
        let cacheCoordinator = CacheCoordinator(cache: mockCache)
        let expiredPlaylist = Playlist.stub(playcuts: [.stub(songTitle: "Expired Song", artistName: "Expired Artist")])

        // Create an expired record manually
        let encoder = JSONEncoder()
        let encoded = try encoder.encode(expiredPlaylist)
        let expiredMetadata = CacheMetadata(
            timestamp: Date.timeIntervalSinceReferenceDate - (16 * 60), // 16 minutes ago
            lifespan: 15 * 60 // 15 minute lifespan
        )
        mockCache.set(encoded, metadata: expiredMetadata, for: PlaylistCacheKey.playlist)

        // When - Create service
        let mockFetcher = MockPlaylistFetcher()
        mockFetcher.playlistToReturn = .stub(playcuts: [
            .stub(id: 2, hour: 2000, songTitle: "Fresh Song", artistName: "Fresh Artist")
        ])

        let service = PlaylistService(
            fetcher: mockFetcher,
            interval: 0.1,
            cacheCoordinator: cacheCoordinator
        )

        // Wait for initial load attempt
        try await Task.sleep(for: .milliseconds(100))

        // Then - Should fetch fresh data, not use expired cache
        var iterator = service.updates().makeAsyncIterator()
        let firstPlaylist = await iterator.next()
        
        #expect(firstPlaylist?.playcuts.first?.songTitle == "Fresh Song")
        #expect(firstPlaylist?.playcuts.first?.songTitle != "Expired Song")
    }

    // MARK: - Multiple Subscribers

    @Test("A second subscriber gets the same updates and adds no fetch", .timeLimit(.minutes(1)))
    func secondSubscriberSharesTheFetch() async throws {
        let mockFetcher = MockPlaylistFetcher()
        mockFetcher.playlistToReturn = .stub(playcuts: [.stub(songTitle: "la paradoja", artistName: "Juana Molina")])
        let service = PlaylistService(
            fetcher: mockFetcher,
            interval: 30,
            cacheCoordinator: CacheCoordinator(cache: InMemoryCache())
        )

        var first = service.updates().makeAsyncIterator()
        var second = service.updates().makeAsyncIterator()

        #expect(await first.next()?.playcuts.first?.songTitle == "la paradoja")
        #expect(await second.next()?.playcuts.first?.songTitle == "la paradoja")
        #expect(mockFetcher.callCount == 1)
    }

    // MARK: - fetchAndCachePlaylist Tests

    @Test("fetchAndCachePlaylist always fetches fresh data")
    func fetchAndCachePlaylistAlwaysFetchesFresh() async throws {
        // Given - Set up service with cached data
        let mockCache = InMemoryCache()
        let cacheCoordinator = CacheCoordinator(cache: mockCache)
        let cachedPlaylist = Playlist.stub(playcuts: [.stub(songTitle: "Cached Song", artistName: "Cached Artist")])

        await cacheCoordinator.set(
            value: cachedPlaylist,
            for: PlaylistCacheKey.playlist,
            lifespan: 15 * 60
        )

        let mockFetcher = MockPlaylistFetcher()
        mockFetcher.playlistToReturn = .stub(playcuts: [
            .stub(id: 2, hour: 2000, songTitle: "Fresh Song", artistName: "Fresh Artist")
        ])

        let service = PlaylistService(
            fetcher: mockFetcher,
            interval: 30,
            cacheCoordinator: cacheCoordinator
        )

        // When - Call fetchAndCachePlaylist (should ignore cache)
        let fetchedPlaylist = await service.fetchAndCachePlaylist()

        // Then - Should return fresh data
        #expect(fetchedPlaylist.playcuts.first?.songTitle == "Fresh Song")
        #expect(mockFetcher.callCount == 1)
    
        // And - Cache should be updated with fresh data
        let cached: Playlist = try await cacheCoordinator.value(for: PlaylistCacheKey.playlist)
        #expect(cached.playcuts.first?.songTitle == "Fresh Song")
    }

    @Test("fetchAndCachePlaylist updates cache even if playlist unchanged")
    func fetchAndCachePlaylistUpdatesCacheEvenIfUnchanged() async throws {
        // Given
        let mockCache = InMemoryCache()
        let cacheCoordinator = CacheCoordinator(cache: mockCache)
        let mockFetcher = MockPlaylistFetcher()
        mockFetcher.playlistToReturn = .stub(playcuts: [.stub(songTitle: "Same Song", artistName: "Same Artist")])

        let service = PlaylistService(
            fetcher: mockFetcher,
            interval: 30,
            cacheCoordinator: cacheCoordinator
        )

        // When - Fetch and cache
        _ = await service.fetchAndCachePlaylist()

        // Then - Cache should be updated (timestamp refreshed)
        let cached: Playlist = try await cacheCoordinator.value(for: PlaylistCacheKey.playlist)
        #expect(cached.playcuts.first?.songTitle == "Same Song")
    }

    // MARK: - fetchPlaylist Tests

    @Test(
        "fetchPlaylist does not cache a content-empty fetch",
        arguments: [Playlist.empty, .stub(onAir: .automation)]
    )
    func fetchPlaylistDoesNotCacheEmptyFetch(emptyPlaylist: Playlist) async throws {
        // Given - nothing cached, and a fetch that failed (or carried only an `onAir` value)
        let cacheCoordinator = CacheCoordinator(cache: InMemoryCache())
        let mockFetcher = MockPlaylistFetcher()
        mockFetcher.playlistToReturn = emptyPlaylist
        let service = PlaylistService(
            fetcher: mockFetcher,
            interval: 30,
            cacheCoordinator: cacheCoordinator
        )

        // When
        let failed = await service.fetchPlaylist()

        // Then - the caller sees the empty result, and the cache still reads as a miss
        #expect(failed == emptyPlaylist)
        #expect(await cacheCoordinator.allEntries().isEmpty)
        #expect(await service.isCacheExpired())

        // And - the next read goes back to the network, and its good result is cached
        mockFetcher.playlistToReturn = .stub(playcuts: [.stub(songTitle: "la paradoja", artistName: "Juana Molina")])
        let recovered = await service.fetchPlaylist()

        #expect(recovered.playcuts.first?.songTitle == "la paradoja")
        #expect(mockFetcher.callCount == 2)
        #expect(await service.isCacheExpired() == false)
    }

    @Test("fetchPlaylist does not cache the result of a cancelled task", .timeLimit(.minutes(1)))
    func fetchPlaylistDoesNotCacheCancelledFetch() async throws {
        // Given - a fetch that returns a full playlist only once its task is cancelled, so the
        // empty-playlist check cannot be what keeps it out of the cache
        let cacheCoordinator = CacheCoordinator(cache: InMemoryCache())
        let fetcher = CancellationAwaitingFetcher()
        let service = PlaylistService(
            fetcher: fetcher,
            interval: 30,
            cacheCoordinator: cacheCoordinator
        )

        // When - the task is cancelled with the fetch in flight
        let task = Task { await service.fetchPlaylist() }
        while await fetcher.hasStarted == false {
            await Task.yield()
        }
        task.cancel()
        let playlist = await task.value

        // Then
        #expect(playlist.playcuts.first?.songTitle == "Back, Baby")
        #expect(await cacheCoordinator.allEntries().isEmpty)
        #expect(await service.isCacheExpired())
    }

    @Test("fetchPlaylist serves a live cached playlist without fetching")
    func fetchPlaylistKeepsLiveCachedPlaylist() async throws {
        // Given - a good cached playlist and a fetcher that would fail
        let cacheCoordinator = CacheCoordinator(cache: InMemoryCache())
        await cacheCoordinator.set(
            value: Playlist.stub(playcuts: [.stub(songTitle: "la paradoja", artistName: "Juana Molina")]),
            for: PlaylistCacheKey.playlist,
            lifespan: 15 * 60
        )
        let mockFetcher = MockPlaylistFetcher()
        mockFetcher.playlistToReturn = .empty
        let service = PlaylistService(
            fetcher: mockFetcher,
            interval: 30,
            cacheCoordinator: cacheCoordinator
        )

        // When
        let playlist = await service.fetchPlaylist()

        // Then
        #expect(playlist.playcuts.first?.songTitle == "la paradoja")
        #expect(mockFetcher.callCount == 0)
        let surviving: Playlist = try await cacheCoordinator.value(for: PlaylistCacheKey.playlist)
        #expect(surviving == playlist)
    }

    // MARK: - Regular Fetching Caching Tests

    @Test("Regular fetching caches results", .timeLimit(.minutes(1)))
    func regularFetchingCachesResults() async throws {
        // Given
        let mockCache = InMemoryCache()
        let cacheCoordinator = CacheCoordinator(cache: mockCache)
        let mockFetcher = MockPlaylistFetcher()
        mockFetcher.playlistToReturn = .stub(playcuts: [.stub(songTitle: "Fetched Song", artistName: "Fetched Artist")])
        
        let service = PlaylistService(
            fetcher: mockFetcher,
            interval: 0.1,
            cacheCoordinator: cacheCoordinator
        )

        // When - Start observing (triggers fetch)
        var iterator = service.updates().makeAsyncIterator()
        _ = await iterator.next()

        // Wait for fetch to complete and cache
        try await Task.sleep(for: .milliseconds(150))

        // Then - Cache should contain the fetched playlist
        let cached: Playlist = try await cacheCoordinator.value(for: PlaylistCacheKey.playlist)
        #expect(cached.playcuts.first?.songTitle == "Fetched Song")
    }
        
    // MARK: - Cache Expiration Tests

    @Test("Cache expires after 15 minutes")
    func cacheExpiresAfter15Minutes() async throws {
        // Given - Create a playlist cached 16 minutes ago
        let mockCache = InMemoryCache()
        let cacheCoordinator = CacheCoordinator(cache: mockCache)
        let oldPlaylist = Playlist.stub(playcuts: [.stub(songTitle: "Old Song", artistName: "Old Artist")])
        
        // Manually create expired record
        let encoder = JSONEncoder()
        let encoded = try encoder.encode(oldPlaylist)
        let expiredMetadata = CacheMetadata(
            timestamp: Date.timeIntervalSinceReferenceDate - (16 * 60), // 16 minutes ago
            lifespan: 15 * 60 // 15 minute lifespan
        )
        mockCache.set(encoded, metadata: expiredMetadata, for: PlaylistCacheKey.playlist)
    
        // When - Try to retrieve
        // Then - Should throw noCachedResult error
        await #expect(throws: CacheCoordinator.Error.noCachedResult) {
            let _: Playlist = try await cacheCoordinator.value(for: PlaylistCacheKey.playlist)
        }
    }

    @Test("Cache is valid within 15 minutes")
    func cacheIsValidWithin15Minutes() async throws {
        // Given - Create a playlist cached 10 minutes ago
        let mockCache = InMemoryCache()
        let cacheCoordinator = CacheCoordinator(cache: mockCache)
        let recentPlaylist = Playlist.stub(playcuts: [.stub(songTitle: "Recent Song", artistName: "Recent Artist")])

        // Manually create recent record
        let encoder = JSONEncoder()
        let encoded = try encoder.encode(recentPlaylist)
        let recentMetadata = CacheMetadata(
            timestamp: Date.timeIntervalSinceReferenceDate - (10 * 60), // 10 minutes ago
            lifespan: 15 * 60
        )
        mockCache.set(encoded, metadata: recentMetadata, for: PlaylistCacheKey.playlist)
        
        // When - Try to retrieve
        let cached: Playlist = try await cacheCoordinator.value(for: PlaylistCacheKey.playlist)

        // Then - Should succeed
        #expect(cached.playcuts.first?.songTitle == "Recent Song")
    }
}

// MARK: - Test Doubles

/// A fetcher that suspends until its surrounding task is cancelled, then returns a full playlist
/// anyway: the response that lands just as the caller gives up.
private actor CancellationAwaitingFetcher: PlaylistFetcherProtocol {
    private(set) var hasStarted = false

    func fetchPlaylist() async -> Playlist {
        hasStarted = true
        while !Task.isCancelled {
            await Task.yield()
        }
        return .stub(playcuts: [.stub(songTitle: "Back, Baby", artistName: "Jessica Pratt")])
    }
}
