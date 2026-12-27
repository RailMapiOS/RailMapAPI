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
        try routes(
            app, feedManager: FeedManager(logger: app.logger), realtimeFeeds: RealtimeFeeds(),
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
            "trips": "route_id,service_id,trip_id,trip_headsign,trip_short_name,direction_id,shape_id\nR,D,T1,8601,8601,1,P\nR,D,T2,8699,8699,0,\nR,W,T3,8700,8700,0,",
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

    func testUnknownTrain() async throws {
        try await app.test(.GET, "stop/none?source=test", headers: ["Authorization": "Bearer test"]) { response async in
            XCTAssertEqual(response.status, .notFound)
        }
    }

    func testSourcesTooLargeForTheServer() throws {
        unsetenv("ENABLE_LARGE_SOURCES")
        let registry = DataSourceRegistry.configured(logger: app.logger)
        XCTAssertNil(registry.source(for: "sbb"))
        XCTAssertNil(registry.source(for: "db"))
        setenv("ENABLE_LARGE_SOURCES", "true", 1)
        defer { unsetenv("ENABLE_LARGE_SOURCES") }
        let large = DataSourceRegistry.configured(logger: app.logger)
        XCTAssertNotNil(large.source(for: "sbb"))
        XCTAssertFalse(try XCTUnwrap(large.source(for: "db")).hasStaticFeed)
    }

    func testSourcesThatNeedAKey() {
        unsetenv("SNCB_PARTNER_KEY")
        XCTAssertNil(DataSourceRegistry.configured(logger: app.logger).source(for: "sncb"))
        setenv("SNCB_PARTNER_KEY", "test", 1)
        defer { unsetenv("SNCB_PARTNER_KEY") }
        XCTAssertNotNil(DataSourceRegistry.configured(logger: app.logger).source(for: "sncb"))
    }
}
