"""Exercise Google Workspace federation locally. No business domains, accounts or third-party traffic."""
import json
import os
import plistlib
import threading
from urllib.parse import parse_qs, urlsplit

from catalog_pages import catalog, install_fixture, start, stop
from workflows import Pages, fixture_tls
from workspace import FixtureServer, NATIVE, packet, temporary_home, wait

TENANT = "fictional-organization.okta.com"
ACCOUNTS = "accounts.google.com"
MAIL = "mail.google.com"
CALENDAR = "calendar.google.com"
LEGACY = "www.google.com"


class SignInSite(Pages):
    # Only opaque, synthetic markers reach this handler. All origins terminate on loopback.
    def send_page(self, body, cookie=None):
        data = ("<!doctype html><meta charset=utf-8><title>Local account test</title>" + body).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        if cookie:
            self.send_header("Set-Cookie", cookie + "; Secure; Path=/; SameSite=None; HttpOnly")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def redirect(self, dest, cookie=None, *, status=302):
        self.send_response(status)
        self.send_header("Location", dest)
        if cookie:
            self.send_header("Set-Cookie", cookie + "; Secure; Path=/; SameSite=None; HttpOnly")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def jump(self, dest, cookie=None):
        self.send_page(f'<a href="{dest}">Next</a><script>setTimeout(() => document.querySelector("a").click(), 120)</script>', cookie)

    def submit(self, dest, cookie=None):
        body = f'<form method="POST" action="{dest}"><input name="marker" value="local"></form>'
        self.send_page(body + '<script>setTimeout(() => document.forms[0].submit(), 120)</script>', cookie)

    def do_GET(self):
        self.route(False)

    def do_POST(self):
        if self.rfile.read(min(1024, int(self.headers.get("Content-Length", "0")))) != b"marker=local":
            self.server.errors.append("lost the synthetic form body")
            return self.send_error(400)
        self.route(True)

    def route(self, posted):
        host = self.headers["Host"].split(":")[0]
        path = urlsplit(self.path).path
        if path == "/favicon.ico":
            return self.send_error(404)
        case = self.server.case
        cookies = self.headers.get("Cookie", "")
        google_session = f"fixtureGoogle={case}; Domain=google.com"
        if host == ACCOUNTS and path == "/ServiceLogin":
            if parse_qs(urlsplit(self.path).query).get("service") == ["cl"]:
                return self.jump(f"https://{CALENDAR}/calendar/r")
            if "fixtureGoogle=" in cookies or "fixtureInProgress=" in cookies:
                self.server.errors.append("a new Google store inherited an earlier login")
            self.server.steps.append("start")
            if case == "popup":
                return self.send_page(f"""
                    <button id="synthetic-workspace-case" style="width:160px;height:50px"
                      onclick="this.disabled=true; window.open('https://{TENANT}/app/google/work/sso/saml', 'account', 'width=580,height=480')">
                      Verify
                    </button>""", f"fixtureInProgress={case}; Domain=google.com")
            if case == "redirect":
                return self.jump(f"https://{ACCOUNTS}/redirect-to-tenant", f"fixtureInProgress={case}; Domain=google.com")
            action = self.jump if case == "first" else self.submit
            action(f"https://{TENANT}/app/google/fixture/sso/saml?SAMLRequest=synthetic",
                   f"fixtureInProgress={case}; Domain=google.com")
        elif host == ACCOUNTS and path == "/redirect-to-tenant" and case == "redirect":
            self.redirect(f"https://{TENANT}/app/google/fixture/sso/saml?SAMLRequest=synthetic")
        elif host == TENANT and path.startswith("/app/google/"):
            if posted != (case == "second") or "fixtureTenant=" in cookies:
                self.server.errors.append("wrong method or identity store")
            self.server.steps.append("provider")
            advance = self.redirect if case == "redirect" else self.jump
            advance(f"https://{TENANT}/login/verify", "fixtureTenant=" + case)
        elif host == TENANT and path == "/login/verify":
            if "fixtureTenant=" + case not in cookies:
                self.server.errors.append("lost provider context")
            self.server.steps.append("verify")
            callback = {
                "first": f"https://{LEGACY}/a/example.test/acs",
                "redirect": f"https://{LEGACY}/acs",
            }.get(case, f"https://{ACCOUNTS}/samlrp/acs")
            self.submit(callback)
        elif (host, path) in {(LEGACY, "/a/example.test/acs"), (LEGACY, "/acs"), (ACCOUNTS, "/samlrp/acs")}:
            if not posted or "fixtureInProgress=" + case not in cookies:
                self.server.errors.append("lost Google request context on return")
            self.server.steps.append("callback")
            if case == "popup":
                return self.send_page(f"""<script>
                    if (opener) {{ opener.location.href = 'https://{MAIL}/mail/'; window.close() }}
                    </script>""", google_session)
            finish = self.redirect if case == "redirect" else self.jump
            finish(f"https://{MAIL}/mail/", google_session)
        elif host in (MAIL, CALENDAR):
            if "fixtureGoogle=" + case not in cookies:
                self.server.errors.append("wrong Google session on the product page")
            self.server.steps.append("gmail" if host == MAIL else "calendar")
            self.send_page("<main>Signed in to the synthetic site.</main>")
        else:
            self.send_error(404)


def run(app):
    if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("This test requires a disposable fixture")
    index = {entry["id"]: entry for entry in catalog(app)}
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), SignInSite) as server:
        entries = [index["gmail"], index["gcal"]] + [index["gmail"]] * 3
        folder = install_fixture(app, home, entries, server.server_port)
        stores = json.loads(json.loads((folder/"workspace.json").read_text())["workspace"])["stores"]
        server.hosts = [TENANT, ACCOUNTS, MAIL, CALENDAR, LEGACY]
        server.tls = fixture_tls(home, folder, stores.values(), server.hosts)
        server.steps, server.errors, server.case = [], [], "first"
        threading.Thread(target=server.serve_forever, daemon=True).start()
        # Suppress default-browser handoff in the event of a routing regression.
        os.environ.update(HANGAR_PUBLIC_CHECK="1", HANGAR_WORKSPACE_FIXTURE="1")
        proc, sock = start(app, home, folder, background=True)
        try:
            def expect(sequence):
                try:
                    wait(lambda: len(server.steps) >= len(sequence), proc, "workspace login", seconds=12)
                finally:
                    print("Local steps", server.case, server.steps, "issues", server.errors, flush=True)
                assert not server.errors and server.steps == sequence
            steps = ["start", "provider", "verify", "callback", "gmail"]
            expect(steps)
            packet(sock, dict(type="focus-service", serviceId="fixture-1"))
            expect([*steps, "calendar"])
            server.steps, server.case = [], "second"
            packet(sock, dict(type="focus-service", serviceId="fixture-2"))
            expect(steps)
            server.steps, server.case = [], "redirect"
            packet(sock, dict(type="focus-service", serviceId="fixture-3"))
            expect(steps)
            server.steps, server.case = [], "popup"
            packet(sock, dict(type="focus-service", serviceId="fixture-4"))
            expect(steps)
        finally:
            stop(app, proc)
            server.shutdown()
    print("Workspace federation passed GET, POST, redirects, popup opener, three callbacks, shared Calendar and account isolation.")


if __name__ == "__main__":
    run(NATIVE)
