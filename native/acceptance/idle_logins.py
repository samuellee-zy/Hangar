"""Check profile isolation and expiry after sleep or restart. Local fixture bundle only."""
import argparse
import json
from pathlib import Path
import plistlib
import threading
import time
from urllib.parse import urlsplit

from catalog_pages import LocalPage, PRIORITY, catalog, install_fixture, start, stop
from workflows import fixture_tls
from workspace import BUILD, FixtureServer, packet, temporary_home, wait


def expired(stage, item):
    return stage in ("expire", "signed-out") or (item == "x" and stage in ("wake", "restart"))


class LoginSite(LocalPage):
    def do_GET(self):
        host = self.headers.get("Host", "").split(":")[0]
        path = urlsplit(self.path).path
        if host == "accounts.google.com" or path == "/favicon.ico":
            return super().do_GET()
        item = self.server.sites.get(host)
        if not item:
            self.send_error(403)
            return
        stage = self.server.stage
        login = "/i/flow/login" if item == "x" else "/fixture/login"
        domain = "; Domain=google.com" if host.endswith(".google.com") else ""
        marker = "fixture=" + ("gmail" if item == "gcal" else item)
        # Compare only this test's fixed markers in the temporary browser stores.
        # The shared Calendar profile should already have the Gmail marker.
        expected = marker
        if ((stage == "initial" and item != "gcal") or (stage == "restart" and item == "x")
                or stage == "signed-out" or (stage == "expire" and item == "gcal")):
            expected = ""
        if path == login:
            self.server.arrivals.add((stage, item))
        else:
            self.server.seen[stage, item] = self.headers.get("Cookie", "") == expected
        if expired(stage, item) and path != login:
            self.send_response(302)
            self.send_header("Location", login)
            self.send_header("Set-Cookie", "fixture=" + domain + "; Path=/; Max-Age=0; Secure; HttpOnly")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return
        self.send_response(200)
        if stage == "initial" and item != "gcal":
            self.send_header("Set-Cookie", marker + domain + "; Path=/; Max-Age=86400; Secure; HttpOnly")
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b'<!doctype html><title>Local profile check</title><main>Ready</main>')


def run(app, minutes, all_apps):
    idle_all = all_apps and minutes is not None
    minutes = minutes or 30
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("Use the temporary profile target built by native/check.sh")
    index = {item["id"]: item for item in catalog(app)}
    products = list(index) if all_apps else PRIORITY + ["gdrive"]
    entries = [index[name] for name in products]
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), LoginSite) as server:
        folder = install_fixture(app, home, entries, server.server_port)
        file = folder / "workspace.json"
        envelope = json.loads(file.read_text())
        workspace = json.loads(envelope["workspace"])
        assert len(set(workspace["stores"].values())) == len(products) - 1, "Only Gmail and Calendar share"
        settings = workspace["config"]["preferences"]["behaviour"]
        if not all_apps or idle_all:
            settings.pop("maxCachedServices", None)
        if minutes == 1:
            settings["hibernateAfterMinutes"] = 1
        else:
            settings.pop("hibernateAfterMinutes", None)
        envelope["workspace"] = json.dumps(workspace)
        file.write_text(json.dumps(envelope))
        server.sites = {urlsplit(item["url"]).hostname: item["id"] for item in entries}
        server.hosts = [*server.sites, "accounts.google.com"]
        server.failure_host, server.fail = None, 0
        server.tls = fixture_tls(home, folder, workspace["stores"].values(), server.hosts)
        server.seen, server.arrivals = {}, set()
        threading.Thread(target=server.serve_forever, daemon=True).start()

        def select_site(i):
            # Some products share an origin or even their entire start URL.
            # Attribute each request to the single service under test.
            server.sites[urlsplit(entries[i]["url"]).hostname] = products[i]

        def visit(i):
            select_site(i)
            name = products[i]
            stage = server.stage
            sid = "fixture-" + str(i)
            if packet(sock)["focusedServiceId"] != sid:
                packet(sock, dict(type="focus-service", serviceId=sid))
            signed_out = expired(stage, name)
            # Some products have a login host even before simulating expiry.
            expected = ("sign-in", "loaded") if all_apps else ("loaded",)
            if signed_out:
                expected = ("sign-in",)

            def ready():
                state = packet(sock)
                row = state["services"][i]
                assert row["id"] == sid == state["focusedServiceId"] and row["catalogId"] == name
                return ((stage, name) in server.seen and row.get("pageState") in expected
                        and (not signed_out or (stage, name) in server.arrivals)
                        and row.get("responseCode") == 200)

            wait(ready, proc, f"{stage} {name} {expected}", seconds=25)
            assert server.seen[stage, name], f"Unexpected profile on {name} during {stage}"

        def wait_for_idle():
            started = time.monotonic()
            last = len(products) - 1
            print(f"{len(products)} pages ready. Waiting for {minutes}-minute automatic sleep.", flush=True)
            while True:
                state = packet(sock)
                awake = [i for i, row in enumerate(state["services"]) if not row["sleeping"]]
                elapsed = time.monotonic() - started
                assert state["focusedServiceId"] == "fixture-" + str(last) and last in awake
                if elapsed < minutes * 60 - 25:
                    assert len(awake) >= 7, "Expired early despite available cache space"
                    if elapsed > 90:
                        assert len(awake) == 7, "Background cache exceeded six pages"
                if awake == [last]:
                    break
                assert elapsed < minutes * 60 + 90, f"Did not sleep idle pages {awake}"
                time.sleep(3)
            print(f"{last} background pages slept after {elapsed:.1f}s. {entries[last]['name']} stayed visible.", flush=True)

        if all_apps:
            try:
                for n, stage in enumerate(("initial", "restored", "expire", "signed-out")):
                    server.stage = stage
                    indices = range(len(products))
                    if n % 2:
                        indices = indices[::-1]
                    select_site(indices[0])
                    proc, sock = start(app, home, folder)
                    try:
                        for i in indices:
                            visit(i)
                        if idle_all and stage == "initial":
                            wait_for_idle()
                            server.stage = "resumed"
                            for i in indices[:-1]:
                                visit(i)
                            # The original foreground page can sleep only after
                            # focus moves away and the background cache fills.
                            wait(lambda: packet(sock)["services"][-1]["sleeping"], proc, "last page sleep", seconds=75)
                            visit(indices[-1])
                            print(len(products), "logins survived sleep before the first restart", flush=True)
                    finally:
                        stop(app, proc)
                    restored = json.loads(json.loads(file.read_text())["workspace"])
                    assert restored["stores"] == workspace["stores"], "Unexpected profile reassignment"
                    print(stage, len(products), "apps checked, store mappings preserved", flush=True)
            finally:
                server.shutdown()
            return

        server.stage = "initial"
        proc, sock = start(app, home, folder)
        try:
            for i in range(len(products)):
                visit(i)
            wait_for_idle()
            server.stage = "wake"
            for i in range(len(PRIORITY)):
                visit(i)
            print("Six pages reused the expected sessions. X returned to sign-in.", flush=True)
        finally:
            stop(app, proc)
        server.stage = "restart"
        proc, sock = start(app, home, folder)
        try:
            for i in [6, 0, 1, 7, 2, 3, 4, 5]:
                visit(i)
            restored = json.loads(json.loads(file.read_text())["workspace"])
            assert restored["stores"] == workspace["stores"], "Unexpected profile reassignment"
            print("Restart preserved both Google identities, the other sessions and X sign-out.", flush=True)
        finally:
            stop(app, proc)
            server.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=BUILD/"check/Hangar.app")
    parser.add_argument("--minutes", type=int, choices=(1, 30),
                        help="Use 30 for the default idle time or 1 for a short check. With --catalog, add a sleep and wake cycle.")
    parser.add_argument("--catalog", action="store_true", help="Check every product through three restarts")
    args = parser.parse_args()
    run(args.app.resolve(), args.minutes, args.catalog)
