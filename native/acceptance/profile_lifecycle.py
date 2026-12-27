"""Exercise Google profile reuse, browser upgrades and deletion on an offline TLS fixture."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import threading
import uuid
from urllib.parse import parse_qs, urlsplit

from catalog_pages import catalog, install_fixture, start, stop
from workflows import Pages, fixture_tls
from workspace import BUILD, NATIVE, FixtureServer, packet, temporary_home, wait


class GoogleSite(Pages):
    def do_GET(self):
        host = self.headers.get("Host", "").split(":")[0]
        path = urlsplit(self.path).path
        if host not in self.server.hosts:
            self.send_error(403)
            return
        if host == "accounts.google.com" and path == "/ServiceLogin":
            target = parse_qs(urlsplit(self.path).query)["continue"][0]
            assert target in ("https://mail.google.com/mail/", "https://calendar.google.com/calendar/r")
            self.send_response(302)
            self.send_header("Location", target)
            self.end_headers()
            return
        if path == "/favicon.ico":
            self.send_response(204)
            self.end_headers()
            return
        if path == "/ready":
            self.server.seen[host] = "fixture=synthetic" in self.headers.get("Cookie", "")
            self.send_response(204)
            self.end_headers()
            return
        self.send_response(200)
        if self.server.first and host == "mail.google.com":
            self.send_header("Set-Cookie",
                             "fixture=synthetic; Domain=google.com; Path=/; Max-Age=86400; Secure; HttpOnly; SameSite=Lax")
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(b'<!doctype html><title>Profile test</title><script>fetch("/ready")</script>')


def run(app, previous_app=None):
    driver = BUILD / "placement-contract/Hangar.app/Contents/MacOS/Hangar"
    entries = {item["id"]: item for item in catalog(app)}
    selected = [entries[key] for key in ("gmail", "gcal", "x", "gdrive")]
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), GoogleSite) as server:
        (home / ".login-test").touch()
        folder = install_fixture(app, home, selected, server.server_port)
        directory = folder / "Chromium"

        def workspace():
            return json.loads(json.loads((folder / "workspace.json").read_text())["workspace"])

        stores = workspace()["stores"]
        server.hosts = [urlsplit(item["url"]).hostname for item in selected] + ["accounts.google.com"]
        server.first, server.seen = True, {}
        server.tls = fixture_tls(home, folder, stores.values(), server.hosts)
        threading.Thread(target=server.serve_forever, daemon=True).start()

        def step(action):
            subprocess.run([driver], check=True, timeout=12, env=dict(
                os.environ, CFFIXED_USER_HOME=str(home), PLACEMENT_OUTPUT=str(home),
                PLACEMENT_MODE="standard", PROFILE_TEST=action))

        # An older starter layout kept an unlabelled directory after removal.
        # A missing folder or a symlink must never be offered as that login.
        file = folder / "workspace.json"
        original = file.read_bytes()
        legacy = json.loads(original)
        previous = json.loads(legacy["workspace"])
        cfg = previous["config"]
        cfg["accounts"][0].update(id="studio", partition="persist:acct-studio")
        cfg["services"][0].update(id="probe-gmail-studio", accountId="studio")
        cfg["services"][1]["accountId"] = "studio"
        cfg["layouts"]["test"]["panes"][0]["serviceId"] = "probe-gmail-studio"
        cfg["workspaces"][0]["items"][0]["id"] = "probe-gmail-studio"
        previous["stores"]["studio"] = previous["stores"].pop("a0")
        previous["stores"]["personal"] = str(uuid.uuid4())
        missing = directory / previous["stores"]["personal"]
        legacy["workspace"] = json.dumps(previous)
        file.write_text(json.dumps(legacy))
        step("hidden")
        missing.symlink_to(directory / stores["a1"], target_is_directory=True)
        step("hidden")
        missing.unlink()
        missing.mkdir()
        step("legacy")
        missing.rmdir()
        file.write_bytes(original)

        def browser(check, bundle=app):
            server.seen.clear()
            proc, sock = start(bundle, home, folder)
            try:
                def visit(host, index=None):
                    if index is not None:
                        packet(sock, dict(type="focus-service", serviceId="fixture-" + str(index)))
                    # The first launch of a signed browser upgrade can wait
                    # for the user to respond to a normal Keychain dialog.
                    wait(lambda: host in server.seen, proc, host, seconds=90 if previous_app else 20)
                    return server.seen[host]
                check(visit)
            finally:
                stop(bundle, proc)

        def initial(visit):
            assert visit("mail.google.com", 0), "Fixture failed to establish a session"
            assert visit("calendar.google.com", 1), "Calendar did not share the first profile"
            assert not visit("drive.google.com", 3), "Drive used the wrong Google profile"
            visit("x.com", 2)

        if previous_app:
            print("Testing a disposable profile. Check macOS for any Hangar Keychain prompt.", flush=True)
        browser(initial, previous_app or app)
        server.first = False
        if previous_app:
            # The new engine must read the old store before Hangar detaches it.
            # Never restart the older engine on a newly migrated browser profile.
            browser(initial)
            print("Passed the browser upgrade with existing shared and isolated profiles.")
        step("remove")
        saved = workspace()["saved_logins"]
        assert len(saved) == 1 and saved[0]["store_id"] == stores["a0"]
        orphan = str(uuid.uuid4())
        (directory / orphan).mkdir()
        (folder / "unused-website-stores.json").write_text(json.dumps([*stores.values(), orphan]))
        browser(lambda visit: visit("x.com"))
        assert not (directory / orphan).exists()
        assert all((directory / store).exists() for store in stores.values())
        step("restore")

        def restored(visit):
            assert visit("mail.google.com"), "Google login did not survive detach, cleanup and restart"
            assert not visit("drive.google.com", 3), "Restoring Gmail connected the other profile"
            visit("x.com", 2)

        browser(restored)
        step("forget")
        assert (directory / stores["a0"]).exists(), "Deleted a browser store before restart"
        browser(lambda visit: visit("x.com"))
        assert not (directory / stores["a0"]).exists()
        assert all((directory / stores[key]).exists() for key in ("a1", "a2"))
        assert not workspace().get("saved_logins")
        server.shutdown()
    print("Passed Google sharing, profile separation, removal, cleanup, restoration and forgetting on restart.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--previous-app", type=Path, help="Seed the temporary profile with this older Hangar.app")
    run(NATIVE, parser.parse_args().previous_app)
