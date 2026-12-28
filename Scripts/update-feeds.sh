#!/usr/bin/env bash
#
# Downloads the national schedules that are too large for the server, and keeps
# the trains of the next days:
#
#     update-feeds.sh national-rail sbb db     (default: those that .env asks for)
#
# If anything fails, the schedules already there stay in use: they cover 30
# days, so a provider that is down for a few days changes nothing. Set FORCE=1 to
# accept a file with less than half of the previous trips.

set -uo pipefail

COMPOSE_DIR="${COMPOSE_DIR:-$HOME/RailMapAPI}"
DAYS="${FEED_DAYS:-30}"
FEEDS="$COMPOSE_DIR/feeds"

update() {
    local name=$1 url options=()
    case "$name" in
        national-rail)
            url="${NATIONAL_RAIL_URL:-https://github.com/catenarytransit/pfaedled-gtfs-actions/releases/download/latest/nationalrailuk.zip}"
            options=(--timezone Europe/London)
            ;;
        sbb)
            # The address changes in December, with the yearly timetable.
            url="${SBB_URL:-https://data.opentransportdata.swiss/en/dataset/timetable-2027-gtfs2020/permalink}"
            options=(--timezone Europe/Zurich)
            ;;
        db)
            # DELFI, all of Germany. gtfs.de is smaller, but has no train numbers.
            url="${DB_URL:-https://www.opendata-oepnv.de/ht/de/datensaetze/sharing?tx_vrrkit_view%5Bsharing%5D=eyJkYXRhc2V0IjoiZGV1dHNjaGxhbmR3ZWl0ZS1zb2xsZmFocnBsYW5kYXRlbi1ndGZzIn0}"
            options=(--timezone Europe/Berlin --strip-zeros)
            ;;
        *)
            echo "Unknown source: $name" >&2
            return 1
            ;;
    esac
    [ "${FORCE:-}" = 1 ] && options+=(--force)

    local download="$FEEDS/$name.download"
    echo "$name: downloading"
    curl -fsSL --retry 3 --connect-timeout 20 --max-time 1800 -o "$download" "$url" &&
        python3 "$(dirname "$0")/filter-trains.py" "$download" "$FEEDS/$name.zip" --days "$DAYS" "${options[@]}" &&
        # The container reads it as another user.
        chmod 644 "$FEEDS/$name.zip"
    local result=$?
    rm -f "$download"
    [ $result = 0 ] || echo "$name: FAILED, the previous schedules stay in use" >&2
    return $result
}

mkdir -p "$FEEDS"
if [ $# = 0 ]; then
    asked() { grep -q "^$1=." "$COMPOSE_DIR/.env" 2>/dev/null; }
    asked NATIONAL_RAIL_FEED && set -- "$@" national-rail
    asked SBB_FEED && set -- "$@" sbb
    asked DB_FEED && set -- "$@" db
fi

failed=0
for name in "$@"; do
    update "$name" || failed=1
done
exit $failed
