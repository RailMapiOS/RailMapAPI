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
    /// Creates the calendars of a service: its week, if it has one, then the
    /// days that are added or removed.
    ///
    /// Clients take every day of an active period that matches the week pattern.
    /// Without a regular week, the pattern is therefore empty, and each day is
    /// an exception.
    /// - Parameters:
    ///   - calendar: The row of the service in `calendar.txt`, if any
    ///   - dates: Its rows in `calendar_dates.txt`
    static func createVehicleCalendars(from calendar: ServiceCalendar?, exceptions dates: [CalendarDate]) -> [VehicleCalendar] {
        if let calendar {
            return [VehicleCalendar(
                weekPattern: WeekPattern(
                    monday: calendar.monday,
                    tuesday: calendar.tuesday,
                    wednesday: calendar.wednesday,
                    thursday: calendar.thursday,
                    friday: calendar.friday,
                    saturday: calendar.saturday,
                    sunday: calendar.sunday
                ),
                exceptions: createExceptions(from: dates),
                activePeriods: [ActivePeriod(begin: calendar.startDate.isoDate, end: calendar.endDate.isoDate)]
            )]
        }
        // One calendar per month, in order.
        return Dictionary(grouping: dates) { $0.date.year * 100 + $0.date.month }
            .sorted { $0.key < $1.key }
            .map { _, dates in
                // `yyyy-MM-dd` sorts like the dates themselves.
                let days = dates.map(\.date.isoDate)
                return VehicleCalendar(
                    weekPattern: WeekPattern(
                        monday: false, tuesday: false, wednesday: false, thursday: false,
                        friday: false, saturday: false, sunday: false
                    ),
                    exceptions: createExceptions(from: dates),
                    activePeriods: [ActivePeriod(begin: days.min()!, end: days.max()!)]
                )
            }
    }

    private static func createExceptions(from dates: [CalendarDate]) -> [Exception] {
        dates.map { Exception(datetime: $0.date.isoDate, type: $0.exceptionType == .added ? .add : .remove) }
    }
}

extension ServiceDate {
    /// The date as `yyyy-MM-dd`.
    var isoDate: String {
        let digits = description
        return "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(2))-\(digits.suffix(2))"
    }
}
