"""Compare saved connection counts with four live loopback pages. No provider requests."""
import argparse
import json
from pathlib import Path
import plistlib
import socket
import statistics
import threading
import time
from urllib.parse import urlsplit

from catalog_pages import LocalPage, catalog, install_fixture, start, stop
from workflows import fixture_tls
from workspace import BUILD, FixtureServer, footprint_pids, packet, process_sample, temporary_home, wait


def timed_switch(path, index):
    # Time the initial status query and the focus change separately. Both
    # include the cost of sending the entire workspace to the local client.
    target = "fixture-" + str(index)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
        client.settimeout(4)
        begin = time.monotonic()
        client.connect(str(path))
        with client.makefile("rb") as stream:
            initial = json.loads(stream.readline())["state"]
            mark = time.monotonic()
            assert initial["focusedServiceId"] != target
            payload = dict(type="command", command=dict(type="focus-service", serviceId=target))
            client.sendall((json.dumps(payload) + "\n").encode())
            while True:
                reply = json.loads(stream.readline())
                assert reply["type"] == "state", reply["type"]
                state = reply["state"]
                if state["focusedServiceId"] == target:
                    return state, (mark - begin) * 1000, (time.monotonic() - mark) * 1000


def trial(app, count, pool):
    # Use the two ends of the sidebar and the same four websites at each size.
    # Gmail and Calendar share a store. All other entries have their own.
    items = pool[:2] + (pool[4:] * (count // (len(pool) - 4) + 1))[:count - 4] + pool[2:4]
    indices = [0, 1, count - 2, count - 1]
    names = [items[i]["id"] for i in indices]
    assert names == ["gmail", "gcal", "x", "slack"]
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), LocalPage) as server:
        folder = install_fixture(app, home, items, server.server_port)
        file = folder / "workspace.json"
        envelope = json.loads(file.read_text())
        profile = json.loads(envelope["workspace"])
        config = profile["config"]
        config["preferences"]["behaviour"].pop("maxCachedServices", None)
        for n, account in enumerate(config["accounts"]):
            account["label"] = ("Home", "Work", "Test")[n % 3]
        envelope["workspace"] = json.dumps(profile)
        file.write_text(json.dumps(envelope))
        stores = {profile["stores"][config["services"][i]["accountId"]] for i in indices}
        server.hosts = [urlsplit(items[i]["url"]).hostname for i in indices] + ["accounts.google.com"]
        server.ready, server.fail, server.failure_host = [], 0, None
        server.tls = fixture_tls(home, folder, stores, server.hosts)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        started = time.monotonic()
        proc, sock = start(app, home, folder)

        def focus(i):
            return packet(sock, dict(type="focus-service", serviceId="fixture-" + str(i)))

        def rendered(i):
            s = packet(sock)
            row = s["services"][i]
            return (row["id"] == s["focusedServiceId"] and row.get("responseCode") == 200
                    and any(h == urlsplit(items[i]["url"]).hostname for h, _ in server.ready))

        try:
            wait(lambda: rendered(0), proc, "startup", seconds=45)
            launch = round(1000 * (time.monotonic() - started))
            state = packet(sock)["services"]
            assert len(state) == count and len({s["id"] for s in state}) == count
            assert len({s["accountLabel"] for s in state}) == count - 1, "Ambiguous account names"
            for i in indices[1:]:
                focus(i)
                wait(lambda: rendered(i), proc, "warming page")
            wait(lambda: ("x.com", "frame-finished") in server.ready, proc, "late sign-in frame")
            before = list(server.ready)
            reads, times = [], []
            for i in [indices[n] for n in (0, 2, 1, 3)] * 6:
                state, read, switch = timed_switch(sock, i)
                reads.append(read)
                times.append(switch)
                assert state["services"][i].get("responseCode") == 200
            assert before == server.ready, "A warm switch reloaded a page"
            awake = [i for i, s in enumerate(state["services"]) if not s["sleeping"]]
            assert awake == indices, "Switching also woke another account"
            _, processes = process_sample(proc.pid)
            row = dict(connections=count, profiles=count - 1, awake=len(awake), launch_ms=launch,
                       warm_switches=len(times), query_median_ms=round(statistics.median(reads), 1),
                       control_median_ms=round(statistics.median(times), 1),
                       control_p95_ms=round(statistics.quantiles(times, n=20, method="inclusive")[18], 1),
                       control_max_ms=round(max(times), 1), footprint_mib=footprint_pids(processes))
        finally:
            stop(app, proc)
            server.shutdown()
        restored = json.loads(json.loads(file.read_text())["workspace"])
        assert restored["stores"] == profile["stores"]
        assert [a["label"] for a in restored["config"]["accounts"]] == [a["label"] for a in config["accounts"]]
        return row


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=BUILD / "check/Hangar.app")
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    app = args.app.resolve()
    if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("Use the temporary profile target built by native/check.sh")
    pool = catalog(app)
    results = []
    args.report.parent.mkdir(parents=True, exist_ok=True)
    for count in [7, len(pool), 250, 500]:
        results.append(trial(app, count, pool))
        args.report.write_text(json.dumps(results, indent=2))
        print(json.dumps(results[-1]), flush=True)
