@testable import App
import LocomoSwift
import XCTVapor

final class FeedManagerTests: XCTestCase {

    /// A provider whose feeds hold one trip, named after the download.
    private final class Provider: @unchecked Sendable {
        private let lock = NSLock()
        private var state = (downloads: 0, isDown: false, now: Date(timeIntervalSince1970: 0))

        var downloads: Int { lock.withLock { state.downloads } }
        var now: Date { lock.withLock { state.now } }
        func setDown(_ isDown: Bool) { lock.withLock { state.isDown = isDown } }
        func wait(_ seconds: TimeInterval) { lock.withLock { state.now += seconds } }

        func load() async throws -> StaticFeed {
            let (number, isDown) = lock.withLock {
                state.downloads += 1
                return (state.downloads, state.isDown)
            }
            try await Task.sleep(nanoseconds: 20_000_000)
            if isDown { throw Abort(.badGateway) }
            return StaticFeed(Feed(
                trips: Trips([Trip(routeID: "R", serviceID: "S", tripID: "\(number)")]),
                stopTimes: StopTimes([StopTime(tripID: "\(number)", stopID: "A", stopSequenceNumber: 1)])
            ))
        }
    }

    private let provider = Provider()

    private func source(_ name: String) -> DataSource {
        DataSource(
            identifier: name, displayName: name, staticFeedURL: URL(string: "https://example.com/\(name).zip"),
            staticRefreshInterval: 3600
        )
    }

    private func makeManager(maxStopTimes: Int = 10) -> FeedManager {
        let provider = provider
        return FeedManager(
            logger: Logger(label: "test"), maxStopTimes: maxStopTimes, now: { provider.now }, load: { _ in try await provider.load() }
        )
    }

    /// The number of the download that gave the feed.
    private func version(_ manager: FeedManager, _ name: String = "a") async throws -> Int? {
        let index = try await manager.getFeed(for: source(name)).index
        return (1...20).first { index.trip("\($0)") != nil }
    }

    private func waitForDownloads(_ count: Int) async throws {
        for _ in 0..<200 where provider.downloads < count { try await Task.sleep(nanoseconds: 5_000_000) }
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(provider.downloads, count)
    }

    func testSimultaneousRequestsShareADownload() async throws {
        let manager = makeManager(), source = source("a")
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<50 { group.addTask { _ = try await manager.getFeed(for: source) } }
            try await group.waitForAll()
        }
        XCTAssertEqual(provider.downloads, 1)
    }

    func testSimultaneousRealtimeRequestsShareADownload() async throws {
        let provider = provider, source = source("a")
        let feeds = RealtimeFeeds { _, _ in
            _ = try await provider.load()
            return RealtimeFeed(header: RealtimeFeedHeader(gtfsRealtimeVersion: "2.0", incrementality: .fullDataset))
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<50 { group.addTask { _ = try await feeds.fetchFeed(from: source, feedType: .tripUpdates) } }
            try await group.waitForAll()
        }
        XCTAssertEqual(provider.downloads, 1)
    }

    func testExpiredFeedIsServedDuringItsRefresh() async throws {
        let manager = makeManager()
        _ = try await version(manager)
        provider.wait(3700)
        let during = try await version(manager)
        XCTAssertEqual(during, 1)
        try await waitForDownloads(2)
        let after = try await version(manager)
        XCTAssertEqual(after, 2)
    }

    func testVeryOldFeedIsNotServed() async throws {
        let manager = makeManager()
        _ = try await version(manager)
        provider.wait(100_000)
        let version = try await version(manager)
        XCTAssertEqual(version, 2)
    }

    func testFeedStaysWhenTheProviderIsDown() async throws {
        let manager = makeManager()
        _ = try await version(manager)
        provider.setDown(true)
        provider.wait(100_000)
        for _ in 0..<5 {
            let version = try await version(manager)
            XCTAssertEqual(version, 1)
        }
        XCTAssertEqual(provider.downloads, 2, "one failed attempt, then a pause")

        provider.setDown(false)
        provider.wait(700)
        let version = try await version(manager)
        XCTAssertEqual(version, 3)
    }

    func testFirstDownloadCanBeTriedAgain() async throws {
        let manager = makeManager()
        provider.setDown(true)
        do {
            _ = try await version(manager)
            XCTFail("the provider is down")
        } catch {}
        provider.setDown(false)
        let version = try await version(manager)
        XCTAssertEqual(version, 2)
    }

    func testLeastRecentlyUsedFeedIsDropped() async throws {
        let manager = makeManager(maxStopTimes: 2)
        for name in ["a", "b", "a", "c"] {
            _ = try await version(manager, name)
            provider.wait(1)
        }
        let loaded = await [manager.isLoaded(source("a")), manager.isLoaded(source("b")), manager.isLoaded(source("c"))]
        XCTAssertEqual(loaded, [true, false, true])
    }

    func testFeedReadFromAFileIsDroppedFirst() async throws {
        let manager = makeManager(maxStopTimes: 2)
        let file = DataSource(
            identifier: "file", displayName: "file", staticFeedURL: URL(fileURLWithPath: "/feeds/file.zip"),
            staticRefreshInterval: 3600
        )
        for source in [source("a"), file, source("b")] {
            _ = try await manager.getFeed(for: source)
            provider.wait(1)
        }
        let loaded = await [manager.isLoaded(source("a")), manager.isLoaded(file), manager.isLoaded(source("b"))]
        XCTAssertEqual(loaded, [true, false, true], "a file is read again faster than a download")
    }
}
