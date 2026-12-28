# Configuration

Environment variables, persistence, and runtime settings.

## Environment

Configuration is read from `.env` at startup (see `.env.example`).

| Variable           | Required | Default | Description                                                                                          |
|--------------------|----------|---------|------------------------------------------------------------------------------------------------------|
| `API_AUTH_TOKENS`  | Yes      | —       | Comma-separated Bearer tokens. Whitespace around tokens is trimmed. Empty value fails closed.        |
| `LOG_LEVEL`        | No       | `debug` | Vapor log level — one of `trace`, `debug`, `info`, `notice`, `warning`, `error`, `critical`.         |
| `SNCB_PARTNER_KEY` | No       | —       | Key of the Belgian open data portal. Without it, the source `sncb` is not available.                 |
| `NATIONAL_RAIL_FEED` | No     | —       | Path of the schedules of Great Britain, made by `Scripts/update-feeds.sh`. Without it, the source `national-rail` is not available. |
| `SBB_FEED`         | No       | —       | Path of the schedules of Switzerland, made by the same script. Without it, the source `sbb` is not available. |
| `SBB_KEY`          | No       | —       | Key of [opentransportdata.swiss](https://opentransportdata.swiss), for the delays of `sbb`. |
| `DB_FEED`          | No       | —       | Path of the schedules of Germany, made by the same script. Without it, the source `db` is not available. |

If `API_AUTH_TOKENS` is empty or unset, every authenticated route returns `503 Service Unavailable` — the API refuses to serve traffic without a valid allowlist.

## Persistence

Nothing is written to disk. Static GTFS feeds are kept in memory, and downloaded again after a restart: the SNCF feed is ready in a few seconds.

## Cache TTLs

Cache TTLs are set per-source in LocomoSwift, not in this API:

- **Static feeds** — Refresh interval defined by `DataSource.staticRefreshInterval` (24h for SNCF, 7 days for TaM, etc.).
- **Realtime feeds** — TTL defined by `DataSource.realtimeCacheTTL` (60s for SBB and TaM, 120s for SNCF and Germany).

To override, register a custom `DataSource` — see <doc:AddingADataSource>.

## Logging

Vapor's `Logger` is wired to stdout. In production, pipe through your container runtime's log driver (Docker's `json-file`, journald, …).

Set `LOG_LEVEL=info` in production to suppress noisy debug output.
