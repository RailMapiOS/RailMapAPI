@testable import App
import LocomoSwift
import XCTVapor

final class AppTests: XCTestCase {
    private var app: Application!
    private var folder: URL!

    override func setUp() async throws {
        setenv("API_AUTH_TOKENS", "test", 1)
        app = try await Application.make(.testing)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Self.writeFeed(to: folder)
        let source = DataSource(identifier: "test", displayName: "Test", staticFeedURL: folder, staticRefreshInterval: 3600)
        let feedManager = FeedManager(logger: app.logger)
        try routes(
            app, feedManager: feedManager, realtimeFeeds: RealtimeFeeds(feedManager: feedManager),
            registry: DataSourceRegistry(sources: [source])
        )
    }

    override func tearDown() async throws {
        try await app.asyncShutdown()
        app = nil
        try FileManager.default.removeItem(at: folder)
    }

    private static func writeFeed(to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = [
            "agency": "agency_id,agency_name,agency_url,agency_timezone\nA,Rail,https://rail.fr/fr,Europe/Paris",
            "routes": "route_id,agency_id,route_short_name,route_long_name,route_type\nR,A,TER,Rennes - Brest,2",
            "stops": "stop_id,stop_name,stop_lat,stop_lon\nS1,Rennes,48.1035,-1.6723\nS2,Brest,48.388,-4.48",
            "trips": "route_id,service_id,trip_id,trip_headsign,trip_short_name,direction_id,shape_id\nR,D,T1,8601,8601,1,P\nR,D,T2,8699,8699,0,\nR,W,T3,8700,8700,0,\nR,W,T4,8072,,0,",
            "calendar": "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\nW,1,1,1,1,1,0,0,20270101,20270331",
            "stop_times": """
            trip_id,arrival_time,departure_time,stop_id,stop_sequence,pickup_type,drop_off_type
            T1,08:00:00,08:05:00,S1,1,0,1
            T1,10:00:00,10:00:00,S2,2,1,0
            T2,23:30:00,23:30:00,S1,1,0,1
            T2,25:30:00,25:30:00,S2,2,1,0
            """,
            "calendar_dates": "service_id,date,exception_type\nD,20270202,1\nD,20270131,1\nD,20270201,2\nW,20270202,2",
            "shapes": "shape_id,shape_pt_lat,shape_pt_lon,shape_pt_sequence\nP,48.1,-1.6,1\nP,48.3,-4.4,2",
        ]
        for (name, content) in files {
            try content.write(to: folder.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
        }
    }

    private func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        var result: Result<T, Error>?
        try await app.test(.GET, path, headers: ["Authorization": "Bearer test"]) { response async in
            XCTAssertEqual(response.status, .ok, response.body.string)
            result = Result { try JSONDecoder().decode(T.self, from: Data(response.body.string.utf8)) }
        }
        return try XCTUnwrap(result).get()
    }

    func testHelloWorld() async throws {
        try await app.test(.GET, "hello") { response async in
            XCTAssertEqual(response.status, .ok)
            XCTAssertEqual(response.body.string, "Hello, world!")
        }
    }

    func testRoutesNeedAToken() async throws {
        try await app.test(.GET, "sources") { response async in
            XCTAssertEqual(response.status, .unauthorized)
        }
    }

    func testJourney() async throws {
        let journeys = try await get("stop/8601?source=test", as: VehicleJourneys.self)
        XCTAssertEqual(journeys.feedPublishers.map(\.url), ["/fr"])
        let journey = try XCTUnwrap(journeys.vehicleJourneys.first)
        XCTAssertEqual(journeys.vehicleJourneys.count, 1)
        XCTAssertEqual(journey.id, "T1")

        let stop = try XCTUnwrap(journey.stopTimes.first)
        XCTAssertEqual([stop.arrivalTime, stop.departureTime], ["08:00:00", "08:05:00"])
        XCTAssertEqual([stop.utcArrivalTime, stop.utcDepartureTime], ["07:00:00", "07:05:00"])
        XCTAssertEqual(stop.stopPoint.name, "Rennes")
        XCTAssertEqual([stop.stopPoint.coord.lat, stop.stopPoint.coord.lon], ["48.1035", "-1.6723"])
        XCTAssertTrue(stop.pickupAllowed)
        XCTAssertFalse(stop.dropOffAllowed)
        XCTAssertEqual(journey.stopTimes.map(\.headsign), ["8601", "8601"])
    }

    func testCalendars() async throws {
        let journey = try await get("stop/8601?source=test", as: VehicleJourneys.self).vehicleJourneys[0]
        XCTAssertEqual(journey.validityPattern.beginningDate, "2027-02-02T00:00:00Z, 2027-01-31T00:00:00Z, 2027-02-01T00:00:00Z")
        XCTAssertEqual(journey.calendars.map(\.activePeriods[0].begin), ["2027-01-31", "2027-02-01"])
        XCTAssertEqual(journey.calendars.map(\.activePeriods[0].end), ["2027-01-31", "2027-02-02"])
        XCTAssertEqual(journey.calendars[1].exceptions?.map(\.type), [.add, .remove])
        // Clients would add each day that matches the pattern.
        XCTAssertFalse(journey.calendars[0].weekPattern.sunday)
        XCTAssertFalse(journey.calendars[1].weekPattern.tuesday)
    }

    func testWeeklyCalendar() async throws {
        let journey = try await get("stop/8700?source=test", as: VehicleJourneys.self).vehicleJourneys[0]
        XCTAssertEqual(journey.calendars.count, 1)
        XCTAssertTrue(journey.calendars[0].weekPattern.monday)
        XCTAssertFalse(journey.calendars[0].weekPattern.saturday)
        XCTAssertEqual(journey.calendars[0].activePeriods[0].begin, "2027-01-01")
        XCTAssertEqual(journey.calendars[0].activePeriods[0].end, "2027-03-31")
        XCTAssertEqual(journey.calendars[0].exceptions?.map(\.datetime), ["2027-02-02"])
        XCTAssertEqual(journey.calendars[0].exceptions?.map(\.type), [.remove])
    }

    func testTimesPastMidnight() async throws {
        let journey = try await get("stop/8699?source=test", as: VehicleJourneys.self).vehicleJourneys[0]
        XCTAssertEqual(journey.stopTimes.map(\.arrivalTime), ["23:30:00", "01:30:00"])
        XCTAssertEqual(journey.stopTimes.map(\.utcArrivalTime), ["22:30:00", "00:30:00"])
    }

    func testTrainInfo() async throws {
        let train = try await get("train/8601?source=test", as: TrainInfoResponse.self).results[0]
        XCTAssertEqual(train.tripID, "T1")
        XCTAssertEqual(train.routeShortName, "TER")
        XCTAssertEqual(train.agencyName, "Rail")
        XCTAssertEqual(train.direction, "1")
    }

    /// SNCF writes the number in `trip_headsign`, and leaves `trip_short_name` empty.
    func testTrainInfoWithNumberInHeadsign() async throws {
        let train = try await get("train/8072?source=test", as: TrainInfoResponse.self)
        XCTAssertEqual(train.results.map(\.tripID), ["T4"])
    }

    func testTrainInfoWithoutSource() async throws {
        _ = try await get("stop/8601?source=test", as: VehicleJourneys.self)
        let train = try await get("train/8601", as: TrainInfoResponse.self)
        XCTAssertEqual(train.results.map(\.source), ["test"])
    }

    func testShape() async throws {
        let shape = try await get("train/8601/shape?source=test", as: TrainShapeResponse.self)
        XCTAssertEqual(shape.shapeSource, "gtfs")
        XCTAssertEqual(shape.geojson.coordinates, [[-1.6, 48.1], [-4.4, 48.3]])
    }

    // MARK: Trains of Great Britain

    /// A feed like the one of National Rail: the number in `trip_short_name`,
    /// the destination in `trip_headsign`, and no `pickup_type`.
    private func addBritishFeed() async throws -> Application {
        let files = [
            "agency": "agency_id,agency_name,agency_url,agency_timezone\nVT,AVANTI,https://nr.uk,Europe/London\nGW,GWR,https://nr.uk,Europe/London",
            "routes": "route_id,agency_id,route_short_name,route_long_name,route_type\nRV,VT,,A,2\nRG,GW,,B,2",
            "stops": """
            stop_id,stop_name,stop_lat,stop_lon,location_type,parent_station,platform_code
            EUS,LONDON EUSTON,51.5,-0.1,1,,
            EUS1,LONDON EUSTON,51.5,-0.1,0,EUS,1
            EUS2,LONDON EUSTON,51.5,-0.1,0,EUS,2
            MAN,MANCHESTER PICCADILLY,53.4,-2.2,0,,
            MAO,MANCHESTER PICCADILLY,53.4,-2.2,0,,
            STF,Saint-Étienne,48.0,2.0,0,,
            STE,Saint-Étienne,45.4,4.4,0,,
            LON,LONDONDERRY,55.0,-7.3,0,,
            KGX,LONDON KINGS CROSS,51.53,-0.12,0,,
            """,
            "trips": "route_id,service_id,trip_id,trip_headsign,trip_short_name\nRV,W,V1,MANCHESTER,1A23\nRG,S,G1,MANCHESTER,1A23\nRV,W,N1,MANCHESTER,1Z99\nRV,W,E1,LONDON EUSTON,1B00\nRV,S,X1,MANCHESTER,1X00\nRV,S,K1,X,1K00",
            "calendar": "service_id,monday,tuesday,wednesday,thursday,friday,saturday,sunday,start_date,end_date\nW,1,1,1,1,1,0,0,20270101,20270331\nS,0,0,0,0,0,1,0,20270101,20270331",
            "calendar_dates": "service_id,date,exception_type\nW,20270115,2\nS,20270113,1",
            "stop_times": """
            trip_id,arrival_time,departure_time,stop_id,stop_sequence
            V1,09:00:00,09:00:00,EUS1,1
            V1,11:00:00,11:00:00,MAN,2
            G1,08:00:00,08:00:00,EUS2,1
            G1,09:30:00,09:30:00,STE,2
            G1,12:30:00,12:30:00,STF,3
            N1,24:20:00,24:20:00,EUS1,1
            N1,26:00:00,26:00:00,MAN,2
            E1,12:00:00,12:00:00,MAO,1
            E1,14:00:00,14:00:00,EUS1,2
            X1,15:00:00,15:00:00,STF,1
            X1,16:00:00,16:00:00,MAN,2
            X1,16:01:00,16:01:00,MAO,3
            K1,07:00:00,07:00:00,KGX,1
            K1,07:10:00,07:10:00,STF,2
            """,
        ]
        let folder = folder.appendingPathComponent("uk")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, content) in files {
            try content.write(to: folder.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
        }
        let other = try await Application.make(.testing)
        let feedManager = FeedManager(logger: other.logger)
        try routes(
            other, feedManager: feedManager, realtimeFeeds: RealtimeFeeds(feedManager: feedManager),
            registry: DataSourceRegistry(sources: [.nationalRail(file: folder)])
        )
        try await app.asyncShutdown()
        app = other
        return other
    }

    private func status(_ path: String) async throws -> HTTPStatus {
        var status = HTTPStatus.ok
        try await app.test(.GET, path, headers: ["Authorization": "Bearer test"]) { response async in status = response.status }
        return status
    }

    private func departures(_ path: String) async throws -> [DepartureDTO] {
        try await get("stations/\(path)&source=national-rail", as: DeparturesResponse.self).departures
    }

    func testNumberInShortName() async throws {
        _ = try await addBritishFeed()
        let all = try await get("stop/1A23?source=national-rail", as: VehicleJourneys.self).vehicleJourneys
        XCTAssertEqual(all.map(\.operatorName), ["AVANTI", "GWR"])
        XCTAssertEqual(all.map(\.trainNumber), ["1A23", "1A23"])
        XCTAssertEqual(all[0].timezone, "Europe/London")
        XCTAssertEqual(all[0].headsign, "MANCHESTER")
        let lowercase = try await get("stop/1a23?source=national-rail", as: VehicleJourneys.self).vehicleJourneys
        XCTAssertEqual(lowercase.count, 2)
        // The line of another train with the same number would be wrong.
        let shape = try await status("train/1A23/shape?source=national-rail&tripID=old")
        XCTAssertEqual(shape, .notFound)
        // Without a pickup_type column, passengers can board and leave.
        XCTAssertTrue(all[0].stopTimes.allSatisfy { $0.pickupAllowed && $0.dropOffAllowed })
    }

    func testNumberOnADay() async throws {
        _ = try await addBritishFeed()
        func trips(_ date: String) async throws -> [String] {
            try await get("stop/1A23?source=national-rail&date=\(date)", as: VehicleJourneys.self).vehicleJourneys.map(\.id)
        }
        let thursday = try await trips("2027-01-14"), saturday = try await trips("20270116"), added = try await trips("2027-01-13")
        XCTAssertEqual(thursday, ["V1"])
        XCTAssertEqual(saturday, ["G1"])
        XCTAssertEqual(added, ["V1", "G1"])
        let removed = try await status("stop/1A23?source=national-rail&date=2027-01-15")
        let invalid = try await status("stop/1A23?source=national-rail&date=2027-02-30")
        XCTAssertEqual([removed, invalid], [.notFound, .badRequest])
    }

    func testNumberInHeadsign() async throws {
        let journey = try await get("stop/8700?source=test&date=2027-02-01", as: VehicleJourneys.self).vehicleJourneys[0]
        XCTAssertEqual(journey.trainNumber, "8700")
        XCTAssertEqual(journey.operatorName, "Rail")
    }

    func testStations() async throws {
        _ = try await addBritishFeed()
        func names(_ query: String) async throws -> [String] {
            try await get("stations?source=national-rail&q=\(query)", as: StationsResponse.self).stations.map(\.id)
        }
        let london = try await names("lond"), euston = try await names("eust"), accents = try await names("saint%20etienne"), none = try await names("uston")
        XCTAssertEqual(london, ["EUS", "KGX"], "platforms are one station, and no train stops at LON")
        XCTAssertEqual(euston, ["EUS"])
        XCTAssertEqual(accents, ["STF", "STE"], "same name, but elsewhere: more trains stop at STF")
        XCTAssertEqual(none, [])
        for query in ["king's%20cross", "king%E2%80%99s%20cr", "kings%20cross"] {
            let found = try await names(query)
            XCTAssertEqual(found, ["KGX"], query)
        }
        let missing = try await status("stations?source=national-rail")
        XCTAssertEqual(missing, .badRequest)
        // The busiest station is the first.
        let counts = try await get("stations?source=national-rail&q=e", as: StationsResponse.self).stations.map(\.trainCount)
        XCTAssertEqual(counts, counts.sorted(by: >))
        XCTAssertFalse(counts.contains(0))
    }

    func testDepartures() async throws {
        _ = try await addBritishFeed()
        let wednesday = try await departures("EUS/departures?date=2027-01-13")
        XCTAssertEqual(wednesday.map(\.tripID), ["N1", "G1", "V1"])
        XCTAssertEqual(wednesday.map(\.departureTime), ["00:20:00", "08:00:00", "09:00:00"])
        XCTAssertEqual(wednesday.map(\.serviceDate), ["2027-01-12", "2027-01-13", "2027-01-13"])
        XCTAssertEqual(wednesday.map(\.platform), ["1", "2", "1"])
        XCTAssertEqual(wednesday.map(\.operatorName), ["AVANTI", "GWR", "AVANTI"])
        XCTAssertEqual(wednesday[1].destination, "Saint-Étienne")
        XCTAssertNil(wednesday[1].arrivalTime)
        XCTAssertEqual(wednesday.map(\.stopID), ["EUS1", "EUS2", "EUS1"])
        XCTAssertEqual(wednesday[1].nextStations.last, "Saint-Étienne")

        // The night train of Friday runs on Saturday, but Friday 15 is cancelled.
        let saturday = try await departures("EUS/departures?date=2027-01-16")
        XCTAssertEqual(saturday.map(\.tripID), ["G1"])
    }

    func testDeparturesToAStation() async throws {
        _ = try await addBritishFeed()
        let trains = try await departures("EUS/departures?date=2027-01-13&to=MAN&from=00:30")
        XCTAssertEqual(trains.map(\.tripID), ["V1"])
        XCTAssertEqual(trains[0].arrivalTime, "11:00:00")
        let first = try await departures("EUS/departures?date=2027-01-13&limit=1")
        XCTAssertEqual(first.map(\.tripID), ["N1"])
        let unknown = try await status("stations/NONE/departures?source=national-rail&date=2027-01-13")
        let noDate = try await status("stations/EUS/departures?source=national-rail")
        let badTime = try await status("stations/EUS/departures?source=national-rail&date=2027-01-13&from=9h")
        let badLimit = try await status("stations/EUS/departures?source=national-rail&date=2027-01-13&limit=0")
        XCTAssertEqual([unknown, noDate, badTime, badLimit], [.notFound, .badRequest, .badRequest, .badRequest])
    }

    /// An empty list would mean that no train runs.
    func testDayWithoutSchedules() async throws {
        _ = try await addBritishFeed()
        for date in ["2026-12-31", "2027-04-01"] {
            for path in ["stations/EUS/departures", "stop/1A23"] {
                try await app.test(.GET, "\(path)?source=national-rail&date=\(date)", headers: ["Authorization": "Bearer test"]) { response async in
                    XCTAssertEqual(response.status, .notFound)
                    XCTAssertContains(response.body.string, "They go from 2027-01-01 to 2027-03-31")
                }
            }
        }
        let sunday = try await departures("EUS/departures?date=2027-03-28")
        XCTAssertEqual(sunday.count, 0, "a day without trains is not an error")
        let last = try await departures("EUS/departures?date=2027-03-31")
        XCTAssertEqual(last.map(\.tripID), ["N1", "V1"])
    }

    /// Some stations are several stops with the same name and position.
    func testPartsOfAStation() async throws {
        _ = try await addBritishFeed()
        let stations = try await get("stations?source=national-rail&q=manch", as: StationsResponse.self).stations
        XCTAssertEqual(stations.map(\.id), ["MAN"])
        for id in ["MAN", "MAO"] {
            let trains = try await departures("\(id)/departures?date=2027-01-13")
            XCTAssertEqual(trains.map(\.tripID), ["E1"])
        }
        // X1 ends there, after a stop at each part.
        let saturday = try await departures("MAN/departures?date=2027-01-16")
        XCTAssertEqual(saturday.map(\.tripID), [])
        let toSecondPart = try await departures("EUS1/departures?date=2027-01-13&to=MAO&from=08:30")
        XCTAssertEqual(toSecondPart.map(\.tripID), ["V1"])
    }

    func testTrip() async throws {
        _ = try await addBritishFeed()
        let trip = try await get("trips/N1?source=national-rail", as: VehicleJourneys.self).vehicleJourneys
        XCTAssertEqual(trip.map(\.id), ["N1"])
        XCTAssertEqual(trip[0].stopTimes.map(\.departureTime), ["00:20:00", "02:00:00"])
        let unknown = try await status("trips/none?source=national-rail")
        XCTAssertEqual(unknown, .notFound)
    }

    func testNationalRailNeedsAFile() {
        unsetenv("NATIONAL_RAIL_FEED")
        let without = DataSourceRegistry.configured(logger: app.logger)
        XCTAssertNil(without.source(for: "national-rail"))
        XCTAssertEqual(without.maxStopTimes, 3_000_000)
        setenv("NATIONAL_RAIL_FEED", "/feeds/national-rail.zip", 1)
        defer { unsetenv("NATIONAL_RAIL_FEED") }
        let registry = DataSourceRegistry.configured(logger: app.logger)
        XCTAssertEqual(registry.maxStopTimes, 5_000_000, "the other networks must stay in memory")
        let source = registry.source(for: "national-rail")
        XCTAssertEqual(source?.staticFeedURL?.isFileURL, true)
        // Its numbers are shared: a delay must not be taken from another train.
        XCTAssertEqual(source?.hasUniqueTrainNumbers, false)
        XCTAssertTrue(DataSource.sncfTER.hasUniqueTrainNumbers)
    }

    func testUnknownTrain() async throws {
        try await app.test(.GET, "stop/none?source=test", headers: ["Authorization": "Bearer test"]) { response async in
            XCTAssertEqual(response.status, .notFound)
        }
    }

    // MARK: Realtime errors

    /// A source that publishes the delays, and not the positions nor the alerts.
    private func addRealtimeSource(_ feeds: RealtimeFeeds? = nil) async throws {
        let other = try await Application.make(.testing)
        // Nothing listens on this port: the download fails without any network.
        let source = DataSource(
            identifier: "live", displayName: "Live", staticFeedURL: nil, staticRefreshInterval: 3600,
            realtimeFeeds: [.tripUpdates: URL(string: "http://127.0.0.1:1/updates.pb?key=secret")!]
        )
        let feedManager = FeedManager(logger: other.logger)
        try routes(
            other, feedManager: feedManager, realtimeFeeds: feeds ?? RealtimeFeeds(feedManager: feedManager),
            registry: DataSourceRegistry(sources: [source])
        )
        try await app.asyncShutdown()
        app = other
    }

    func testRealtimeFeedThatTheSourceDoesNotPublish() async throws {
        try await addRealtimeSource()
        for path in ["vehicle-positions?source=live", "alerts?source=live", "feed?source=live&type=alerts"] {
            let status = try await status("realtime/" + path)
            XCTAssertEqual(status, .notFound, path)
        }
    }

    func testRealtimeProviderThatCannotBeReached() async throws {
        try await addRealtimeSource()
        for path in ["trip-updates?source=live", "trip-updates/T1?source=live", "shapes?source=live"] {
            try await app.test(.GET, "realtime/" + path, headers: ["Authorization": "Bearer test"]) { response async in
                XCTAssertEqual(response.status, .badGateway, path)
                XCTAssertFalse(response.body.string.contains("secret"), "the key of a provider must stay private")
            }
        }
    }

    func testRealtimeProviderWithAWrongAnswer() async throws {
        for error in [RealtimeError.networkError, .parsingError] {
            try await addRealtimeSource(RealtimeFeeds { _, _ in throw error })
            let status = try await status("realtime/trip-updates?source=live")
            XCTAssertEqual(status, .badGateway, "\(error)")
        }
    }

    func testSourcesReadFromAFile() throws {
        let names = ["NATIONAL_RAIL_FEED": "national-rail", "SBB_FEED": "sbb", "DB_FEED": "db"]
        for (variable, name) in names {
            unsetenv(variable)
            XCTAssertNil(DataSourceRegistry.configured(logger: app.logger).source(for: name))
            setenv(variable, "/feeds/\(name).zip", 1)
            defer { unsetenv(variable) }
            let source = try XCTUnwrap(DataSourceRegistry.configured(logger: app.logger).source(for: name))
            XCTAssertEqual(source.staticFeedURL, URL(fileURLWithPath: "/feeds/\(name).zip"))
            XCTAssertFalse(source.hasUniqueTrainNumbers)
        }
    }

    func testSwissDelaysNeedAKey() {
        let file = URL(fileURLWithPath: "/feeds/sbb.zip")
        XCTAssertTrue(DataSource.sbb(file: file, key: nil).realtimeFeeds.isEmpty)
        XCTAssertFalse(DataSource.sbb(file: file, key: "test").realtimeFeeds.isEmpty)
    }

    func testSourcesThatNeedAKey() {
        unsetenv("SNCB_PARTNER_KEY")
        XCTAssertNil(DataSourceRegistry.configured(logger: app.logger).source(for: "sncb"))
        setenv("SNCB_PARTNER_KEY", "test", 1)
        defer { unsetenv("SNCB_PARTNER_KEY") }
        XCTAssertNotNil(DataSourceRegistry.configured(logger: app.logger).source(for: "sncb"))
    }
}
