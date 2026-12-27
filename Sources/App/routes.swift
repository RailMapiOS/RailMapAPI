import Vapor
import Foundation
import LocomoSwift

func routes(_ app: Application, feedManager: FeedManager, realtimeFeeds: RealtimeFeeds, registry: DataSourceRegistry) throws {
    // Public health-check — kept open so liveness probes don't need a token.
    app.get("hello") { req async -> String in
        return "Hello, world!"
    }

    // Everything else sits behind the API token middleware.
    let api = app.grouped(APIKeyMiddleware())

    // Register GTFS Realtime routes
    realtimeRoutes(api, feedManager: feedManager, realtimeFeeds: realtimeFeeds, registry: registry)

    let VJH = VehicleJourneyHelper()

    stationRoutes(api, feedManager: feedManager, registry: registry)

    // GET /stop/:headsign?source=sncf-ter&date=2027-01-13  (date optional)
    //
    // Finds a train by its number, wherever the feed keeps it: SNCF writes it in
    // trip_headsign, National Rail and Renfe in trip_short_name.
    api.get("stop", ":headsign") { req async throws -> VehicleJourneys in
        guard let headsign = req.parameters.get("headsign") else {
            throw Abort(.badRequest, reason: "Missing headsign parameter")
        }

        // Resolve DataSource from ?source= query param
        let sourceParam = req.query[String.self, at: "source"] ?? "sncf-ter"
        guard let source = registry.source(for: sourceParam) else {
            let available = registry.allSources
                .filter { $0.hasStaticFeed }
                .map(\.identifier)
                .sorted()
            throw Abort(.badRequest, reason: "Unknown source '\(sourceParam)'. Available: \(available.joined(separator: ", "))")
        }

        guard source.hasStaticFeed else {
            throw Abort(.badRequest, reason: "Source '\(sourceParam)' has no static feed configured")
        }

        // Load feed from shared FeedManager (URL-deduplicated, coalesced)
        let feed = try await feedManager.getFeed(for: source)

        let day = try req.serviceDate(in: feed)
        let trips = feed.trips(numbered: headsign, on: day)
        if trips.isEmpty {
            throw Abort(.notFound, reason: "No trips found for headsign '\(headsign)'")
        }

        return VJH.createVehicleJourneys(
            from: trips.map { VJH.createVehicleJourney(from: $0, in: feed) },
            agencies: feed.agencies
        )
    }

    // GET /train/:trainNumber?source=sncf-ter  (source optional)
    //
    // Resolves the service type of a train from its number (trip_short_name in GTFS).
    // Returns route type, agency info, headsign, and the source it was found in.
    // Without a source, searches the feeds in memory: loading them all for one
    // request would take minutes, and more memory than the server has.
    api.get("train", ":trainNumber") { req async throws -> TrainInfoResponse in
        guard let trainNumber = req.parameters.get("trainNumber") else {
            throw Abort(.badRequest, reason: "Missing trainNumber parameter")
        }

        let sourceParam: String? = req.query[String.self, at: "source"]

        // Determine which sources to search
        let sourcesToSearch: [DataSource]
        if let sourceParam {
            guard let source = registry.source(for: sourceParam) else {
                let available = registry.allSources
                    .filter { $0.hasStaticFeed }
                    .map(\.identifier)
                    .sorted()
                throw Abort(.badRequest, reason: "Unknown source '\(sourceParam)'. Available: \(available.joined(separator: ", "))")
            }
            sourcesToSearch = [source]
        } else {
            var loaded: [DataSource] = []
            for source in registry.allSources.sorted(by: { $0.identifier < $1.identifier }) where await feedManager.isLoaded(source) {
                loaded.append(source)
            }
            sourcesToSearch = loaded.isEmpty ? registry.source(for: "sncf-ter").map { [$0] } ?? [] : loaded
        }

        // Search each source for matching trips
        var results: [TrainInfo] = []

        for source in sourcesToSearch {
            let feed: StaticFeed
            do {
                feed = try await feedManager.getFeed(for: source)
            } catch {
                // Skip sources that fail to load (e.g. network issues)
                continue
            }

            // Find trips matching the train number (trip_short_name)
            let matchingTrips = feed.tripsByShortName[trainNumber] ?? []
            if matchingTrips.isEmpty { continue }

            // Deduplicate by routeID (many trips share the same route)
            var seenRouteIDs: Set<String> = []

            for trip in matchingTrips {
                guard seenRouteIDs.insert(trip.routeID).inserted else { continue }

                let route = feed.index.route(trip.routeID)
                let agency = route?.agencyID.flatMap { id in feed.agencies.first { $0.agencyID == id } }
                    ?? feed.agencies.first

                results.append(TrainInfo(
                    trainNumber: trainNumber,
                    source: source.identifier,
                    sourceDisplayName: source.displayName,
                    tripID: trip.tripID,
                    routeID: trip.routeID,
                    routeShortName: route?.shortName,
                    routeLongName: route?.name,
                    routeType: route?.type.rawValue ?? 2,
                    routeTypeDescription: route?.type.description ?? "Rail",
                    agencyID: agency?.agencyID,
                    agencyName: agency?.name ?? "Unknown",
                    headsign: trip.headSign,
                    direction: trip.direction.map { String($0.rawValue) }
                ))
            }
        }

        if results.isEmpty {
            throw Abort(.notFound, reason: "No train found with number '\(trainNumber)'")
        }

        return TrainInfoResponse(
            trainNumber: trainNumber,
            results: results
        )
    }

    // GET /train/:trainNumber/shape?source=sncf-ter
    //
    // Returns the geographic shape (polyline) for a train trip.
    // Priority: GTFS shapes.txt → signal.eu.org OSRM → Overpass API → stop-to-stop lines.
    api.get("train", ":trainNumber", "shape") { req async throws -> TrainShapeResponse in
        guard let trainNumber = req.parameters.get("trainNumber") else {
            throw Abort(.badRequest, reason: "Missing trainNumber parameter")
        }

        let sourceParam = req.query[String.self, at: "source"] ?? "sncf-ter"
        guard let source = registry.source(for: sourceParam) else {
            let available = registry.allSources
                .filter { $0.hasStaticFeed }
                .map(\.identifier)
                .sorted()
            throw Abort(.badRequest, reason: "Unknown source '\(sourceParam)'. Available: \(available.joined(separator: ", "))")
        }

        let feed = try await feedManager.getFeed(for: source)

        // Resolve the trip. Prefer the exact `?tripID=` the client saved: SNCF
        // publishes many same-number variants (different days / stop sets /
        // endpoints), so matching by number alone can return the wrong service
        // (e.g. one that runs past the user's destination, or skips a stop the
        // user's does serve). Fall back to matching by train number — SNCF
        // encodes it in `trip_headsign` (NOT `trip_short_name`), which is how
        // the working `/stop/:headsign` search matches; some feeds use
        // `trip_short_name`, so match either for cross-operator safety. Where
        // trains share numbers, only the exact trip will do.
        let tripIDParam = req.query[String.self, at: "tripID"]
        let matchedTrip = tripIDParam
            .flatMap { feed.index.trip($0) }
            ?? (source.hasUniqueTrainNumbers ? feed.trips(numbered: trainNumber).first : nil)
        guard let trip = matchedTrip else {
            throw Abort(.notFound, reason: "No trip found with train number '\(trainNumber)' in source '\(sourceParam)'")
        }

        // 1. Try GTFS shapes.txt
        if let shapeID = trip.shapeID {
            let coordinates = feed.index.points(forShape: shapeID).map { [$0.longitude, $0.latitude] }
            if !coordinates.isEmpty {
                return TrainShapeResponse(
                    trainNumber: trainNumber,
                    source: sourceParam,
                    shapeSource: "gtfs",
                    geojson: GeoJSONGeometry(type: "LineString", coordinates: coordinates)
                )
            }
        }

        // Build ordered stop coordinates for this trip
        let stopCoordinates: [ShapeFallbackProvider.Coordinate] = feed.index.stopTimes(forTrip: trip.tripID).compactMap { st in
            guard let stop = feed.index.stop(st.stopID),
                  let lat = stop.latitude,
                  let lon = stop.longitude else { return nil }
            return ShapeFallbackProvider.Coordinate(latitude: lat, longitude: lon)
        }

        guard stopCoordinates.count >= 2 else {
            throw Abort(.notFound, reason: "Not enough stop coordinates to build a shape for train '\(trainNumber)'")
        }

        // 2. Try signal.eu.org OSRM (European rail router)
        if let osrmShape = await ShapeFallbackProvider.fromSignalOSRM(stops: stopCoordinates, client: req.client) {
            return TrainShapeResponse(
                trainNumber: trainNumber,
                source: sourceParam,
                shapeSource: "signal-osrm",
                geojson: osrmShape
            )
        }

        // 3. Try Overpass API (OpenStreetMap railway data)
        if let overpassShape = await ShapeFallbackProvider.fromOverpass(stops: stopCoordinates, client: req.client) {
            return TrainShapeResponse(
                trainNumber: trainNumber,
                source: sourceParam,
                shapeSource: "overpass",
                geojson: overpassShape
            )
        }

        // 4. Fallback: straight lines between stops
        return TrainShapeResponse(
            trainNumber: trainNumber,
            source: sourceParam,
            shapeSource: "stops-only",
            geojson: ShapeFallbackProvider.fromStops(stopCoordinates)
        )
    }

    // GET /sources — List all available data sources
    api.get("sources") { req async throws -> AllSourcesResponse in
        let sources = registry.allSources.map { source in
            DataSourceInfo(
                identifier: source.identifier,
                displayName: source.displayName,
                hasStaticFeed: source.hasStaticFeed,
                staticRefreshInterval: source.staticRefreshInterval,
                availableRealtimeFeeds: source.availableRealtimeFeedTypes.map(\.description).sorted(),
                realtimeCacheTTL: source.realtimeCacheTTL
            )
        }.sorted { $0.identifier < $1.identifier }

        return AllSourcesResponse(sources: sources)
    }

}

// MARK: - DTOs

struct AllSourcesResponse: Content {
    let sources: [DataSourceInfo]
}

struct DataSourceInfo: Content {
    let identifier: String
    let displayName: String
    let hasStaticFeed: Bool
    let staticRefreshInterval: TimeInterval
    let availableRealtimeFeeds: [String]
    let realtimeCacheTTL: TimeInterval
}

// MARK: - Train Info DTOs

struct TrainInfoResponse: Content {
    let trainNumber: String
    let results: [TrainInfo]
}

struct TrainInfo: Content {
    /// The train number queried (trip_short_name)
    let trainNumber: String
    /// DataSource identifier where this train was found
    let source: String
    /// Human-readable source name
    let sourceDisplayName: String
    /// GTFS trip ID (one representative trip)
    let tripID: String
    /// GTFS route ID
    let routeID: String
    /// Route short name (e.g. "TER", "TGV", "IC")
    let routeShortName: String?
    /// Route long name
    let routeLongName: String?
    /// GTFS route_type as raw integer
    let routeType: UInt
    /// Human-readable route type description
    let routeTypeDescription: String
    /// Agency ID
    let agencyID: String?
    /// Agency name (e.g. "SNCF", "SBB CFF FFS")
    let agencyName: String
    /// Trip headsign (destination)
    let headsign: String?
    /// Direction ID
    let direction: String?

    enum CodingKeys: String, CodingKey {
        case trainNumber = "train_number"
        case source
        case sourceDisplayName = "source_display_name"
        case tripID = "trip_id"
        case routeID = "route_id"
        case routeShortName = "route_short_name"
        case routeLongName = "route_long_name"
        case routeType = "route_type"
        case routeTypeDescription = "route_type_description"
        case agencyID = "agency_id"
        case agencyName = "agency_name"
        case headsign
        case direction
    }
}

// MARK: - Train Shape DTOs

struct TrainShapeResponse: Content {
    /// The train number queried
    let trainNumber: String
    /// DataSource identifier
    let source: String
    /// Where the shape data came from: "gtfs", "signal-osrm", "overpass", or "stops-only"
    let shapeSource: String
    /// GeoJSON geometry for the train route
    let geojson: GeoJSONGeometry

    enum CodingKeys: String, CodingKey {
        case trainNumber = "train_number"
        case source
        case shapeSource = "shape_source"
        case geojson
    }
}

struct GeoJSONGeometry: Content {
    /// GeoJSON geometry type ("LineString")
    let type: String
    /// Array of [longitude, latitude] coordinate pairs
    let coordinates: [[Double]]
}
