//
//  StationRoutes.swift
//  RailMapAPI
//

import LocomoSwift
import Vapor

/// Registers the routes to find a train from a station.
func stationRoutes(_ routes: any RoutesBuilder, feedManager: FeedManager, registry: DataSourceRegistry) {

    // GET /stations?source=national-rail&q=edin&limit=20
    routes.get("stations") { req async throws -> StationsResponse in
        let feed = try await req.staticFeed(feedManager, registry)
        guard let query = req.query[String.self, at: "q"], !Station.searchable(query).isEmpty else {
            throw Abort(.badRequest, reason: "Missing 'q': the start of a station name")
        }
        return StationsResponse(stations: feed.stations(matching: query, limit: try req.limit(default: 20)).map {
            StationDTO(
                id: $0.station.id, name: $0.station.name, lat: $0.station.latitude, lon: $0.station.longitude,
                trainCount: $0.trainCount
            )
        })
    }

    // GET /stations/:stationID/departures?source=national-rail&date=2027-01-13&from=09:00&to=EUSTON&limit=50
    routes.get("stations", ":stationID", "departures") { req async throws -> DeparturesResponse in
        let feed = try await req.staticFeed(feedManager, registry)
        let station = req.parameters.get("stationID") ?? ""
        let destination = req.query[String.self, at: "to"]
        for id in [station, destination].compactMap({ $0 }) where feed.stopsByStation[id] == nil {
            throw Abort(.notFound, reason: "No station '\(id)'")
        }
        guard let day = try req.serviceDate(in: feed) else {
            throw Abort(.badRequest, reason: "Missing 'date', such as 2027-01-13")
        }
        var start = 0
        if let from = req.query[String.self, at: "from"] {
            guard let time = ServiceTime(from + ":00"), time.hour < 24 else {
                throw Abort(.badRequest, reason: "Invalid 'from': write it as 09:00")
            }
            start = time.seconds
        }

        let departures = feed.departures(
            from: station, on: day, after: start, to: destination, limit: try req.limit(default: 50)
        )
        return DeparturesResponse(
            timezone: feed.timeZone.identifier,
            departures: departures.map { DepartureDTO($0, in: feed) }
        )
    }

    // GET /trips/:tripID?source=national-rail
    routes.get("trips", ":tripID") { req async throws -> VehicleJourneys in
        let feed = try await req.staticFeed(feedManager, registry)
        guard let id = req.parameters.get("tripID"), let trip = feed.index.trip(id) else {
            throw Abort(.notFound, reason: "No such trip")
        }
        let helper = VehicleJourneyHelper()
        return helper.createVehicleJourneys(from: [helper.createVehicleJourney(from: trip, in: feed)], agencies: feed.agencies)
    }
}

// MARK: - Query parameters

extension Request {
    /// The schedules of `?source=`.
    fileprivate func staticFeed(_ feedManager: FeedManager, _ registry: DataSourceRegistry) async throws -> StaticFeed {
        let identifier = query[String.self, at: "source"] ?? "sncf-ter"
        guard let source = registry.source(for: identifier), source.hasStaticFeed else {
            let available = registry.allSources.filter(\.hasStaticFeed).map(\.identifier).sorted()
            throw Abort(.badRequest, reason: "No schedules for '\(identifier)'. Available: \(available.joined(separator: ", "))")
        }
        return try await feedManager.getFeed(for: source)
    }

    /// The day of `?date=2027-01-13`, if there is one.
    ///
    /// A day without schedules is an error: an empty list would mean that no
    /// train runs.
    func serviceDate(in feed: StaticFeed) throws -> ServiceDate? {
        guard let text = query[String.self, at: "date"] else { return nil }
        guard let day = ServiceDate(text.replacingOccurrences(of: "-", with: "")) else {
            throw Abort(.badRequest, reason: "Invalid 'date': write it as 2027-01-13")
        }
        if let days = feed.days, !days.contains(day) {
            throw Abort(.notFound, reason: "No schedules on \(day.isoDate). They go from \(days.lowerBound.isoDate) to \(days.upperBound.isoDate)")
        }
        return day
    }

    fileprivate func limit(default value: Int) throws -> Int {
        guard query[String.self, at: "limit"] != nil else { return value }
        guard let limit = query[Int.self, at: "limit"], (1...200).contains(limit) else {
            throw Abort(.badRequest, reason: "Invalid 'limit': from 1 to 200")
        }
        return limit
    }
}

// MARK: - DTOs

struct StationsResponse: Content {
    let stations: [StationDTO]
}

struct StationDTO: Content {
    let id: String
    let name: String
    let lat: Double?
    let lon: Double?
    /// How many trains of the timetable stop there.
    let trainCount: Int

    enum CodingKeys: String, CodingKey {
        case id, name, lat, lon
        case trainCount = "train_count"
    }
}

struct DeparturesResponse: Content {
    /// The time zone of every time below.
    let timezone: String
    let departures: [DepartureDTO]
}

struct DepartureDTO: Content {
    let tripID: String
    /// Where the train leaves, among the stops of the station.
    let stopID: String
    let trainNumber: String?
    let operatorName: String?
    let destination: String?
    /// The stations after this one, in order.
    let nextStations: [String]
    /// The day of the timetable, which can be the day before the departure.
    let serviceDate: String
    let departureTime: String
    /// The scheduled platform, when the feed has it.
    let platform: String?
    /// The arrival at the station of `?to=`.
    let arrivalTime: String?

    init(_ departure: Departure, in feed: StaticFeed) {
        tripID = departure.trip.tripID
        stopID = departure.stopTime.stopID
        trainNumber = feed.number(of: departure.trip)
        operatorName = feed.agency(of: departure.trip)?.name
        destination = departure.nextStops.last.flatMap { feed.index.stop($0.stopID)?.name }
        nextStations = departure.nextStops.compactMap { feed.index.stop($0.stopID)?.name }
        serviceDate = departure.serviceDate.isoDate
        departureTime = VehicleJourneyHelper.clockTime(departure.stopTime.departure ?? departure.stopTime.arrival)
        platform = feed.index.stop(departure.stopTime.stopID)?.platformCode.flatMap { $0.isEmpty ? nil : $0 }
        arrivalTime = departure.arrival.map { VehicleJourneyHelper.clockTime($0.arrival ?? $0.departure) }
    }

    enum CodingKeys: String, CodingKey {
        case tripID = "trip_id"
        case stopID = "stop_id"
        case trainNumber = "train_number"
        case operatorName = "operator"
        case destination
        case nextStations = "next_stations"
        case serviceDate = "service_date"
        case departureTime = "departure_time"
        case platform
        case arrivalTime = "arrival_time"
    }
}
