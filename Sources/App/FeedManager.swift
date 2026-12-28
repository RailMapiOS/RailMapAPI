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
    let stopTimeCount: Int
    /// Finds a trip, a route, a stop, or the stop times of a trip by identifier.
    let index: FeedIndex
    let tripsByHeadsign: [String: [Trip]]
    let tripsByShortName: [String: [Trip]]
    let calendarsByService: [String: ServiceCalendar]
    let calendarDatesByService: [String: [CalendarDate]]
    /// The first and the last day with schedules, if there is any.
    let days: ClosedRange<ServiceDate>?
    /// The stations where trains stop, by name.
    let stations: [Station]
    /// The stops that make up a station: its platforms, or the station itself.
    let stopsByStation: [String: [String]]

    init(_ feed: Feed) {
        agencies = feed.agencies
        issues = feed.issues
        tripCount = feed.trips.count
        stopTimeCount = feed.stopTimes.count
        index = FeedIndex(feed)
        tripsByHeadsign = Dictionary(grouping: feed.trips.lazy.filter { $0.headSign != nil }, by: { $0.headSign! })
        tripsByShortName = Dictionary(grouping: feed.trips.lazy.filter { $0.shortName != nil }, by: { $0.shortName! })
        calendarsByService = Dictionary(feed.serviceCalendars.map { ($0.serviceID, $0) }, uniquingKeysWith: { first, _ in first })
        calendarDatesByService = Dictionary(grouping: feed.calendarDates, by: \.serviceID)
        let added = feed.calendarDates.lazy.filter { $0.exceptionType == .added }.map(\.date)
        let first = [feed.serviceCalendars.lazy.map(\.startDate).min(), added.min()].compactMap { $0 }.min()
        let last = [feed.serviceCalendars.lazy.map(\.endDate).max(), added.max()].compactMap { $0 }.max()
        if let first, let last, first <= last { days = first...last } else { days = nil }
        (stations, stopsByStation) = Station.all(in: feed)
    }
}

/// Thread-safe, shared manager for downloading and caching GTFS feeds.
///
/// - **One feed per URL**: `DataSource`s that point to the same ZIP share it
///   (e.g. SNCF TER / TGV / Intercités).
/// - **One download at a time per URL**, whatever the number of requests.
/// - **No waiting for a refresh**: an expired feed is still served while the
///   next one loads, and stays if the download fails.
/// - **Bounded memory**: beyond `maxStopTimes`, the feeds that were not used for
///   the longest time are dropped, those read from a file first.
///
/// Feeds are kept in memory only. Parsing the ZIP again takes less time than
/// reading a database would.
actor FeedManager {
    typealias Loader = @Sendable (DataSource) async throws -> StaticFeed

    private struct Entry {
        var feed: StaticFeed
        var date: Date
        var lastUse: Date
        /// Set after a failed refresh, not to hammer a provider that is down.
        var nextAttempt = Date.distantPast
    }

    private var entries: [URL: Entry] = [:]
    /// In-flight downloads keyed by URL — concurrent callers await the same Task.
    private var downloads: [URL: Task<StaticFeed, Error>] = [:]

    private let logger: Logger
    private let maxStopTimes: Int
    private let load: Loader
    private let now: @Sendable () -> Date

    /// - Parameters:
    ///   - maxStopTimes: How many stop times to keep in memory, for all feeds.
    ///   - load: Downloads a feed. Tests replace it.
    init(
        logger: Logger, maxStopTimes: Int = 3_000_000, now: @escaping @Sendable () -> Date = { Date() },
        load: @escaping Loader = { StaticFeed(try await Feed(from: $0)) }
    ) {
        self.logger = logger
        self.maxStopTimes = maxStopTimes
        self.now = now
        self.load = load
    }

    /// Returns the feed of a source, from memory if possible.
    func getFeed(for source: DataSource) async throws -> StaticFeed {
        guard let url = source.staticFeedURL else {
            throw Abort(.badRequest, reason: "DataSource '\(source.identifier)' has no static feed configured")
        }
        let now = now()
        guard var entry = entries[url] else {
            return try await download(source, url).value
        }
        entry.lastUse = now
        entries[url] = entry
        let age = now.timeIntervalSince(entry.date)
        guard age >= source.staticRefreshInterval, now >= entry.nextAttempt else {
            return entry.feed
        }

        let refresh = download(source, url)
        // A feed that nobody asked for in a long time may not cover today.
        if age > 2 * source.staticRefreshInterval,
           let feed = try? await refresh.value {
            return feed
        }
        return entry.feed
    }

    /// Whether the feed of a source is in memory.
    func isLoaded(_ source: DataSource) -> Bool {
        source.staticFeedURL.map { entries[$0] != nil } ?? false
    }

    // MARK: - Downloads

    private func download(_ source: DataSource, _ url: URL) -> Task<StaticFeed, Error> {
        if let download = downloads[url] { return download }
        let load = load
        // Detached, so that building the index does not hold up the other requests.
        let parsing = Task.detached { try await load(source) }
        let download = Task {
            let start = Date()
            do {
                let feed = try await parsing.value
                finish(source, url, feed, seconds: Date().timeIntervalSince(start))
                return feed
            } catch {
                downloads[url] = nil
                entries[url]?.nextAttempt = now().addingTimeInterval(600)
                logger.error("Could not load static feed", metadata: [
                    "source": "\(source.identifier)", "error": "\(error)", "kept": "\(entries[url] != nil)",
                ])
                throw error
            }
        }
        downloads[url] = download
        return download
    }

    private func finish(_ source: DataSource, _ url: URL, _ feed: StaticFeed, seconds: TimeInterval) {
        downloads[url] = nil
        entries[url] = Entry(feed: feed, date: now(), lastUse: now())
        logger.notice("Loaded static feed", metadata: [
            "source": "\(source.identifier)",
            "trips": "\(feed.tripCount)",
            "seconds": "\(String(format: "%.1f", seconds))",
            "issues": "\(feed.issues.count)",
        ])
        for issue in feed.issues.prefix(10) {
            logger.warning("\(source.identifier): \(issue)")
        }

        var total = entries.values.reduce(0) { $0 + $1.feed.stopTimeCount }
        // Files first: they are read again in a second, when a download can take a minute.
        let oldest = entries.sorted {
            $0.key.isFileURL == $1.key.isFileURL ? $0.value.lastUse < $1.value.lastUse : $0.key.isFileURL
        }
        for (old, entry) in oldest where total > maxStopTimes && old != url {
            entries[old] = nil
            total -= entry.feed.stopTimeCount
            logger.notice("Dropped static feed to free memory", metadata: ["url": "\(old)"])
        }
    }
}
