#!/usr/bin/env python3
"""Load test: many clients that look up trains and follow them live.

    API_TOKEN=... Scripts/load-test.py --url http://127.0.0.1:8090 --clients 100

Run it against the server itself, not through Cloudflare, whose rate limit would
answer instead. Shapes are left out: they call third-party routers.

With --load, a feed is requested halfway through, to check that the server still
answers while it parses one. Exits with 1 if a request fails, or if the slowest
1% take longer than --max-p99.
"""
import argparse, asyncio, collections, json, os, random, re, sys, time, urllib.parse


async def request(streams, address, path, token):
    """Sends one request on a kept-alive connection, and returns the status and body."""
    if streams[0] is None:
        streams[:] = await asyncio.open_connection(*address)
    reader, writer = streams
    writer.write(f"GET {path} HTTP/1.1\r\nHost: {address[0]}\r\nAuthorization: Bearer {token}\r\n\r\n".encode())
    await writer.drain()
    head = (await reader.readuntil(b"\r\n\r\n")).decode().lower()
    length = int(re.search(r"content-length: (\d+)", head)[1])
    return int(head.split(" ", 2)[1]), await reader.readexactly(length)


async def client(paths, address, token, end, timeout, results):
    streams = [None, None]
    while time.perf_counter() < end:
        kind, path = random.choice(random.choice(paths))
        start = time.perf_counter()
        try:
            status, _ = await asyncio.wait_for(request(streams, address, path, token), timeout)
        except Exception as error:
            status = type(error).__name__
            if streams[1]:
                streams[1].close()
            streams[:] = [None, None]
        results.append((kind, start, time.perf_counter() - start, status))


def percentile(values, share):
    return sorted(values)[min(int(len(values) * share), len(values) - 1)] * 1000


async def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--url", default="http://127.0.0.1:8090")
    parser.add_argument("--source", default="sncf-ter")
    parser.add_argument("--clients", type=int, default=100)
    parser.add_argument("--seconds", type=float, default=20)
    parser.add_argument("--load", metavar="SOURCE", help="a feed to load during the test")
    parser.add_argument("--max-p99", type=float, default=1000, metavar="MS")
    options = parser.parse_args()
    token = os.environ.get("API_TOKEN") or sys.exit("Set API_TOKEN")
    url = urllib.parse.urlsplit(options.url)
    address = (url.hostname, url.port or 80)

    # The first requests load the feeds, and give trains to look up.
    streams = [None, None]
    status, body = await request(streams, address, f"/realtime/trip-updates?source={options.source}", token)
    if status != 200:
        sys.exit(f"No trip updates: HTTP {status} {body[:200]}")
    trips = [update["tripID"] for update in json.loads(body)["tripUpdates"] if update.get("tripID")]
    trains = sorted({match[1] for trip in trips if (match := re.match(r"OCESN(\d+)", trip))})
    paths = [[("live", f"/realtime/trip-updates/{urllib.parse.quote(trip, safe='')}?source={options.source}") for trip in trips]]
    if trains:
        paths.append([("train", f"/stop/{train}?source={options.source}") for train in trains])
    paths.append([("sources", "/sources"), ("hello", "/hello")])

    results = []
    start = time.perf_counter()
    end = start + options.seconds
    tasks = [client(paths, address, token, end, 30, results) for _ in range(options.clients)]
    loading = [None, None]

    async def load():
        await asyncio.sleep(options.seconds / 4)
        loading[0] = time.perf_counter()
        try:
            status, _ = await request([None, None], address, f"/stop/none?source={options.load}", token)
        except Exception as error:
            status = type(error).__name__
            results.append(("load", loading[0], time.perf_counter() - loading[0], status))
        loading[1] = time.perf_counter()
        print(f"{options.load}: {status} in {loading[1] - loading[0]:.1f} s")

    await asyncio.gather(*tasks, *([load()] if options.load else []))

    # A train may not run under that number in the static feed: 404 is an answer.
    failures = collections.Counter(status for *_, status in results if status not in (200, 404))
    groups = collections.defaultdict(list)
    for kind, began, duration, _ in results:
        groups[kind].append(duration)
        groups["all"].append(duration)
        if loading[0] and began + duration > loading[0] and began < loading[1]:
            groups["during load"].append(duration)
    found = sum(kind == "train" and status == 200 for kind, *_, status in results)
    print(f"{options.clients} clients, {len(results) / options.seconds:.0f} requests/s, failures: {dict(failures) or 'none'}, trains found: {found}")
    for kind, durations in groups.items():
        print(f"{kind:>12}: {len(durations):6} requests, "
              f"p50 {percentile(durations, .5):7.1f} ms, p95 {percentile(durations, .95):7.1f} ms, "
              f"p99 {percentile(durations, .99):7.1f} ms, max {max(durations) * 1000:7.1f} ms")
    if failures or percentile(groups["all"], .99) > options.max_p99:
        sys.exit("FAILED")


asyncio.run(main())
