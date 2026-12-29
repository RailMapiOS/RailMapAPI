//
//  Stations.swift
//  RailMapAPI
//

import Foundation
import LocomoSwift

/// A place where trains stop, with all its platforms.
struct Station: Sendable {
    let id: String
    let name: String
    let latitude: Double?
    let longitude: Double?
    /// The name without accents or capitals, to compare with what is typed.
    let searchName: String

    /// The stations of a feed where at least one trip stops, sorted by name.
    ///
    /// Platforms are grouped under their parent station. In Great Britain, the
    /// parts of a station have no parent, but the same name and position:
    /// Clapham Junction has four.
    ///
    /// - Returns: The stations, and the stops of each. These are found by the
    ///   identifier of the station, or of any of its stops.
    static func all(in feed: Feed) -> (stations: [Station], stops: [String: [String]]) {
        let stops = Dictionary(feed.stops.map { ($0.stopID, $0) }, uniquingKeysWith: { first, _ in first })
        var used = Set<String>()
        var last: String?
        for stopTime in feed.stopTimes where stopTime.stopID != last {
            used.insert(stopTime.stopID)
            last = stopTime.stopID
        }

        var groups: [Place: (station: Stop, stops: [String], parents: Set<String>)] = [:]
        // In order, so that a station keeps the same identifier.
        for id in used.sorted() {
            guard let stop = stops[id] else { continue }
            let station = stop.parentStationID.flatMap { stops[$0] } ?? stop
            groups[Place(station), default: (station, [], [])].stops.append(id)
            groups[Place(station)]?.parents.insert(station.stopID)
        }

        var stations: [Station] = []
        var stopsByStation: [String: [String]] = [:]
        for (station, ids, parents) in groups.values {
            for id in parents.union(ids) { stopsByStation[id] = ids }
            guard let name = station.name else { continue }
            stations.append(Station(
                id: station.stopID, name: name, latitude: station.latitude, longitude: station.longitude,
                searchName: searchable(name)
            ))
        }
        return (stations.sorted { ($0.searchName, $0.id) < ($1.searchName, $1.id) }, stopsByStation)
    }

    /// What makes two stops the same station.
    private struct Place: Hashable {
        let name: String
        let latitude: Double?
        let longitude: Double?
        /// Set when the position is unknown: the name is not enough.
        let id: String?

        init(_ stop: Stop) {
            name = stop.name ?? ""
            latitude = stop.latitude
            longitude = stop.longitude
            id = name.isEmpty || latitude == nil || longitude == nil ? stop.stopID : nil
        }
    }

    /// `Saint-Étienne` and `saint etienne` are the same, and so are
    /// `King's Cross` and `KINGS CROSS`.
    static func searchable(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "['’]s\\b", with: "s", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }
            .joined(separator: " ")
    }
}

/// A train that leaves a station.
struct Departure: Sendable {
    let trip: Trip
    /// The day of the timetable: the day before for a train past midnight.
    let serviceDate: ServiceDate
    let stopTime: StopTime
    /// The stops after this one, in order. The train ends at the last.
    let nextStops: [StopTime]
    /// The stop at the station asked for, if any.
    let arrival: StopTime?
}

extension StaticFeed {
    /// The time zone of stop times. All the agencies of a feed share it.
    var timeZone: TimeZone { agencies.first?.timeZone ?? TimeZone(secondsFromGMT: 0)! }

    func agency(of trip: Trip) -> Agency? {
        guard let id = index.route(trip.routeID)?.agencyID else { return agencies.count == 1 ? agencies.first : nil }
        return agencies.first { $0.agencyID == id }
    }

    /// The number of the train. Without one of its own, a headsign made of
    /// digits is a number too.
    func number(of trip: Trip) -> String? {
        if let number = trip.shortName, !number.isEmpty { return number }
        guard let headsign = trip.headSign, !headsign.isEmpty, headsign.allSatisfy(\.isNumber) else { return nil }
        return headsign
    }

    /// The trips with a number, on a day or on any day. `1a23` is `1A23`.
    func trips(numbered number: String, on day: ServiceDate? = nil) -> [Trip] {
        let names = [number, number.uppercased()]
        let trips = names.lazy.compactMap { tripsByHeadsign[$0] ?? tripsByShortName[$0] }.first ?? []
        guard let day else { return trips }
        return trips.filter { runs($0.serviceID, on: day) }
    }

    func runs(_ serviceID: String, on day: ServiceDate) -> Bool {
        if let exception = calendarDatesByService[serviceID]?.last(where: { $0.date == day }) {
            return exception.exceptionType == .added
        }
        return calendarsByService[serviceID]?.isActive(on: day) ?? false
    }

    /// The stations with a word that starts with what is typed, and how many
    /// trains of the timetable stop there. The busiest come first: `berlin`
    /// finds 160 stations, and few people look for the first of the alphabet.
    func stations(matching query: String, limit: Int) -> [(station: Station, trainCount: Int)] {
        let query = Station.searchable(query)
        guard !query.isEmpty else { return [] }
        let found = stations.filter { $0.searchName.hasPrefix(query) || $0.searchName.contains(" " + query) }
            .map { station in
                (station: station, trainCount: (stopsByStation[station.id] ?? []).reduce(0) { $0 + index.stopTimes(atStop: $1).count })
            }
        // Stations are sorted by name: keep that order between equals.
        return Array(found.enumerated().sorted { ($1.element.trainCount, $0.offset) < ($0.element.trainCount, $1.offset) }
            .map(\.element).prefix(limit))
    }

    /// The trains that passengers can board at a station, in order.
    ///
    /// Only the stop times of that station are read, not those of the network.
    /// - Parameters:
    ///   - day: The day shown by a calendar. Trains past midnight come from the
    ///     timetable of the day before.
    ///   - start: Seconds after midnight.
    ///   - destination: Keeps the trains that stop there later.
    func departures(
        from station: String, on day: ServiceDate, after start: Int = 0, to destination: String? = nil, limit: Int
    ) -> [Departure] {
        let midnight = 86_400
        let days = [(date: day, offset: 0), (date: day.advanced(by: -1), offset: midnight)]
        var active = [[String: Bool]](repeating: [:], count: days.count)
        var candidates: [(clock: Int, day: Int, stopTime: StopTime)] = []

        for stop in stopsByStation[station] ?? [] {
            for stopTime in index.stopTimes(atStop: stop) {
                guard let time = stopTime.departure ?? stopTime.arrival, stopTime.pickupType != .notAvailable else { continue }
                for (number, day) in days.enumerated() {
                    let clock = time.seconds - day.offset
                    guard clock >= start, clock < midnight, let service = index.trip(stopTime.tripID)?.serviceID else { continue }
                    let runs = active[number][service] ?? self.runs(service, on: day.date)
                    active[number][service] = runs
                    if runs { candidates.append((clock, number, stopTime)) }
                }
            }
        }
        candidates.sort { ($0.clock, $0.stopTime.tripID) < ($1.clock, $1.stopTime.tripID) }

        let own = Set(stopsByStation[station] ?? [])
        let destinations = destination.map { Set(stopsByStation[$0] ?? []) }
        var departures: [Departure] = []
        for candidate in candidates {
            guard departures.count < limit else { break }
            let stopTime = candidate.stopTime
            let next = index.stopTimes(forTrip: stopTime.tripID).filter { $0.stopSequenceNumber > stopTime.stopSequenceNumber }
            // Nobody boards a train where it ends. Some trains call at two parts
            // of the same station in a row, as in Aberdare: only the last counts.
            guard let trip = index.trip(stopTime.tripID),
                  let following = next.first, !own.contains(following.stopID) else { continue }
            var arrival: StopTime?
            if let destinations {
                arrival = next.first { destinations.contains($0.stopID) && $0.dropOffType != .notAvailable }
                guard arrival != nil else { continue }
            }
            departures.append(Departure(
                trip: trip, serviceDate: days[candidate.day].date, stopTime: stopTime, nextStops: next, arrival: arrival
            ))
        }
        return departures
    }
}
