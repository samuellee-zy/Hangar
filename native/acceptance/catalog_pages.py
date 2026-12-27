"""Exercise every bundled connection in a disposable Mac profile. Local fixtures only."""
import argparse
import json
import os
from pathlib import Path
import statistics
import subprocess
import threading
import time
from urllib.parse import parse_qs, urlsplit

from workspace import BUILD, CONTRACT, NATIVE, FixtureServer, fixture, packet, process_sample, footprint_pids, temporary_home, wait
from workflows import Pages, fixture_tls

PRIORITY = ["gmail", "gcal", "x", "slack", "teams", "messenger", "whatsapp"]


def catalog(app):
    entries = json.loads((app/"Contents/Resources/catalog.json").read_text())
    entries.sort(key=lambda e: PRIORITY.index(e["id"]) if e["id"] in PRIORITY else len(PRIORITY))
    return entries


def install_fixture(app, home, entries, proxy_port=None, *, initial=0):
    assert entries[0]["id"] == "gmail" and entries[1]["id"] == "gcal"
    cfg = fixture(proxy_port or 0, 1)
    cfg["preferences"]["network"]["blockAds"] = True
    if proxy_port is not None:
        cfg["preferences"]["network"]["proxy"] = dict(mode="http", host="127.0.0.1", port=proxy_port)
    cfg["preferences"]["behaviour"]["maxCachedServices"] = 3
    cfg["accounts"], cfg["services"] = [], []
    for i, entry in enumerate(entries):
        n = max(0, i-1)
        aid = "a" + str(n)
        if i != 1:
            cfg["accounts"].append(dict(id=aid, label="Test " + str(n), provider=entry["provider"],
                                         partition="persist:fixture-" + str(n)))
        cfg["services"].append(dict(id="fixture-" + str(i), catalogId=entry["id"], name=entry["name"],
                                     accountId=aid, hibernate=True, notifications=False))
    cfg["workspaces"][0]["items"] = [dict(kind="service", id=s["id"]) for s in cfg["services"]]
    cfg["layouts"]["test"]["panes"][0]["serviceId"] = cfg["services"][initial]["id"]
    folder = home / "Library/Application Support/Hangar Native"
    folder.mkdir(parents=True)
    src = home / "catalog-fixture.json"
    src.write_text(json.dumps(cfg))
    subprocess.run([CONTRACT, app / "Contents/Resources/catalog.json", src, folder / "workspace.json"], check=True)
    return folder


def start(app, home, folder, *, background=False):
    env = dict(os.environ, CFFIXED_USER_HOME=str(home))
    if background:
        env["HANGAR_BACKGROUND_FIXTURE"] = "1"
    with (home / "application.log").open("wb") as output:
        proc = subprocess.Popen([app / "Contents/MacOS/Hangar"], stdin=subprocess.DEVNULL, stdout=output,
                                stderr=output, env=env)
    try:
        sock = folder / "control.sock"
        wait(lambda: packet(sock), proc, "startup", seconds=45)
        if not background:
            packet(sock, dict(type="show-window"))
    except BaseException:
        proc.terminate()
        proc.wait(10)
        raise
    return proc, sock


def stop(app, proc):
    if proc.poll() is None:
        try:
            subprocess.run([CONTRACT, "quit", str(proc.pid), app], check=True, timeout=10)
            proc.wait(15)
        except subprocess.SubprocessError:
            proc.terminate()
            proc.wait(8)
            raise


class LocalPage(Pages):
    def do_GET(self):
        host = self.headers.get("Host", "").split(":")[0]
        if host not in self.server.hosts:
            self.send_error(403)
            return
        url = urlsplit(self.path)
        if url.path == "/fixture/ready":
            self.server.ready.append((host, parse_qs(url.query).get("at", [""])[0]))
            self.send_response(204)
            self.end_headers()
            return
        if url.path == "/fixture/frame":
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.end_headers()
            self.wfile.write(b"<!doctype html><title>Nested login helper</title>")
            return
        if url.path == "/favicon.ico":
            self.send_response(204)
            self.end_headers()
            return
        if host == "x.com" and self.server.fail == 200:
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(b'<!doctype html><main data-testid="errorPage">Could not load this site.</main>')
            return
        if host == self.server.failure_host and self.server.fail:
            self.send_error(self.server.fail)
            return
        if host == "x.com" and url.path == "/home":
            self.send_response(302)
            self.send_header("Location", "/i/flow/login")
            self.end_headers()
            return
        if host == "accounts.google.com" and url.path == "/ServiceLogin":
            target = parse_qs(url.query).get("continue", [""])[0]
            assert target in ("https://calendar.google.com/calendar/r", "https://mail.google.com/mail/",
                              "https://chat.google.com/", "https://meet.google.com/", "https://voice.google.com/")
            self.send_response(302)
            self.send_header("Location", target)
            self.end_headers()
            return
        data = b"""<!doctype html><meta charset=utf-8><title>Local test</title><main>Ready</main>
            <script>requestAnimationFrame(()=>fetch('/fixture/ready?at='+encodeURIComponent(location.pathname)))</script>"""
        if host == "x.com":
            data += b"""<script>setTimeout(() => {
               history.replaceState(null, '', '/i/flow/login?step=1');
               const frame = document.createElement('iframe');
               frame.onload = () => fetch('/fixture/ready?at=frame-finished');
               frame.src = '/fixture/frame';
               document.body.appendChild(frame);
            }, 200)</script>"""
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def run(app, errors=False):
    entries = catalog(app)
    hosts = sorted({urlsplit(e["url"]).hostname for e in entries} | {"accounts.google.com"})
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), LocalPage) as server:
        folder = install_fixture(app, home, entries, server.server_port)
        stores = json.loads(json.loads((folder / "workspace.json").read_text())["workspace"])["stores"]
        server.hosts, server.ready, server.fail = hosts, [], 0
        server.failure_host = "x.com"
        server.tls = fixture_tls(home, folder, stores.values(), hosts)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        proc, sock = start(app, home, folder)
        times, failures = [], []
        try:
            def sample(label):
                awake = sum(not s["sleeping"] for s in packet(sock)["services"])
                rss, cpu = process_sample(proc.pid)
                print(label, "RSS MiB", round(rss/1024), "footprint MiB", footprint_pids(cpu),
                      "processes", len(cpu), "awake", awake, flush=True)

            def page(i):
                return packet(sock)["services"][i]

            def render(i, first=False, reload=False):
                item = entries[i]
                before = 0 if first else len(server.ready)
                url = urlsplit(item["url"])
                path = {"x": "/i/flow/login", "gcal": "/calendar/r", "gmail": "/mail/"}.get(item["id"], url.path)
                expected = (url.hostname, path)
                if not first:
                    packet(sock, dict(type="reload-service" if reload else "focus-service", serviceId="fixture-" + str(i)))
                try:
                    wait(lambda: expected in server.ready[before:], proc, item["id"] + " frame", seconds=25 if first else 9)
                    wait(lambda: page(i).get("pageState") in ("sign-in", "loaded"), proc, item["id"] + " health", seconds=4)
                    assert page(i)["responseCode"] == 200, item["id"]
                    if item["id"] == "x":
                        wait(lambda: (url.hostname, "frame-finished") in server.ready[before:], proc, "X nested frame")
                        assert page(i)["pageState"] == "sign-in" and page(i)["responseCode"] == 200, \
                            "A later frame or same-page navigation cleared X's main document status"
                except RuntimeError:
                    current = page(i)
                    print(item["id"], "expected", expected, "rendered", server.ready[before:],
                          current.get("pageState"), current.get("responseCode"), flush=True)
                    raise

            def verify_errors(i, item):
                # Return errors from the local origin after any login redirect.
                # Each reload must replace the previous code and preserve focus.
                sid = "fixture-" + str(i)
                server.failure_host = urlsplit(item["url"]).hostname
                try:
                    for code in (401, 403, 404, 429, 503):
                        server.fail = code
                        packet(sock, dict(type="reload-service", serviceId=sid))

                        def observed():
                            state = packet(sock)
                            assert state["focusedServiceId"] == sid and len(state["services"]) == len(entries)
                            row = state["services"][i]
                            return row.get("responseCode") == code and row.get("pageState") == "http-error"

                        wait(observed, proc, f"{item['id']} HTTP {code}", seconds=10)
                finally:
                    server.fail = 0
                    server.failure_host = "x.com"
                render(i, reload=True)

            for i, item in enumerate(entries):
                started = time.monotonic()
                try:
                    render(i, i == 0)
                except RuntimeError:
                    failures.append(item["id"])
                    if len(failures) > 3:
                        raise
                else:
                    times.append(round((time.monotonic() - started)*1000))
                    if errors:
                        verify_errors(i, item)
                if i > 0:
                    packet(sock, dict(type="sleep-service", serviceId="fixture-" + str(i-1)))
                if i < 3 or (i+1) % 10 == 0 or i+1 == len(entries):
                    sample(str(i+1) + " " + item["id"])
                time.sleep(.12)
            print("Local HTTPS frames", len(times), "of", len(entries), "median ms", statistics.median(times), flush=True)
            assert not failures, failures
            if errors:
                final = json.loads(json.loads((folder / "workspace.json").read_text())["workspace"])
                assert final["stores"] == stores, "A site error changed a browser store"
                print(f"{len(times)} apps passed HTTP 401, 403, 404, 429, 503 and recovery in the same profile", flush=True)
            if os.getenv("HANGAR_CATALOG_SETTLE") == "1":
                for span in [10, 20, 30, 30]:
                    time.sleep(span)
                    sample("Settled " + str(span) + "s more")
            for code in [401, 403, 429, 503, 200]:
                server.fail = code
                if not page(2)["sleeping"]:
                    packet(sock, dict(type="sleep-service", serviceId="fixture-2"))
                    wait(lambda: page(2)["sleeping"], proc, "X sleep")
                packet(sock, dict(type="focus-service", serviceId="fixture-2"))
                wait(lambda: page(2).get("responseCode") == code, proc, "X HTTP error " + str(code))
                expected = "site-error" if code == 200 else "http-error"
                wait(lambda: page(2)["pageState"] == expected, proc, "X " + expected, seconds=15)
                packet(sock, dict(type="focus-service", serviceId="fixture-" + str(len(entries)-1)))
            server.fail = 0
            packet(sock, dict(type="sleep-service", serviceId="fixture-2"))
            wait(lambda: page(2)["sleeping"], proc, "X sleep")
            render(2)
            print("Passed X sign-in redirect, four HTTP errors, in-page error under HTTP 200 and wake recovery", flush=True)
        finally:
            stop(app, proc)
            server.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--errors", action="store_true", help="Test five HTTP errors and recovery on every app")
    run(NATIVE, errors=parser.parse_args().errors)
