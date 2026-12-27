"""End-to-end synthetic FastPass through the packaged Chromium callbacks.

All sign-in origins and the fake desktop service terminate on loopback. The
fixture compiles out NSWorkspace launch. Nothing contacts an actual account.
"""
import json
import os
import plistlib
import sys
import threading
import time
from urllib.parse import urlsplit

from catalog_pages import catalog, install_fixture, start, stop
from workflows import fixture_tls
from workspace import FixtureServer, NATIVE, packet, temporary_home, wait
from workspace_sso import ACCOUNTS, MAIL, TENANT, SignInSite

OTHER = "unrelated.example.test"
LINK = "com-okta-authenticator:/deviceChallenge?challengeRequest="
OPEN = ["prompt", "open"]
EXPECTED = {
    "click": OPEN, "authority": OPEN, "duplicate": OPEN, "script": OPEN, "frame": OPEN, "app-popup": OPEN, "delayed": OPEN,
    "initial-redirect": OPEN, "issuer-popup": OPEN, "cancel": ["cancel"], "retry": ["cancel", *OPEN],
    "stale": ["prompt", "invalidated"], "other-frame": [], "enroll": [], "loopback": ["loopback"],
    "loopback-cancel": ["cancel"], "loopback-reset": ["reset", "loopback"],
    "loopback-silent": ["loopback"], "loopback-again": ["loopback"],
    "loopback-fallback": ["loopback", *OPEN],
}


class VerifySite(SignInSite):
    def route(self, posted):
        host = self.headers["Host"].split(":")[0]
        if hasattr(self.server, "shared"):
            if host != TENANT:
                return self.send_error(403)
            self.server = self.server.shared
            self.server.direct = True
        path = urlsplit(self.path).path
        case = self.server.case
        if host == "127.0.0.1" and path == "/local-app":
            if self.headers.get("Origin") != "https://" + TENANT:
                return self.send_error(403)
            self.server.contacts += 1
            # The local service can be slow to start even after the site
            # receives permission. Exercise a retry and a separate app prompt.
            unavailable = case in ("loopback-fallback", "loopback-again") and self.server.contacts == 1
            self.send_response(503 if unavailable else 204)
            self.send_header("Access-Control-Allow-Origin", "https://" + TENANT)
            self.end_headers()
            return
        if host == ACCOUNTS and path == "/ServiceLogin":
            if "fixtureGoogle=" in self.headers.get("Cookie", ""):
                self.server.errors.append("session leaked between test accounts")
            self.server.steps.append("start")
            target = f"https://{TENANT}/app/google/fixture/sso/saml"
            cookie = f"fixtureInProgress={case}; Domain=google.com"
            if case == "initial-redirect":
                return self.redirect(target, cookie)
            if case == "issuer-popup":
                return self.send_page(f"""<button id="synthetic-workspace-case" style="width:160px;height:50px"
                    onclick="this.disabled=true; window.open('{target}','account','width=580,height=480')">
                    Continue</button>""", cookie)
            return self.jump(target, cookie)
        if host == TENANT and path.startswith("/app/google/"):
            self.server.steps.append("provider")
            return self.jump(f"https://{TENANT}/login/verify-click/{case}", f"fixtureTenant={case}")
        if host == TENANT and path == "/answer":
            self.send_response(200 if self.server.finished else 202)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            return
        if host in (TENANT, OTHER) and path in ("/action", "/again", "/contact-failed", "/contact-ok"):
            self.server.actions.append(path)
            self.send_response(204)
            self.end_headers()
            return
        if host == OTHER and path == "/embedded":
            return self.send_page(f"""<meta name="referrer" content="no-referrer">
                <button style="width:160px;height:55px"
                    onclick="fetch('/action'); location.href='{LINK}synthetic'">Continue</button>""")
        if host == TENANT and path.startswith("/login/verify-click/"):
            if "fixtureTenant=" + case not in self.headers.get("Cookie", ""):
                self.server.errors.append("verification missing provider context")
            self.server.steps.append("verify")
            link = LINK + "synthetic"
            local = f"http://127.0.0.1:{self.server.server_port}/local-app"
            action = {
                "authority": "location.href='com-okta-authenticator://deviceChallenge?challengeRequest=synthetic'",
                "duplicate": (f"location.href='{link}'; setTimeout(()=>{{fetch('/again');"
                              f"location.href='{link}'}},160)"),
                "frame": f"let f=document.createElement('iframe'); f.src='{link}'; document.body.appendChild(f)",
                "app-popup": f"window.open('{link}','verify','width=480,height=460')",
                "delayed": f"const w=window.open('about:blank','verify'); setTimeout(()=>w.location.href='{link}',120)",
                "cancel": f"location.href='{LINK}cancel'",
                "retry": f"location.href='{LINK}cancel'; setTimeout(()=>location.href='{link}',1400)",
                "stale": f"location.href='{LINK}stale'",
                "enroll": "location.href='com-okta-authenticator:/enroll?challengeRequest=synthetic'",
            }.get(case, f"location.href='{link}'")
            if case.startswith("loopback"):
                action = f"""
                  (async () => {{
                    const connect = () => fetch('{local}', {{targetAddressSpace:'loopback'}});
                    try {{
                      let result = await connect();
                      if (result.status === 503) {{
                        await fetch('/contact-failed');
                        if ('{case}' === 'loopback-fallback') {{
                          location.href = '{link}';
                          return;
                        }}
                        result = await connect();
                      }}
                      await fetch(result.ok ? '/contact-ok' : '/contact-failed');
                    }} catch {{ await fetch('/contact-failed'); }}
                  }})()
                """
            button = '<button id="test" style="width:160px;height:55px">Use FastPass</button>'
            trigger = f"document.getElementById('test').onclick=()=>{{fetch('/action'); {action}}}"
            if case in ("script", "loopback-silent"):
                trigger = f"setTimeout(()=>{{fetch('/action');{action}}}, 130)"
            if case == "other-frame":
                button = f'<iframe width="240" height="90" src="https://{OTHER}/embedded"></iframe>'
                trigger = ""
            return self.send_page(f"""{button}
              <form method="POST" action="https://{ACCOUNTS}/samlrp/acs">
                <input type="hidden" name="marker" value="local">
              </form>
              <script>
                {trigger};
                const tick = setInterval(async () => {{
                  if ((await fetch('/answer')).status === 200) {{
                    clearInterval(tick); document.forms[0].submit();
                  }}
                }}, 160);
              </script>""")
        if (host, path) == (ACCOUNTS, "/samlrp/acs") and case == "issuer-popup":
            if not posted or "fixtureInProgress=" + case not in self.headers.get("Cookie", ""):
                self.server.errors.append("lost Google session in verification popup")
            self.server.steps.append("callback")
            return self.send_page(f"""<script>
                if (opener) {{ opener.location.href = 'https://{MAIL}/mail/'; window.close() }}
                </script>""", f"fixtureGoogle={case}; Domain=google.com")
        return super().route(posted)


def start_sign_in_sites(server, issuer):
    # Use a second, direct TLS port. The fixture marks only this endpoint
    # as public. The fake local app on the original port remains loopback.
    issuer.socket = server.tls.wrap_socket(issuer.socket, server_side=True)
    issuer.shared = server
    threading.Thread(target=issuer.serve_forever, daemon=True).start()
    threading.Thread(target=server.serve_forever, daemon=True).start()
    os.environ.update(HANGAR_PUBLIC_CHECK="1", HANGAR_WORKSPACE_FIXTURE="1",
                      HANGAR_WORKSPACE_TLS=str(issuer.server_port))


def run(app, cases):
    if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("A disposable fixture is required")
    index = {entry["id"]: entry for entry in catalog(app)}
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), VerifySite) as server, \
            FixtureServer(("127.0.0.1", 0), VerifySite) as issuer:
        entries = [index["gmail"], index["gcal"]] + [index["gmail"]] * max(1, len(cases) - 1)
        folder = install_fixture(app, home, entries, server.server_port)
        stores = json.loads(json.loads((folder / "workspace.json").read_text())["workspace"])["stores"]
        server.hosts = [TENANT, ACCOUNTS, MAIL, OTHER]
        server.tls = fixture_tls(home, folder, stores.values(), server.hosts)
        start_sign_in_sites(server, issuer)
        proc, sock = None, None
        try:
            for i, case in enumerate(cases):
                service = i + 1 if i else 0
                server.steps, server.errors, server.case, server.actions = [], [], case, []
                server.finished, server.contacts, server.direct = False, 0, False
                if not proc:
                    proc, sock = start(app, home, folder, background=True)
                else:
                    packet(sock, dict(type="focus-service", serviceId=f"fixture-{service}"))

                def state():
                    return packet(sock)["services"][service]

                try:
                    want = EXPECTED[case]
                    wait(lambda: "/action" in server.actions, proc, "fixture action", 10)
                    if case.startswith("loopback"):
                        assert server.direct, "Loopback prompt requires a direct TLS tenant"
                    if case != "issuer-popup":
                        wait(lambda: state()["oktaSignIn"], proc, "active sign-in", 3)
                    before_return = want[:1] if case == "stale" else want
                    if before_return:
                        wait(lambda: len(state()["verification"]) >= len(before_return), proc, "verification", 5)
                    else:
                        time.sleep(0.85)
                    if case == "duplicate":
                        wait(lambda: "/again" in server.actions, proc, "repeated request", 3)
                        time.sleep(0.3)
                    if case.startswith("loopback"):
                        answered = case not in ("loopback-cancel", "loopback-fallback")
                        final = "/contact-ok" if answered else "/contact-failed"
                        wait(lambda: final in server.actions, proc, "local result", 4)
                        assert not state()["fastPassBlocked"]
                        assert server.contacts == {"loopback-cancel": 0, "loopback-again": 2}.get(case, 1)
                        assert server.actions.count("/contact-ok") == int(answered)
                        assert server.actions.count("/contact-failed") == int(not answered or case == "loopback-again")
                    # A launch, a rejection or cancellation cannot sign anyone in.
                    # Only a separate provider response can complete this flow.
                    assert server.steps == ["start", "provider", "verify"]
                    assert state()["verification"] == before_return
                    server.finished = True
                    wait(lambda: server.steps[-1:] == ["gmail"], proc, "return to Gmail", 6)
                    wait(lambda: state()["pageState"] == "loaded", proc, "restored Google session", 4)
                    row = state()
                    assert server.steps == ["start", "provider", "verify", "callback", "gmail"]
                    assert not server.errors and row["verification"] == want and not row["oktaSignIn"]
                    assert row["host"] == MAIL and row["responseCode"] == 200 and not row.get("refusedHost")
                    assert "challengeRequest" not in json.dumps(row)
                    assert b"challengeRequest=" not in (home / "application.log").read_bytes(), "Verification URL in log"
                    assert b"challengeRequest=" not in (folder / "workspace.json").read_bytes(), "Verification URL in workspace"
                    print("Passed", case, want, "and same-profile return", flush=True)
                except BaseException:
                    row = state() if proc.poll() is None else {}
                    print(case, server.steps, server.actions, server.errors,
                          {k: row.get(k) for k in ("verification", "pageState", "host", "oktaSignIn", "fastPassBlocked")},
                          flush=True)
                    raise
        finally:
            if proc:
                stop(app, proc)
            server.shutdown()
            issuer.shutdown()


if __name__ == "__main__":
    run(NATIVE, sys.argv[1:] or list(EXPECTED))
