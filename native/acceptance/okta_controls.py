"""Check the visible, accessible sign-in actions with native app launching compiled out."""
import argparse
import json
import os
import plistlib
import threading
from unittest.mock import patch
from urllib.parse import urlsplit

from add_connections import window_action
from catalog_pages import catalog, install_fixture, start, stop
from okta_verify import VerifySite, start_sign_in_sites
from workflows import fixture_tls
from workspace import BUILD, FixtureServer, packet, temporary_home, wait
from workspace_sso import ACCOUNTS, MAIL, TENANT, SignInSite


class SignInControls(SignInSite):
    def route(self, posted):
        host = self.headers["Host"].split(":")[0]
        path = urlsplit(self.path).path
        if host == TENANT and path == "/login/verify" and self.server.blocked:
            return self.redirect(f"https://{TENANT}/login/verify-click/loopback-reset")
        if host == TENANT and path in ("/login/verify", "/login/verify-click/loopback-reset"):
            self.server.steps.append("verify")
            return self.send_page(f"""
                <h1>Test verification</h1>
                <form method="POST" action="https://{ACCOUNTS}/samlrp/acs">
                  <input type="hidden" name="marker" value="local">
                </form>
                <script>
                const timer = setInterval(async () => {{
                  if ((await fetch('/answer')).status === 200) {{
                    clearInterval(timer); document.forms[0].submit();
                  }}
                }}, 200)
                </script>""")
        if host == TENANT and path == "/answer":
            self.send_response(200 if self.server.finished else 202)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return
        super().route(posted)


def run(theme, blocked, system_focus):
    app = BUILD / "placement-contract/Hangar.app"
    if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("Build the disposable window fixture first")
    index = {entry["id"]: entry for entry in catalog(app)}
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), SignInControls) as server:
        entries = [index["gmail"], index["gcal"], index["gmail"]]
        folder = install_fixture(app, home, entries, server.server_port)
        saved = folder / "workspace.json"
        data = json.loads(saved.read_text())
        workspace = json.loads(data["workspace"])
        workspace["config"]["preferences"]["appearance"] = dict(theme=theme)
        data["workspace"] = json.dumps(workspace)
        saved.write_text(json.dumps(data))
        server.hosts = [TENANT, ACCOUNTS, MAIL]
        server.tls = fixture_tls(home, folder, workspace["stores"].values(), server.hosts)
        server.steps, server.errors, server.case, server.finished = [], [], "first", False
        server.blocked = blocked
        threading.Thread(target=server.serve_forever, daemon=True).start()
        # In the prior-block test, reset must wait for the actual button press.
        os.environ.update(HANGAR_SIGNIN_WINDOW_TEST="0" if system_focus else "1",
                          HANGAR_PUBLIC_CHECK="0" if blocked else "1",
                          WORKFLOW_INPUT="1", WORKFLOW_TEST_BROWSER_HANDOFF="1", HANGAR_WORKSPACE_FIXTURE="1",
                          PLACEMENT_OUTPUT=str(home), PLACEMENT_MODE="standard")
        proc, sock = start(app, home, folder)
        try:
            def control(name):
                return window_action(home, proc, "control " + name)
            wait(lambda: "verify" in server.steps, proc, "Okta page")
            wait(lambda: control("sign-in-okta-verify") == "enabled", proc, "Open Okta Verify action", 8)
            assert control("sign-in-browser") == "absent"
            assert control("sign-in-reset-fastpass") == ("enabled" if blocked else "absent")

            def auth_state():
                return packet(sock)["services"][0]

            assert auth_state()["pageState"] == "sign-in"
            if "verification" not in auth_state() or not auth_state()["oktaSignIn"]:
                raise RuntimeError("The Swift test app must have actual app launching compiled out.")
            assert auth_state()["verification"] == []
            action = "activate sign-in-reset-fastpass" if blocked else "activate sign-in-okta-verify"
            if system_focus:
                window_action(home, proc, "prepare")
            else:
                assert window_action(home, proc, "sign-in-window-state") == "inactive"
                window_action(home, proc, action)
                assert auth_state()["verification"] == [] and auth_state()["fastPassBlocked"] == blocked
                window_action(home, proc, "focus-test-sign-in")
            wait(lambda: window_action(home, proc, "sign-in-window-state") == "ready",
                 proc, "active sign-in window (use an unlocked desktop for --system-focus)", 8)
            window_action(home, proc, action)
            if blocked:
                wait(lambda: not auth_state()["fastPassBlocked"], proc, "cleared block", 3)
                assert control("sign-in-reset-fastpass") == "absent"
                assert auth_state()["verification"] == []
            else:
                wait(lambda: auth_state()["verification"] == ["start"], proc, "simulated app start", 3)
            assert server.steps == ["start", "provider", "verify"]
            assert auth_state()["pageState"] == "sign-in"
            server.finished = True
            wait(lambda: packet(sock)["services"][0]["pageState"] == "loaded", proc, "return to inbox")
            wait(lambda: control("sign-in-okta-verify") == "absent", proc, "clear verification controls", 6)
            assert not (home / "browser-handoff").exists() and not server.errors
            assert server.steps == ["start", "provider", "verify", "callback", "gmail"]
            assert control("sign-in-reset-fastpass") == "absent"
            focus = "system focus" if system_focus else "simulated background and foreground"
            print("Passed", theme, "Okta actions with", focus, "prior block", blocked, flush=True)
        finally:
            stop(app, proc)
            server.shutdown()


def saved_block_recovery():
    """An old Block survives relaunch. Only a new decision allows the local request."""
    app = BUILD / "placement-contract/Hangar.app"
    if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("Use only the disposable window fixture")
    index = {entry["id"]: entry for entry in catalog(app)}
    with temporary_home(False) as home, patch.dict(os.environ), \
            FixtureServer(("127.0.0.1", 0), VerifySite) as server, \
            FixtureServer(("127.0.0.1", 0), VerifySite) as issuer:
        entries = [index["gmail"], index["gcal"], index["gmail"]]
        folder = install_fixture(app, home, entries, server.server_port)
        original = json.loads(json.loads((folder / "workspace.json").read_bytes())["workspace"])["stores"]
        server.hosts = [TENANT, ACCOUNTS, MAIL]
        server.tls = fixture_tls(home, folder, original.values(), server.hosts)
        start_sign_in_sites(server, issuer)
        os.environ.update(HANGAR_SIGNIN_WINDOW_TEST="1", WORKFLOW_INPUT="1", WORKFLOW_TEST_BROWSER_HANDOFF="1",
                          PLACEMENT_OUTPUT=str(home), PLACEMENT_MODE="standard")
        try:
            # Only the first launch seeds Block. Disable the fixture's automatic
            # reset there so Chromium saves the decision when the app quits.
            for first in (True, False):
                server.case = "loopback-reset" if first else "loopback"
                os.environ["HANGAR_PUBLIC_CHECK"] = "0" if first else "1"
                server.steps, server.errors, server.actions = [], [], []
                server.contacts, server.direct, server.finished = 0, False, False
                proc, sock = start(app, home, folder, background=True)
                try:
                    def state():
                        return packet(sock)["services"][0]
                    wait(lambda: "/contact-failed" in server.actions, proc, "blocked local request", 12)
                    assert server.direct and not server.errors and server.contacts == 0
                    assert state()["oktaSignIn"] and state()["fastPassBlocked"] and state()["verification"] == []
                    if first:
                        continue
                    assert window_action(home, proc, "control sign-in-reset-fastpass") == "enabled"
                    window_action(home, proc, "focus-test-sign-in")
                    window_action(home, proc, "activate sign-in-reset-fastpass")
                    wait(lambda: not state()["fastPassBlocked"], proc, "reset saved Block", 4)
                    assert state()["verification"] == [] and server.contacts == 0
                    packet(sock, dict(type="reload-service", serviceId="fixture-0"))
                    wait(lambda: "/contact-ok" in server.actions, proc, "new consent after reload", 8)
                    assert state()["verification"] == ["loopback"] and server.contacts == 1
                    assert server.steps == ["start", "provider", "verify", "verify"]
                    server.finished = True
                    wait(lambda: state()["pageState"] == "loaded" and state()["host"] == MAIL,
                         proc, "return to Gmail after provider approval", 8)
                    assert server.steps[-2:] == ["callback", "gmail"] and not server.errors
                    assert not state()["oktaSignIn"] and not (home / "browser-handoff").exists()
                finally:
                    stop(app, proc)
            assert json.loads(json.loads((folder / "workspace.json").read_bytes())["workspace"])["stores"] == original
            print("Passed saved FastPass block, cold restart, Reset, reload, new consent and Gmail return.", flush=True)
        finally:
            server.shutdown()
            issuer.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--system-focus", action="store_true", help="Require a real key window on an unlocked Mac")
    args = parser.parse_args()
    for appearance in ("light", "dark"):
        for previously_blocked in (False, True):
            run(appearance, previously_blocked, args.system_focus)
    if not args.system_focus:
        saved_block_recovery()
