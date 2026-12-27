"""Exercise X recovery with interrupted responses and a background Gmail draft, entirely on loopback."""
import json
import os
import subprocess
import threading
import time
from urllib.parse import urlsplit

from add_connections import window_action
from catalog_pages import LocalPage, catalog, install_fixture
from workflows import fixture_tls
from workspace import BUILD, FixtureServer, packet, temporary_home, wait


class TransportSite(LocalPage):
    def do_GET(self):
        host = self.headers.get("Host", "").split(":")[0]
        path = urlsplit(self.path).path
        mode = self.server.mode
        if host == "accounts.google.com" or path == "/favicon.ico":
            return super().do_GET()
        if host == "mail.google.com" and path == "/draft-intact":
            self.server.drafts += 1
            self.send_response(204)
            self.end_headers()
            return
        if host == "x.com" and path in ("/edited", "/cleared"):
            self.server.edits[path] += 1
            self.send_response(200 if self.server.clear else 204)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return
        if host == "mail.google.com":
            self.server.gmail += 1
            data = b"""<!doctype html><textarea></textarea><script>
              const input = document.querySelector("textarea");
              input.value = "Unsent test draft";
              input.dispatchEvent(new InputEvent("input", {bubbles:true}));
              const report = () => input.value === "Unsent test draft" && fetch("/draft-intact");
              report(); document.addEventListener("visibilitychange", report);
              setInterval(report, 1000);
            </script>"""
        elif host == "x.com" and path == "/home":
            self.server.xloads += 1
            if mode == "drop":
                self.close_connection = True
                return
            if mode == "delay":
                self.server.release.wait(45)
                return
            data = b"<!doctype html><main>Local connection</main>"
            if mode.startswith("draft"):
                data = b"""<!doctype html><main data-testid="errorPage">Try again</main>
                    <textarea></textarea><script>
                    const post = document.querySelector("textarea");
                    function set(text) {
                      post.value = text;
                      post.dispatchEvent(new InputEvent("input", {bubbles:true}));
                    }
                    set("Unsent local post");
                    const timer = setInterval(async () => {
                      if (post.value !== "Unsent local post") return;
                      if ((await fetch("/edited")).status === 200) {
                        clearInterval(timer);
                        set("");
                        fetch("/cleared");
                      }
                    }, 250);
                    </script>""" + b" " * 4096
            if mode == "recover":
                self.server.markers.append(self.headers.get("Cookie", "") == "fixture=online")
        else:
            self.send_error(403)
            return
        self.send_response(503 if host == "x.com" and mode == "draft-http" else 200)
        if host == "x.com" and mode == "first":
            self.send_header("Set-Cookie", "fixture=online; Path=/; Secure; HttpOnly; Max-Age=86400")
        truncated = host == "x.com" and mode in ("truncate", "draft-truncate")
        stalled = host == "x.com" and mode == "draft-stall"
        self.send_header("Content-Length", str(len(data) + (400 if truncated or stalled else 0)))
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)
        if stalled:
            self.wfile.flush()
            if not self.server.finish.wait(90):
                self.server.stall_expired = True
                return
            self.wfile.write(b" " * 400)
        if truncated and mode == "draft-truncate":
            self.wfile.flush()
            self.server.disconnect.wait(12)


def run():
    app = BUILD / "placement-contract/Hangar.app"
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), TransportSite) as server:
        entries = catalog(app)[:3]
        assert [e["id"] for e in entries] == ["gmail", "gcal", "x"]
        folder = install_fixture(app, home, entries, server.server_port)
        sock = folder / "control.sock"
        stores = json.loads(json.loads((folder / "workspace.json").read_text())["workspace"])["stores"]
        server.hosts = ["mail.google.com", "calendar.google.com", "x.com", "accounts.google.com"]
        server.failure_host, server.fail = None, 0
        server.drafts, server.gmail, server.markers = 0, 0, []
        server.xloads, server.clear, server.edits = 0, False, {"/edited": 0, "/cleared": 0}
        server.release, server.mode = threading.Event(), "delay"
        server.finish, server.disconnect = threading.Event(), threading.Event()
        server.stall_expired = False
        trusted = server.tls = fixture_tls(home, folder, stores.values(), server.hosts)
        untrusted = fixture_tls(home, folder, [], server.hosts)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        env = dict(os.environ, CFFIXED_USER_HOME=str(home), WORKFLOW_INPUT="1",
                   WORKFLOW_TEST_BROWSER_HANDOFF="1", PLACEMENT_OUTPUT=str(home), PLACEMENT_MODE="standard")
        with (home / "driver.log").open("wb") as log:
            proc = subprocess.Popen([app / "Contents/MacOS/Hangar"], env=env, stdout=log, stderr=log)

        def page():
            state = packet(sock)
            assert state["focusedServiceId"] == "fixture-2" and len(state["services"]) == 3
            return state["services"][2]

        def expect(status, timeout=10):
            try:
                wait(lambda: page().get("pageState") == status, proc, server.mode + " " + status, seconds=timeout)
                time.sleep(.35)  # A later completion must not mask a failed load.
                assert page().get("pageState") == status
            except (AssertionError, RuntimeError):
                if proc.poll() is None:
                    print("Unexpected status", server.mode, page().get("pageState"), page().get("responseCode"))
                raise

        def late_response():
            # Force the intermittent OnLoadEnd after an error or StopLoad.
            # No new page loaded, so the original recovery action must stay.
            before = page()
            window_action(home, proc, "simulate-late-x-result")
            after = page()
            assert after["replies"] == before["replies"] + 1 and after["commits"] == before["commits"]
            assert after.get("responseCode") == before.get("responseCode") and after["pageState"] == before["pageState"], (
                "A late status hid recovery", server.mode, before["pageState"], after["pageState"])
            assert window_action(home, proc, "control connection-retry") == "enabled"

        def retry(mode):
            wait(lambda: window_action(home, proc, "control connection-retry") == "enabled", proc, "Retry button")
            server.mode, server.tls = mode, trusted
            window_action(home, proc, "activate connection-retry")
            expect("loaded")
            assert page()["responseCode"] == 200

        try:
            wait(lambda: packet(sock) and server.drafts, proc, "initial draft")
            packet(sock, dict(type="show-window"))
            window_action(home, proc, "prepare")
            packet(sock, dict(type="focus-service", serviceId="fixture-2"))
            expect("slow", timeout=32)
            retry("first")
            server.release.set()
            print("Slow response and Retry passed", flush=True)
            for mode in ("drop", "untrusted", "truncate"):
                server.mode = mode
                server.tls = untrusted if mode == "untrusted" else trusted
                packet(sock, dict(type="reload-service", serviceId="fixture-2"))
                expect("network-error")
                code = page()["responseCode"]
                assert code < 0 and (mode != "untrusted" or -299 <= code <= -200)
                if mode in ("drop", "untrusted"):
                    assert window_action(home, proc, "control connection-dismiss") == "absent"
                if mode == "truncate":
                    late_response()
                before = len(server.markers)
                retry("recover")
                assert len(server.markers) == before + 1 and all(server.markers)
                print(mode, code, "recovered with original X profile", flush=True)
            for mode, status in [("draft-site", "site-error"), ("draft-http", "http-error"),
                                 ("draft-stall", "slow"), ("draft-truncate", "network-error")]:
                server.mode, server.clear = mode, False
                edited, cleared = server.edits["/edited"], server.edits["/cleared"]
                packet(sock, dict(type="reload-service", serviceId="fixture-2"))
                if mode == "draft-truncate":
                    wait(lambda: server.edits["/edited"] > edited, proc, "draft before truncation", seconds=7)
                    server.disconnect.set()
                expect(status, timeout=30)
                edited = server.edits["/edited"]
                wait(lambda: server.edits["/edited"] > edited, proc, mode + " draft creation", seconds=8)
                assert window_action(home, proc, "control connection-dismiss") == "enabled", mode
                loads = server.xloads
                window_action(home, proc, "activate connection-retry")
                time.sleep(2.2)  # Longer than the bounded unload inspection.
                assert server.xloads == loads, "Retry discarded a draft during " + mode
                assert not server.stall_expired, "The stalled fixture self-terminated"
                observed = page()
                assert observed.get("pageState") == status, (mode, {key: observed.get(key) for key in
                    ("pageState", "responseCode", "commits", "replies", "loading")})
                if mode in ("draft-stall", "draft-truncate"):
                    late_response()
                server.clear = True
                wait(lambda: server.edits["/cleared"] > cleared, proc, "clear fixture draft", seconds=8)
                if mode == "draft-truncate":
                    # No draft remains, but an interrupted document still
                    # cannot grant normal permission to sleep.
                    reply = packet(sock, dict(type="sleep-service", serviceId="fixture-2"), error=True)
                    assert reply["type"] == "error" and not page()["sleeping"]
                retry("recover")
                assert server.xloads == loads + 1 and all(server.markers)
                if mode == "draft-stall":
                    server.finish.set()
                print(mode, "retained unsent post and allowed Retry once cleared", flush=True)
            before = server.drafts
            packet(sock, dict(type="focus-service", serviceId="fixture-0"))
            wait(lambda: server.drafts > before, proc, "draft after switching back", seconds=12)
            assert server.gmail == 1 and not (home / "browser-handoff").exists()
            print("Original Gmail draft intact. No external browser handoff.", flush=True)
        except (RuntimeError, AssertionError):
            # The disposable home is removed on exit. Keep just the driver
            # failure and window state, never browser output or page content.
            for line in (home / "driver.log").read_text(errors="replace").splitlines():
                if line.startswith("PLACEMENT FAILURE:"):
                    print(server.mode, line.partition(" among ")[0][:240], flush=True)
            raise
        finally:
            server.release.set()
            server.finish.set()
            server.disconnect.set()
            if proc.poll() is None:
                proc.terminate()
                proc.wait(10)
            server.shutdown()


if __name__ == "__main__":
    run()
