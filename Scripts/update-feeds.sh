#!/usr/bin/env bash
#
# Downloads the schedules of Great Britain, and keeps the trains of the next
# days for the source `national-rail`.
#
# If anything fails, the schedules already there stay in use: they cover 30
# days, so a provider that is down for a few days changes nothing. Add --force to
# accept a file with less than half of the previous trips.

set -euo pipefail

COMPOSE_DIR="${COMPOSE_DIR:-$HOME/RailMapAPI}"
URL="${NATIONAL_RAIL_URL:-https://github.com/catenarytransit/pfaedled-gtfs-actions/releases/download/latest/nationalrailuk.zip}"
DAYS="${NATIONAL_RAIL_DAYS:-30}"
FEEDS="$COMPOSE_DIR/feeds"

mkdir -p "$FEEDS"
download="$FEEDS/national-rail.download"
trap 'rm -f "$download"' EXIT

curl -fsSL --retry 3 --connect-timeout 20 --max-time 900 -o "$download" "$URL"
python3 "$(dirname "$0")/filter-national-rail.py" "$download" "$FEEDS/national-rail.zip" --days "$DAYS" "$@"
# The container reads it as another user.
chmod 644 "$FEEDS/national-rail.zip"
