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

    /// Deutsche Bahn — German Railways
    ///
    /// Realtime only. The schedules of gtfs.de give neither the number nor the
    /// destination of trains, so no train could be found in them, and they take
    /// 1.5 GB: loading them would bring down the server.
    static let db = DataSource(
        identifier: "db",
        displayName: "Deutsche Bahn",
        realtimeFeeds: [.tripUpdates: URL(string: "https://realtime.gtfs.de/realtime-free.pb")!],
        realtimeCacheTTL: 10
    )
    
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

}

// MARK: - Configured Registry

extension DataSourceRegistry {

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
        // Too large for a server with 1 GB of memory: the Swiss schedules have
        // 20 million stop times, and the German realtime feed has 50,000 trips.
        if Environment.get("ENABLE_LARGE_SOURCES") == "true" {
            sources += [.sbb, .db]
        }
        return DataSourceRegistry(sources: sources)
    }
}
