//
//  RealtimeFeeds.swift
//  RailMapAPI
//

import LocomoSwift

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

    init(manager: RealtimeManager = RealtimeManager()) {
        load = { try await manager.fetchFeed(from: $0, feedType: $1) }
    }

    /// Tests replace the download.
    init(load: @escaping Loader) {
        self.load = load
    }

    func fetchFeed(from source: DataSource, feedType: RealtimeFeedType) async throws -> RealtimeFeed {
        let key = Key(source: source.identifier, type: feedType)
        if let download = downloads[key] { return try await download.value }

        let load = load
        let download = Task { try await load(source, feedType) }
        downloads[key] = download
        defer { downloads[key] = nil }
        return try await download.value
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
