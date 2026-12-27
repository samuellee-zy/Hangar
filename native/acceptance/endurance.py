"""Long-running, local-only Chromium endurance check. Never uses the Mac's daily profile."""
import argparse
from collections import Counter
from http.server import BaseHTTPRequestHandler
import json
from pathlib import Path
import plistlib
import subprocess
import threading
import time
from urllib.parse import urlsplit

from catalog_pages import start, stop
from workspace import CONTRACT, FixtureServer, NATIVE, fixture, footprint_pids, packet, process_sample, temporary_home, wait


class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        path = urlsplit(self.path).path
        if path.startswith("/heartbeat/"):
            n = int(path.split("/")[-1])
            self.server.beats[n] = time.monotonic()
            self.send_response(204)
            self.end_headers()
            return
        if not path[1:].isdigit():
            self.send_error(404)
            return
        self.server.loads[int(path[1:])] += 1
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b"""<!doctype html><meta charset=utf-8><title>Hangar local fixture</title>
        <textarea aria-label="Draft"></textarea>
        <script>
        const draft = document.querySelector("textarea")
        if (location.pathname === "/0") {
          draft.value = "Synthetic local draft"
          draft.dispatchEvent(new InputEvent("input", { bubbles: true }))
        }
        function beat() {
          if (location.pathname !== "/0" || draft.value === "Synthetic local draft")
            fetch("/heartbeat" + location.pathname)
        }
        beat()
        setInterval(beat, 30000)
        </script>""")


def run(app, seconds, report):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != "dev.hangar.mac.fixture" or seconds <= 0:
        raise ValueError("Select a --fixture build and a positive test duration.")
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), Page) as server:
        server.loads, server.beats = Counter(), {}
        threading.Thread(target=server.serve_forever, daemon=True).start()
        cfg = fixture(server.server_port, 4)
        cfg["services"][4]["keepRunning"] = True
        for i in range(5, 16):
            identifier = "fixture-" + str(i)
            aid = "a" + str(i)
            cfg["accounts"].append(dict(id=aid, label=aid, provider="custom", partition="persist:" + aid))
            cfg["services"].append(dict(cfg["services"][3], id=identifier, accountId=aid, name="Fixture " + str(i),
                                        url=f"http://127.0.0.1:{server.server_port}/{i}", hibernate=i != 5))
            cfg["workspaces"][0]["items"].append(dict(kind="service", id=identifier))
        directory = home / "Library/Application Support/Hangar Native"
        directory.mkdir(parents=True)
        (home/"test.json").write_text(json.dumps(cfg))
        subprocess.run([CONTRACT, app/"Contents/Resources/catalog.json", home/"test.json", directory/"workspace.json"],
                       check=True)
        report.parent.mkdir(parents=True, exist_ok=True)
        output = {"duration_target_s": seconds, "connections": 16, "panes": 4, "samples": [], "complete": False}
        proc, sock = start(app, home, directory, background=True)
        try:
            print("Control ready, awaiting four documents and one background connection", flush=True)
            wait(lambda: all(i in server.beats for i in range(5)), proc, "four panes and Keep running", seconds=45)
            print("Foreground and background ready", flush=True)
            for i in range(5, 16):
                packet(sock, dict(type="focus-service", serviceId="fixture-"+str(i)))
                wait(lambda: i in server.beats, proc, "load page "+str(i), seconds=15)
                time.sleep(.15)
            assert len(server.loads) == 16
            started = time.monotonic()
            previous, prior_time = {}, started
            iteration = 0
            while True:
                now = time.monotonic()
                elapsed = now-started
                if proc.poll() is not None:
                    raise RuntimeError(f"Fixture exited at {elapsed:.1f}s with return code {proc.returncode}")
                state = packet(sock)
                if state is None:
                    raise RuntimeError(f"Control unavailable at {elapsed:.1f}s, socket exists={sock.exists()}")
                assert len(state["services"]) == 16, "Truncated control state"
                awake = [i for i, s in enumerate(state["services"]) if not s["sleeping"]]
                protected = {0, 1, 2, 3, 4, 5, 15}
                assert protected.issubset(awake), ("Sleeping protected page", awake)
                assert all(server.loads[i] == 1 for i in protected), "Protected document recreated"
                if elapsed > 60:
                    assert len(awake) <= 11, ("Cache did not settle", awake)
                if elapsed > 1900:
                    assert set(awake) == protected, ("Idle expiration did not settle", awake)
                attempts = state["services"][0].get("sleepAttempts")
                if attempts is not None:
                    assert attempts <= 2 + int(elapsed / 30), ("Draft scanned too often", attempts)
                    if elapsed > 1900:
                        assert attempts >= 2, "Stopped rechecking the idle draft"
                rss, cpu = process_sample(proc.pid)
                pct = sum(max(0, n-previous.get(pid, n)) for pid, n in cpu.items())*100/max(.01, now-prior_time)
                previous, prior_time = cpu, now
                row = dict(elapsed_s=round(elapsed, 1), rss_mib=round(rss/1024, 1),
                           footprint_mib=footprint_pids(cpu), processes=len(cpu), awake=awake,
                           oldest_heartbeat_s=round(max(now-server.beats[i] for i in protected), 1),
                           cpu_pct=round(pct, 2) if iteration else None,
                           draft_sleep_attempts=attempts)
                output["samples"].append(row)
                report.write_text(json.dumps(output, indent=2))
                if iteration % 10 == 0 or elapsed >= seconds:
                    print(json.dumps(row), flush=True)
                if elapsed >= seconds:
                    break
                # Exercise live layout without raising the test window over another app.
                if iteration and iteration % 15 == 0:
                    old = state["focusedServiceId"]
                    packet(sock, dict(type="cycle-pane", delta=1))
                    wait(lambda: packet(sock)["focusedServiceId"] != old, proc, "keyboard focus cycle")
                iteration += 1
                time.sleep(min(seconds-elapsed, 60 if seconds >= 3600 else 5))
            assert max(now-server.beats[i] for i in protected) < 240, "Missing final draft or page heartbeat"
            if attempts is not None:
                reply = packet(sock, dict(type="sleep-service", serviceId="fixture-0"), error=True)
                assert "draft" in reply["error"]
                edited = packet(sock)["services"][0]
                assert edited["sleepAttempts"] > attempts and not edited["sleeping"]
                output["manual_draft_check"] = True
            output["loads"] = dict(server.loads)
        except BaseException as error:
            output["failure"] = type(error).__name__
            output["exit_code"] = proc.poll()
            output["socket_exists"] = sock.exists()
            report.write_text(json.dumps(output, indent=2))
            state = packet(sock) if proc.poll() is None else None
            local_log = home/"application.log"
            if local_log.exists(): print(local_log.read_text(errors="replace")[-750:])
            print("Local loads", dict(server.loads), "statuses", [
                (s["id"], s.get("pageState"), s.get("responseCode"))
                for s in (state or {}).get("services", []) if not s["sleeping"]
            ], flush=True)
            raise
        finally:
            stop(app, proc)
            server.shutdown()
        output["complete"] = True
        report.write_text(json.dumps(output, indent=2))
        print("Endurance, cache limits, draft, Keep running, disabled hibernation and graceful quit passed.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=NATIVE)
    parser.add_argument("--seconds", type=int, default=8*3600)
    parser.add_argument("--report", type=Path, required=True)
    options = parser.parse_args()
    run(options.app.resolve(), options.seconds, options.report)
