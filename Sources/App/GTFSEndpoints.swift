//
//  GTFSEndpoints.swift
//  RailMapAPI
//
//  Created by Jérémie Patot on 04/10/2024.
//

import Vapor
import LocomoSwift

// MARK: - DataSource Registry

/// Centralized registry of all configured data sources.
/// Each entry is a complete `DataSource` (GTFS static + GTFS RT).
struct DataSourceRegistry {

    /// All registered sources, indexed by identifier.
    private(set) var sources: [String: DataSource]

    /// Looks up a source by its identifier.
    func source(for identifier: String) -> DataSource? {
        sources[identifier]
    }

    /// All available sources.
    var allSources: [DataSource] {
        Array(sources.values)
    }

    init(sources: [DataSource]) {
        self.sources = Dictionary(uniqueKeysWithValues: sources.map { ($0.identifier, $0) })
    }
}

// MARK: - RailMapAPI-specific DataSource presets

extension DataSource {

    /// Trains of Germany, from every operator
    ///
    /// The schedules are those of DELFI, read from a file made by
    /// `Scripts/update-feeds.sh`: with the buses, they have 65 million stop times.
    /// gtfs.de has smaller files, but without the numbers of the trains.
    ///
    /// The realtime feed is the one of MOTIS, which uses the trips of DELFI.
    static func db(file: URL) -> DataSource {
        DataSource(
            identifier: "db",
            displayName: "Deutsche Bahn",
            staticFeedURL: file,
            staticRefreshInterval: 86_400, // 24h
            realtimeFeeds: [.tripUpdates: URL(string: "https://germany.motis-project.org/gtfsrt")!],
            realtimeCacheTTL: 120 // 17 MB each time
        )
    }

    /// Trains of Switzerland, from every operator
    ///
    /// Read from a file made by `Scripts/update-feeds.sh`: with the buses, the
    /// schedules have 20 million stop times. Delays need a key.
    static func sbb(file: URL, key: String?) -> DataSource {
        DataSource(
            identifier: "sbb",
            displayName: "SBB/CFF/FFS",
            authentication: key.map { .header(name: "Authorization", value: "Bearer \($0)") } ?? APIAuthentication.none,
            staticFeedURL: file,
            staticRefreshInterval: 86_400, // 24h
            realtimeFeeds: key == nil ? [:] : DataSource.sbb.realtimeFeeds,
            realtimeCacheTTL: 60 // The provider allows two requests per minute
        )
    }

    /// NMBS/SNCB — Belgian Railways
    static func sncb(partnerKey: String) -> DataSource {
        DataSource(
            identifier: "sncb",
            displayName: "NMBS/SNCB",
            authentication: .header(name: "bmc-partner-key", value: partnerKey),
            staticFeedURL: URL(string: "https://api-management-opendata-production.azure-api.net/api/gtfs/feed/nmbssncb/static/"),
            staticRefreshInterval: 86_400, // 24h
            realtimeFeeds: [
                .serviceAlerts: URL(string: "https://api-management-opendata-production.azure-api.net/api/gtfs/feed/nmbssncb/rt/alert/protobuf")!,
                .tripUpdates: URL(string: "https://api-management-opendata-production.azure-api.net/api/gtfs/feed/nmbssncb/rt/trip-update/protobuf")!
            ],
            realtimeCacheTTL: 120
        )
    }

    /// National Rail — Great Britain
    ///
    /// Read from a file made by `Scripts/update-feeds.sh`: the complete
    /// schedules have 4 million stop times and take 1 GB.
    static func nationalRail(file: URL) -> DataSource {
        DataSource(
            identifier: "national-rail",
            displayName: "National Rail",
            staticFeedURL: file,
            staticRefreshInterval: 86_400 // 24h
        )
    }

    /// Whether a number means one train a day. In Great Britain, up to 20
    /// trains share the same one. In Germany and in Switzerland, operators have
    /// their own numbers.
    var hasUniqueTrainNumbers: Bool { !["national-rail", "db", "sbb"].contains(identifier) }

    /// Whether the realtime feed also holds the buses of the country.
    var hasNationalRealtime: Bool { ["db", "sbb"].contains(identifier) }
}

// MARK: - Configured Registry

extension DataSourceRegistry {

    /// How many stop times the server keeps in memory.
    ///
    /// The networks that are downloaded have 3 million together. Those read from
    /// a file have up to 1.5 million each: with the same limit, they would be
    /// dropped and read again at each request.
    var maxStopTimes: Int { allSources.contains { $0.staticFeedURL?.isFileURL == true } ? 5_000_000 : 3_000_000 }

    /// The sources of this server. Those that need a key are left out when their
    /// environment variable is not set.
    static func configured(logger: Logger) -> DataSourceRegistry {
        var sources: [DataSource] = [
            // France
            .sncfTER,
            .sncfTGV,
            .sncfIntercites,
            .trenitaliaFrance,
            .tamMontpellier,
            // Europe
            .renfe,
            .renfeCercanias,
        ]
        if let key = Environment.get("SNCB_PARTNER_KEY"), !key.isEmpty {
            sources.append(.sncb(partnerKey: key))
        } else {
            logger.warning("SNCB_PARTNER_KEY is not set: the source 'sncb' is not available")
        }
        func value(_ name: String) -> String? { Environment.get(name).flatMap { $0.isEmpty ? nil : $0 } }
        if let path = value("NATIONAL_RAIL_FEED") {
            sources.append(.nationalRail(file: URL(fileURLWithPath: path)))
        }
        if let path = value("DB_FEED") {
            sources.append(.db(file: URL(fileURLWithPath: path)))
        }
        if let path = value("SBB_FEED") {
            sources.append(.sbb(file: URL(fileURLWithPath: path), key: value("SBB_KEY")))
        }
        return DataSourceRegistry(sources: sources)
    }
}
