//
//  FeedManager.swift
//  RailMapAPI
//
//  Created by Jérémie Patot on 11/10/2024.
//

import Vapor
import LocomoSwift

/// What the routes need from a static feed.
///
/// The `Feed` itself is not kept: the index holds its own copy of the stop times.
struct StaticFeed: Sendable {
    let agencies: Agencies
    let issues: [FeedIssue]
    let tripCount: Int
    /// Finds a trip, a route, a stop, or the stop times of a trip by identifier.
    let index: FeedIndex
    let tripsByHeadsign: [String: [Trip]]
    let tripsByShortName: [String: [Trip]]
    let calendarDatesByService: [String: [CalendarDate]]

    init(_ feed: Feed) {
        agencies = feed.agencies
        issues = feed.issues
        tripCount = feed.trips.count
        index = FeedIndex(feed)
        tripsByHeadsign = Dictionary(grouping: feed.trips.lazy.filter { $0.headSign != nil }, by: { $0.headSign! })
        tripsByShortName = Dictionary(grouping: feed.trips.lazy.filter { $0.shortName != nil }, by: { $0.shortName! })
        calendarDatesByService = Dictionary(grouping: feed.calendarDates, by: \.serviceID)
    }
}

/// Thread-safe, shared manager for downloading and caching GTFS feeds.
///
/// Key optimizations:
/// - **URL-level deduplication**: Multiple `DataSource`s pointing to the same ZIP share
///   a single cache entry (e.g. SNCF TER / TGV / Intercités).
/// - **Download coalescing**: Concurrent requests for the same URL `await` a single
///   in-flight `Task` instead of triggering parallel downloads.
///
/// Feeds are kept in memory only. Parsing the ZIP again takes less time than
/// reading a database would.
actor FeedManager {

    // MARK: - Cache (keyed by URL, not by identifier)

    private var urlCache: [URL: (feed: StaticFeed, lastUpdate: Date)] = [:]

    /// In-flight downloads keyed by URL — concurrent callers await the same Task.
    private var inFlightDownloads: [URL: Task<StaticFeed, Error>] = [:]

    private let logger: Logger

    init(logger: Logger) {
        self.logger = logger
    }

    /// Returns the feed of a source, from memory if it is still fresh.
    /// Otherwise downloads it, once for all the requests that wait for it.
    func getFeed(for source: DataSource) async throws -> StaticFeed {
        guard let url = source.staticFeedURL else {
            throw Abort(.badRequest, reason: "DataSource '\(source.identifier)' has no static feed configured")
        }
        if let cached = urlCache[url], !source.staticFeedNeedsRefresh(since: cached.lastUpdate) {
            return cached.feed
        }
        if let download = inFlightDownloads[url] {
            return try await download.value
        }

        let download = Task {
            StaticFeed(try await Feed(from: source))
        }
        inFlightDownloads[url] = download
        defer { inFlightDownloads[url] = nil }

        let start = Date()
        let feed = try await download.value
        urlCache[url] = (feed, Date())

        logger.notice("Loaded static feed", metadata: [
            "source": "\(source.identifier)",
            "trips": "\(feed.tripCount)",
            "seconds": "\(String(format: "%.1f", Date().timeIntervalSince(start)))",
            "issues": "\(feed.issues.count)",
        ])
        for issue in feed.issues.prefix(10) {
            logger.warning("\(source.identifier): \(issue)")
        }
        return feed
    }
}
