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

## Great Britain

The complete schedules take 1 GB of memory. `Scripts/update-national-rail.sh` downloads them and keeps the trains of the next 30 days, in `feeds/national-rail.zip`. Docker Compose shares this folder with the container, so add this to `.env`:

```sh
NATIONAL_RAIL_FEED=/feeds/national-rail.zip
```

With this source, the server keeps up to 5 million stop times instead of 3. Give the container 2 GB: with every default network, it uses 0.9 GB, and up to 1.7 GB while all of them are loaded again.

Run it every day, as `Scripts/warm-feeds.sh` does: a day after the last one kept has no trains. The server reads the file again after 24 hours, or when it restarts.

This source has no realtime yet. Its train numbers are shared by up to 20 trains a day, so `hasUniqueTrainNumbers` is `false`: a delay is never taken from another train with the same number.

## When not to add a source here

If your operator is widely used and well-documented, contribute it as a **preset** to LocomoSwift instead — every consumer of the library benefits. Submit a PR adding a `public static let` to `DataSource+Presets.swift`.

Local-only or auth-restricted sources stay in this app's `configure.swift`.
