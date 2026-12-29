# Static GTFS Endpoints

Routes serving static GTFS data — agencies, routes, trips, shapes.

## Overview

Every endpoint accepts a `?source=<identifier>` query parameter to pick a DataSource. When omitted, most endpoints default to `sncf-ter`. The exception is `/train/:trainNumber`, which searches the feeds in memory if no `source` is given.

All routes (except `/hello`) require `Authorization: Bearer <token>`. See <doc:Authentication>.

## GET /hello

Public liveness probe. Returns `Hello, world!`. Useful for container health checks (no token needed).

## GET /sources

Lists every configured DataSource — both static and realtime — with metadata.

```json
{
  "sources": [
    {
      "identifier": "sncf-ter",
      "displayName": "SNCF TER",
      "hasStaticFeed": true,
      "staticRefreshInterval": 86400,
      "availableRealtimeFeeds": ["serviceAlerts", "tripUpdates"],
      "realtimeCacheTTL": 120
    }
  ]
}
```

## GET /stations

Finds stations by name. The platforms of a station are a single result, as are stops with the same name and position. Capitals, accents and hyphens are ignored, and stations where no train stops are left out. The busiest come first: `train_count` is the number of trains of the timetable that stop there.

**Query:** `?source=<id>` (default `sncf-ter`), `q` (required), `limit` (1 to 200, default 20).

```json
{ "stations": [{ "id": "EDINBUR", "name": "EDINBURGH", "lat": 55.952, "lon": -3.189, "train_count": 4120 }] }
```

**Errors:** `400` — Unknown source, or no `q`.

## GET /stations/:id/departures

Lists the trains that passengers can board at a station, in order. Only the stop times of that station are read. Ask for the whole journey with `/trips/:tripID`.

`:id` is the id of a station, or of any of its stops.

**Query:**

- `source` — Default `sncf-ter`.
- `date` — Required. The day of the calendar, such as `2027-01-13`.
- `from` — Leaves out the trains before this time, such as `09:00`.
- `to` — The id of a station: keeps the trains that stop there later.
- `limit` — 1 to 200, default 50.

```json
{
  "timezone": "Europe/London",
  "departures": [
    {
      "trip_id": "L18516_ae04d913",
      "stop_id": "EDINBUR11",
      "train_number": "1S11",
      "operator": "LONDON NORTH EASTERN RAILWAY",
      "destination": "ABERDEEN",
      "next_stations": ["HAYMARKET", "KIRKCALDY", "DUNDEE", "ABERDEEN"],
      "service_date": "2027-01-13",
      "departure_time": "10:03:00",
      "arrival_time": "14:32:00"
    }
  ]
}
```

`service_date` is the day of the timetable: the day before `date` for a train that leaves its origin before midnight. `stop_id` is the stop to look for in the journey. `arrival_time` is given with `to`, and `platform` when the feed has it.

**Errors:** `400` — Invalid parameter. `404` — Unknown station, or a date before or after the schedules: the `reason` gives the days they cover. A day without trains is an empty list.

## GET /trips/:tripID

Returns one journey, in the same format as `/stop/:number`.

**Errors:** `400` — Unknown source. `404` — Unknown trip.

## GET /stop/:number

Returns the vehicle journeys with a train number, whether the feed keeps it in `trip_headsign` (SNCF) or in `trip_short_name` (National Rail, Renfe).

**Query:** `?source=<id>` (default `sncf-ter`), `date` (optional, such as `2027-01-13`: keeps the journeys that run on that day).

**Response:** `VehicleJourneys` — a list of journeys with their stop sequence, calendar dates, `train_number`, `operator` and `timezone`.

**Errors:**

- `400` — Unknown or static-less source, or invalid date.
- `404` — No journey matches, or the date is before or after the schedules.

## GET /train/:trainNumber

Resolves a train number (`trip_headsign` or `trip_short_name`, depending on the operator) to its route, agency, and headsign. If `source` is omitted, the feeds in memory are searched.

**Query:** `?source=<id>` (optional).

**Response:**

```json
{
  "train_number": "8501",
  "results": [
    {
      "train_number": "8501",
      "source": "sncf-ter",
      "source_display_name": "SNCF TER",
      "trip_id": "OCESN001234F0123…",
      "route_id": "OCE:SN:001",
      "route_short_name": "TER",
      "route_long_name": "Paris ↔ Bourges",
      "route_type": 2,
      "route_type_description": "Rail",
      "agency_id": "OCE:SA:000",
      "agency_name": "SNCF",
      "headsign": "Bourges",
      "direction": "0"
    }
  ]
}
```

Multiple results can come back when several operators publish the same train number (e.g. cross-border services).

**Errors:**

- `400` — `source` provided but unknown.
- `404` — No trip matches the number across the searched sources.

## GET /train/:trainNumber/shape

Returns a GeoJSON `LineString` for the train's geographic route, with a 4-tier fallback:

1. **GTFS `shapes.txt`** — When the static feed publishes one. `shape_source` is `"gtfs"`.
2. **signal.eu.org OSRM** — European rail-aware router. `shape_source` is `"signal-osrm"`.
3. **Overpass API** — OpenStreetMap railway data. `shape_source` is `"overpass"`.
4. **Stop-to-stop straight lines** — Always available. `shape_source` is `"stops-only"`.

**Query:** `?source=<id>` (default `sncf-ter`).

**Response:**

```json
{
  "train_number": "8501",
  "source": "sncf-ter",
  "shape_source": "gtfs",
  "geojson": {
    "type": "LineString",
    "coordinates": [[2.3522, 48.8566], [2.3, 47.0]]
  }
}
```

Coordinates are `[longitude, latitude]` per GeoJSON convention.

**Errors:**

- `404` — Trip not found, or fewer than 2 stops have coordinates.
