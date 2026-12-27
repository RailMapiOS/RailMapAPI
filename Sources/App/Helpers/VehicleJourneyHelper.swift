//
//  VehicleJourneyHelper.swift
//  RailMapAPI
//
//  Created by Jérémie Patot on 11/10/2024.
//

import Foundation
import LocomoSwift

struct VehicleJourneyHelper: Sendable {

    /// Creates the journey of a trip: its stops, and the days it runs.
    func createVehicleJourney(from trip: Trip, in feed: StaticFeed) -> VehicleJourney {
        let calendarDates = feed.calendarDatesByService[trip.serviceID] ?? []
        let timeZone = feed.timeZone
        let name = trip.headSign ?? ""

        return VehicleJourney(
            id: trip.tripID,
            name: name,
            journeyPattern: JourneyPattern(id: trip.tripID, name: name),
            stopTimes: feed.index.stopTimes(forTrip: trip.tripID).map {
                createVehicleStopTime(from: $0, trip: trip, index: feed.index, timeZone: timeZone)
            },
            codes: [Code(type: .source, value: "GTFS")],
            validityPattern: constructValidityPattern(from: calendarDates),
            calendars: VehicleCalendarHelper.createVehicleCalendars(
                from: feed.calendarsByService[trip.serviceID], exceptions: calendarDates
            ),
            trip: JourneyPattern(id: trip.tripID, name: name),
            disruptions: [],
            headsign: name,
            trainNumber: feed.number(of: trip),
            operatorName: feed.agency(of: trip)?.name,
            timezone: timeZone.identifier
        )
    }

    private func createVehicleStopTime(
        from stopTime: StopTime, trip: Trip, index: FeedIndex, timeZone: TimeZone
    ) -> VehicleStopTime {
        let stop = index.stop(stopTime.stopID)
        let name = stop?.name ?? "Unknown"
        // Stops without a time are passed between two others: use the one there is.
        let arrival = stopTime.arrival ?? stopTime.departure
        let departure = stopTime.departure ?? stopTime.arrival
        // These times have no date, so there is no telling whether summer time applies.
        let offset = timeZone.secondsFromGMT(for: Self.winterDay)

        return VehicleStopTime(
            arrivalTime: Self.clockTime(arrival),
            utcArrivalTime: Self.clockTime(arrival, offset: -offset),
            departureTime: Self.clockTime(departure),
            utcDepartureTime: Self.clockTime(departure, offset: -offset),
            headsign: stopTime.stopHeadingSign ?? trip.headSign ?? "",
            stopPoint: StopPoint(
                id: stopTime.stopID,
                name: name,
                codes: [Code(type: .gtfsStopCode, value: stopTime.stopID)],
                label: name,
                coord: Coord(
                    lon: stop?.longitude.map(Self.coordinate) ?? "0.0",
                    lat: stop?.latitude.map(Self.coordinate) ?? "0.0"
                ),
                links: [],
                equipments: []
            ),
            // GTFS: no value means that passengers can board and leave as usual.
            pickupAllowed: (stopTime.pickupType ?? .regular) == .regular,
            dropOffAllowed: (stopTime.dropOffType ?? .regular) == .regular,
            skippedStop: false
        )
    }

    /// Writes a coordinate with a decimal point, whatever the language of the server.
    private static func coordinate(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")))
    }

    /// 2000-01-01
    private static let winterDay = Date(timeIntervalSince1970: 946_684_800)

    /// The time shown by a clock, as `HH:mm:ss`: `25:30:00` is `01:30:00`.
    /// Empty when the feed gives no time.
    static func clockTime(_ time: ServiceTime?, offset: Int = 0) -> String {
        guard let time else { return "" }
        let day = 86_400
        let seconds = ((time.seconds + offset) % day + day) % day
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    private func constructValidityPattern(from calendarDates: [CalendarDate]) -> ValidityPattern {
        ValidityPattern(
            beginningDate: calendarDates.map { "\($0.date.isoDate)T00:00:00Z" }.joined(separator: ", "),
            days: "Custom Dates"
        )
    }
}

extension VehicleJourneyHelper {
    func createVehicleJourneys(from vehicleJourneys: [VehicleJourney], agencies: Agencies) -> VehicleJourneys {
        return VehicleJourneys(
            pagination: Pagination(
                totalResult: vehicleJourneys.count,
                startPage: 1,
                itemsPerPage: vehicleJourneys.count,
                itemsOnPage: vehicleJourneys.count
            ),
            feedPublishers: agencies.map { agency in
                FeedPublisher(
                    id: agency.agencyID ?? "unknown",
                    name: agency.name,
                    url: agency.url.path(),
                    license: "OpenData License"
                )
            },
            disruptions: [],
            context: Context(
                currentDatetime: Date().description,
                timezone: TimeZone.current.identifier
            ),
            vehicleJourneys: vehicleJourneys,
            links: [
                Link(
                    href: "api/v1/vehicle_journeys",
                    templated: false,
                    rel: "self",
                    type: "application/json"
                )
            ]
        )
    }
}
