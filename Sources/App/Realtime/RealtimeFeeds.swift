//
//  RealtimeFeeds.swift
//  RailMapAPI
//

import LocomoSwift
import Vapor

/// Realtime feeds, downloaded once for all the requests that wait for them.
///
/// `RealtimeManager` caches the feeds, but each request that finds its cache
/// expired starts a download. With many clients, the provider would get them all
/// at the same time.
actor RealtimeFeeds {
    typealias Loader = @Sendable (DataSource, RealtimeFeedType) async throws -> RealtimeFeed

    private struct Key: Hashable {
        let source: String
        let type: RealtimeFeedType
    }

    private var downloads: [Key: Task<RealtimeFeed, Error>] = [:]
    private let load: Loader

    init(feedManager: FeedManager) {
        let manager = RealtimeManager()
        let national = NationalRealtime(feedManager: feedManager)
        load = {
            $0.hasNationalRealtime
                ? try await national.fetchFeed(from: $0, feedType: $1)
                : try await manager.fetchFeed(from: $0, feedType: $1)
        }
    }

    /// Tests replace the download.
    init(load: @escaping Loader) {
        self.load = load
    }

    func fetchFeed(from source: DataSource, feedType: RealtimeFeedType) async throws -> RealtimeFeed {
        let key = Key(source: source.identifier, type: feedType)
        if let download = downloads[key] { return try await download.value }

        let load = load
        let download = Task {
            do {
                return try await load(source, feedType)
            } catch {
                throw Self.abort(for: error, source: source, feedType: feedType)
            }
        }
        downloads[key] = download
        defer { downloads[key] = nil }
        return try await download.value
    }

    /// The answer for a download that failed. Without it, Vapor answers 500, as
    /// if the server had a bug.
    private static func abort(for error: Error, source: DataSource, feedType: RealtimeFeedType) -> Abort {
        if case RealtimeError.feedTypeNotAvailable = error {
            let available = source.availableRealtimeFeedTypes.map(\.description).sorted().joined(separator: ", ")
            return Abort(.notFound, reason: "La source '\(source.identifier)' n'a pas de flux '\(feedType)'. Flux disponibles : \(available)")
        }
        // Only the description: the error itself holds the URL, which can have a key.
        return Abort(.badGateway, reason: "Le flux '\(feedType)' de '\(source.identifier)' est indisponible chez le fournisseur : \(error.localizedDescription)")
    }

    func fetchTripUpdates(from source: DataSource) async throws -> [RealtimeTripUpdate] {
        try await fetchFeed(from: source, feedType: .tripUpdates).tripUpdates
    }

    func fetchVehiclePositions(from source: DataSource) async throws -> [RealtimeVehiclePosition] {
        try await fetchFeed(from: source, feedType: .vehiclePositions).vehiclePositions
    }

    func fetchServiceAlerts(from source: DataSource) async throws -> [RealtimeServiceAlert] {
        try await fetchFeed(from: source, feedType: .serviceAlerts).serviceAlerts
    }
}

/// Realtime feeds of a whole country, reduced to the trips of the schedules.
private actor NationalRealtime {
    private let feedManager: FeedManager
    /// Each source has its own trips, and so its own decoder and cache.
    private var managers: [String: (manager: RealtimeManager, filter: TripFilter)] = [:]

    init(feedManager: FeedManager) {
        self.feedManager = feedManager
    }

    func fetchFeed(from source: DataSource, feedType: RealtimeFeedType) async throws -> RealtimeFeed {
        // Without its schedules, a delay could not be tied to any train.
        let index = try await feedManager.getFeed(for: source).index
        let (manager, filter) = managers[source.identifier] ?? {
            let filter = TripFilter()
            return (RealtimeManager(decoder: filter), filter)
        }()
        managers[source.identifier] = (manager, filter)
        filter.keep { index.trip($0) != nil }
        return try await manager.fetchFeed(from: source, feedType: feedType)
    }
}
