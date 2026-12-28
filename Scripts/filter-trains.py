#!/usr/bin/env python3
"""Keeps the trains of the next days in a GTFS file.

National files are too large for the server: 65 million stop times for Germany,
20 million for Switzerland, most of them for buses. This keeps rail routes, the
trips that run from yesterday (for trains past midnight) to the last day asked,
and the stops they use.

    filter-trains.py delfi.zip feeds/db.zip --days 30 --timezone Europe/Berlin

The output is replaced only when the new one is complete, so that the server
never reads half a file.
"""
import argparse
import csv
import datetime
import io
import os
import sys
import zipfile
from zoneinfo import ZoneInfo

WEEK = ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]


def is_rail(kind):
    """Trains, in the basic types of GTFS or in the extended ones. Not trams, nor metros."""
    return kind == "2" or (kind.isdigit() and 100 <= int(kind) <= 117)


def rows(archive, name):
    """The header of a file, then its rows, one at a time."""
    reader = csv.reader(io.TextIOWrapper(archive.open(name), "utf-8-sig", newline=""))
    return next(reader), reader


def write(archive, name, header, content):
    count = 0
    with archive.open(name, "w", force_zip64=True) as file:
        text = io.TextIOWrapper(file, "utf-8", newline="")
        writer = csv.writer(text, lineterminator="\n")
        writer.writerow(header)
        for row in content:
            writer.writerow(row)
            count += 1
        text.flush()
        text.detach()
    return count


def active_services(calendar, exceptions, first, days):
    """The services that run at least once in the period."""
    header, weeks = calendar
    service, start, end = (header.index(c) for c in ("service_id", "start_date", "end_date"))
    week = [header.index(day) for day in WEEK]
    header, changes = exceptions
    changed, date, kind = (header.index(c) for c in ("service_id", "date", "exception_type"))
    by_date = {}
    for row in changes:
        by_date.setdefault(row[date], []).append((row[changed], row[kind]))

    result = set()
    for number in range(days):
        day = first + datetime.timedelta(days=number)
        key = day.strftime("%Y%m%d")
        running = {r[service] for r in weeks if r[week[day.weekday()]] == "1" and r[start] <= key <= r[end]}
        for name, change in by_date.get(key, []):
            (running.add if change == "1" else running.discard)(name)
        result |= running
    return result


def shortened(calendar, exceptions, first, last):
    """Ends the calendars with the period. Later, some trains would be missing."""
    first, last = first.strftime("%Y%m%d"), last.strftime("%Y%m%d")
    header, weeks = calendar
    start, end = header.index("start_date"), header.index("end_date")
    for row in weeks:
        row[start], row[end] = max(row[start], first), min(row[end], last)
    date = exceptions[0].index("date")
    return (
        (header, [row for row in weeks if row[start] <= row[end]]),
        (exceptions[0], [row for row in exceptions[1] if first <= row[date] <= last]),
    )


def trip_count(path):
    try:
        with zipfile.ZipFile(path) as archive:
            return sum(1 for _ in rows(archive, "trips.txt")[1])
    except (OSError, KeyError, StopIteration, zipfile.BadZipFile):
        return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("input")
    parser.add_argument("output")
    parser.add_argument("--days", type=int, default=30, help="days to keep, today included (default: 30)")
    parser.add_argument("--timezone", default="Europe/London", help="where the days start (default: Europe/London)")
    parser.add_argument("--strip-zeros", action="store_true", help="write the train number 000287 as 287")
    parser.add_argument("--today", type=datetime.date.fromisoformat, help="first day, for tests")
    parser.add_argument("--force", action="store_true", help="replace the output even if it loses half of its trips")
    options = parser.parse_args()
    today = options.today or datetime.datetime.now(ZoneInfo(options.timezone)).date()
    temporary = options.output + ".new"

    try:
        with zipfile.ZipFile(options.input) as source, zipfile.ZipFile(temporary, "w", zipfile.ZIP_DEFLATED, compresslevel=1) as target:
            calendar, exceptions, routes = ((h, list(r)) for h, r in (rows(source, n + ".txt") for n in ("calendar", "calendar_dates", "routes")))
            yesterday = today - datetime.timedelta(days=1)
            services = active_services(calendar, exceptions, yesterday, options.days + 1)
            calendar, exceptions = shortened(calendar, exceptions, yesterday, yesterday + datetime.timedelta(days=options.days))

            header, content = routes
            route, kind = header.index("route_id"), header.index("route_type")
            rail = {row[route] for row in content if is_rail(row[kind])}
            write(target, "routes.txt", header, (row for row in content if row[route] in rail))

            header, content = rows(source, "trips.txt")
            route, service, trip = (header.index(c) for c in ("route_id", "service_id", "trip_id"))
            number = header.index("trip_short_name") if options.strip_zeros else None
            trips = set()

            def kept_trips():
                for row in content:
                    if row[route] in rail and row[service] in services:
                        trips.add(row[trip])
                        if number is not None:
                            row[number] = row[number].lstrip("0")
                        yield row

            count = write(target, "trips.txt", header, kept_trips())
            header, content = rows(source, "stop_times.txt")
            trip, stop = header.index("trip_id"), header.index("stop_id")
            stops = set()

            def kept_stop_times():
                for row in content:
                    if row[trip] in trips:
                        stops.add(row[stop])
                        yield row

            stop_times = write(target, "stop_times.txt", header, kept_stop_times())

            header, content = rows(source, "stops.txt")
            stop = header.index("stop_id")
            if "parent_station" in header:
                parent = header.index("parent_station")
                stops |= {row[parent] for row in content if row[stop] in stops}
                _, content = rows(source, "stops.txt")
            write(target, "stops.txt", header, (row for row in content if row[stop] in stops))

            for name, (header, content) in (("calendar.txt", calendar), ("calendar_dates.txt", exceptions)):
                service = header.index("service_id")
                write(target, name, header, (row for row in content if row[service] in services))
            target.writestr("agency.txt", source.read("agency.txt"))

        previous = trip_count(options.output)
        if not count or not stop_times:
            sys.exit("No train left: the output was not replaced.")
        if count < previous / 2 and not options.force:
            sys.exit(f"Only {count} trips instead of {previous}: the output was not replaced. Use --force if this is right.")
        os.replace(temporary, options.output)
    finally:
        if os.path.exists(temporary):
            os.remove(temporary)
    print(f"{count} trips and {stop_times} stop times, from {today} for {options.days} days")


if __name__ == "__main__":
    main()
