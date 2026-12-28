//
//  TripFilter.swift
//  RailMapAPI
//

import LocomoSwift
import Vapor

/// Decodes only the trips that the server knows.
///
/// National realtime feeds hold every bus of the country. Once decoded, that of
/// Germany takes 1 GB. This drops the trips of other vehicles from the bytes,
/// before anything is decoded.
final class TripFilter: FeedMessageDecoding, @unchecked Sendable {
    private let lock = NSLock()
    private var isKnown: @Sendable (String) -> Bool = { _ in true }

    /// Sets the trips to keep, as the schedules change.
    func keep(_ isKnown: @escaping @Sendable (String) -> Bool) {
        lock.withLock { self.isKnown = isKnown }
    }

    func decode(_ data: Data) throws -> RealtimeFeed {
        let isKnown = lock.withLock { self.isKnown }
        return try ProtobufFeedMessageDecoder().decode(Self.filter(data, isKnown: isKnown))
    }

    /// Removes the entities about unknown trips from a `FeedMessage`.
    ///
    /// Alerts stay, and so does anything that cannot be read here: the decoder
    /// is the one that tells whether a feed is valid.
    static func filter(_ data: Data, isKnown: (String) -> Bool) -> Data {
        data.withUnsafeBytes { bytes in
            var result = Data()
            var message = Fields(bytes: bytes[...])
            var start = message.position
            while let field = message.next() {
                // FeedMessage.entity
                if field.number != 2 || field.content.map({ keeps($0, isKnown: isKnown) }) ?? true {
                    result.append(contentsOf: bytes[start..<message.position])
                }
                start = message.position
            }
            // What could not be read, if there is any.
            result.append(contentsOf: bytes[start...])
            return result
        }
    }

    private static func keeps(_ entity: Slice<UnsafeRawBufferPointer>, isKnown: (String) -> Bool) -> Bool {
        var fields = Fields(bytes: entity)
        while let field = fields.next() {
            // FeedEntity.trip_update and FeedEntity.vehicle, then their TripDescriptor and its trip_id: 1 each time.
            guard field.number == 3 || field.number == 4, let content = field.content else { continue }
            guard let trip = Fields.first(1, in: content), let id = Fields.first(1, in: trip) else { return false }
            return isKnown(String(decoding: id, as: UTF8.self))
        }
        return true
    }
}

/// The fields of a protobuf message, one after the other, without copying them.
private struct Fields {
    let bytes: Slice<UnsafeRawBufferPointer>
    private(set) var position: Int

    init(bytes: Slice<UnsafeRawBufferPointer>) {
        self.bytes = bytes
        position = bytes.startIndex
    }

    static func first(_ number: Int, in bytes: Slice<UnsafeRawBufferPointer>) -> Slice<UnsafeRawBufferPointer>? {
        var fields = Fields(bytes: bytes)
        while let field = fields.next() {
            if field.number == number { return field.content }
        }
        return nil
    }

    /// The next field, or nil at the end and for bytes that make no sense. `position` then stays where it was.
    ///
    /// `content` is nil for numbers.
    mutating func next() -> (number: Int, content: Slice<UnsafeRawBufferPointer>?)? {
        var index = position
        guard let key = varint(at: &index) else { return nil }
        var content: Slice<UnsafeRawBufferPointer>?
        switch key & 7 {
        case 0:
            guard varint(at: &index) != nil else { return nil }
        case 1:
            index += 8
        case 2:
            guard let length = varint(at: &index), length <= UInt64(bytes.endIndex - index) else { return nil }
            content = bytes[index..<index + Int(length)]
            index += Int(length)
        case 5:
            index += 4
        default:
            return nil
        }
        guard index <= bytes.endIndex else { return nil }
        position = index
        return (Int(key >> 3), content)
    }

    private func varint(at index: inout Int) -> UInt64? {
        var value: UInt64 = 0
        for shift in stride(from: UInt64(0), to: 64, by: 7) {
            guard index < bytes.endIndex else { return nil }
            let byte = bytes[index]
            index += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { return value }
        }
        return nil
    }
}
