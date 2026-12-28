# Adding a Data Source

Register a new transit operator at startup.

## Overview

Data sources are defined as `DataSource` values in [LocomoSwift](https://swiftpackageindex.com/RailMapiOS/LocomoSwift). Six presets ship out of the box (`sncfTER`, `sncfTGV`, `sncfIntercites`, `breizhgoTER`, `sbb`, `tamMontpellier`). To add your own, build a `DataSource` and inject it into the `DataSourceRegistry` used by `configure(_:)`.

## Building a DataSource

```swift
import LocomoSwift

let myOperator = DataSource(
    identifier: "my-operator",
    displayName: "My Operator",
    staticFeedURL: URL(string: "https://example.com/gtfs.zip"),
    staticRefreshInterval: 86_400,            // 24h
    realtimeFeeds: [
        .tripUpdates:      URL(string: "https://example.com/rt/trip-updates.pb")!,
        .vehiclePositions: URL(string: "https://example.com/rt/vehicle-positions.pb")!,
        .serviceAlerts:    URL(string: "https://example.com/rt/alerts.pb")!,
    ],
    realtimeCacheTTL: 60                       // seconds
)
```

`identifier` is what clients pass via `?source=`. Keep it lowercase and hyphenated.

## Authentication

If the upstream feed needs an API key, attach it with ``DataSource/withAuthentication(_:)``:

```swift
let secured = DataSource.sbb.withAuthentication(
    .queryParam(name: "api_key", value: ProcessInfo.processInfo.environment["SBB_KEY"] ?? "")
)
```

Supported strategies (from LocomoSwift's `Authentication`):

- `.queryParam(name:value:)` — Appends `?name=value` to every fetch.
- `.header(name:value:)` — Adds an HTTP header.
- `.bearerToken(_:)` — Convenience for `Authorization: Bearer …`.

Read keys from environment variables — never commit them.

## Registering at startup

Edit `Sources/App/configure.swift`:

```swift
public func configure(_ app: Application) async throws {
    let myOperator = DataSource(
        identifier: "my-operator",
        displayName: "My Operator",
        staticFeedURL: URL(string: "https://example.com/gtfs.zip"),
        staticRefreshInterval: 86_400,
        realtimeFeeds: [.tripUpdates: URL(string: "https://example.com/rt.pb")!],
        realtimeCacheTTL: 60
    )

    let registry = DataSourceRegistry(
        sources: DataSourceRegistry.configured(logger: app.logger).allSources + [myOperator]
    )

    let feedManager = FeedManager(logger: app.logger)
    let realtimeFeeds = RealtimeFeeds()

    try routes(app, feedManager: feedManager, realtimeFeeds: realtimeFeeds, registry: registry)
}
```

## Verifying

After redeploying:

```sh
TOKEN=$(grep ^API_AUTH_TOKENS= .env | head -1 | cut -d= -f2-)

# Source should appear here
curl -H "Authorization: Bearer $TOKEN" $API/sources | jq '.sources[] | .identifier'

# Realtime should respond
curl -H "Authorization: Bearer $TOKEN" "$API/realtime/trip-updates?source=my-operator" | jq
```

## Germany, Switzerland and Great Britain

The schedules of these countries are too large for the server: 65 million stop times for Germany, 20 million for Switzerland, most of them for buses. `Scripts/update-feeds.sh` downloads them and keeps the trains of the next 30 days, in the folder `feeds`. Docker Compose shares this folder with the container, so add the ones you want to `.env`:

```sh
NATIONAL_RAIL_FEED=/feeds/national-rail.zip
SBB_FEED=/feeds/sbb.zip
DB_FEED=/feeds/db.zip
```

| Source | Download | File kept | Stop times | Delays |
|---|---|---|---|---|
| `national-rail` | 35 MB | 17 MB | 1.5 million | No |
| `sbb` | 140 MB | 7 MB | 0.6 million | With `SBB_KEY` |
| `db` | 586 MB | 15 MB | 1.4 million | Yes |

Run the script every day, as `Scripts/warm-feeds.sh` does: a day after the last one kept is an error. The server reads a file again after 24 hours, or when it restarts.

Give the container 2 GB. With the three countries and every default network asked for at the same time, it takes up to 1.7 GB, then 0.9 GB. The server keeps 5 million stop times: beyond, a file leaves the memory, and is read again in a second or two.

Their realtime feeds hold every bus of the country. `TripFilter` drops the trips that are not in the schedules before anything is decoded.

Operators of these countries can give the same number to different trains, so `hasUniqueTrainNumbers` is `false`: a delay is never taken from another train with the same number.

## When not to add a source here

If your operator is widely used and well-documented, contribute it as a **preset** to LocomoSwift instead — every consumer of the library benefits. Submit a PR adding a `public static let` to `DataSource+Presets.swift`.

Local-only or auth-restricted sources stay in this app's `configure.swift`.
