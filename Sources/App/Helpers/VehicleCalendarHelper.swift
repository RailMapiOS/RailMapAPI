//
//  VehicleCalendarHelper.swift
//  RailMapAPI
//
//  Created by Jérémie Patot on 10/01/2025.
//

import Foundation
import LocomoSwift

/// A helper struct for creating vehicle calendars
struct VehicleCalendarHelper {
    /// Creates one calendar per month, in order.
    /// - Parameter dates: The calendar dates of one service
    static func createVehicleCalendars(from dates: [CalendarDate]) -> [VehicleCalendar] {
        Dictionary(grouping: dates) { $0.date.year * 100 + $0.date.month }
            .sorted { $0.key < $1.key }
            .map { createCalendar(from: $0.value) }
    }

    /// Creates the calendar of a month
    private static func createCalendar(from dates: [CalendarDate]) -> VehicleCalendar {
        let days = dates.map { $0.date.isoDate }
        let weekdays = Set(dates.map(\.date.weekday))
        return VehicleCalendar(
            weekPattern: WeekPattern(
                monday: weekdays.contains(.monday),
                tuesday: weekdays.contains(.tuesday),
                wednesday: weekdays.contains(.wednesday),
                thursday: weekdays.contains(.thursday),
                friday: weekdays.contains(.friday),
                saturday: weekdays.contains(.saturday),
                sunday: weekdays.contains(.sunday)
            ),
            exceptions: zip(dates, days).map { date, day in
                Exception(datetime: day, type: date.exceptionType == .added ? .add : .remove)
            },
            // `yyyy-MM-dd` sorts like the dates themselves.
            activePeriods: [ActivePeriod(begin: days.min()!, end: days.max()!)]
        )
    }
}

extension ServiceDate {
    /// The date as `yyyy-MM-dd`.
    var isoDate: String {
        let digits = description
        return "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(2))-\(digits.suffix(2))"
    }
}
