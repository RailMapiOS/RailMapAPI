@testable import App
import LocomoSwift
import XCTest

final class TripFilterTests: XCTestCase {

    /// A protobuf field that holds bytes: a text, or another message.
    private func field(_ number: UInt8, _ content: [UInt8]) -> [UInt8] {
        var length = content.count, size: [UInt8] = []
        repeat {
            size.append(UInt8(length & 0x7F) | (length > 0x7F ? 0x80 : 0))
            length >>= 7
        } while length > 0
        return [number << 3 | 2] + size + content
    }

    private func entity(_ id: String, _ kind: UInt8, trip: String) -> [UInt8] {
        field(2, field(1, Array(id.utf8)) + field(kind, field(1, field(1, Array(trip.utf8)))))
    }

    private lazy var header = field(1, field(1, Array("2.0".utf8)))

    func testKeepsTheTripsOfTheSchedules() throws {
        // A long identifier, so that lengths take more than a byte.
        let train = String(repeating: "T", count: 200)
        let bytes = header + entity("1", 3, trip: "bus") + entity("2", 3, trip: train) + entity("3", 4, trip: "bus")
            + entity("4", 4, trip: train)
        let filter = TripFilter()
        filter.keep { $0 == train }
        let feed = try filter.decode(Data(bytes))
        XCTAssertEqual(feed.tripUpdates.map(\.tripID), [train])
        XCTAssertEqual(feed.vehiclePositions.count, 1)
    }

    func testKeepsAlerts() throws {
        let alert = field(2, field(1, Array("1".utf8)) + field(5, field(10, field(1, field(1, Array("Works".utf8))))))
        let filter = TripFilter()
        filter.keep { _ in false }
        XCTAssertEqual(try filter.decode(Data(header + alert)).serviceAlerts.count, 1)
    }

    func testDropsATripWithoutIdentifier() {
        let bytes = Data(header + field(2, field(1, Array("1".utf8)) + field(3, field(1, field(5, Array("R".utf8))))))
        XCTAssertEqual(TripFilter.filter(bytes) { _ in true }, Data(header))
    }

    /// The decoder has to see them, to say that the feed is not valid.
    func testKeepsBytesThatCannotBeRead() {
        let whole = Data(header + entity("1", 3, trip: "train"))
        for count in 0...whole.count {
            XCTAssertEqual(TripFilter.filter(whole.prefix(count)) { _ in true }, whole.prefix(count))
        }
        let page = Data("<html>Not found</html>".utf8)
        XCTAssertEqual(TripFilter.filter(page) { _ in true }, page)
    }
}
