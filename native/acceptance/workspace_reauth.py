"""A saved Google profile can expire without signing out the other account."""
import json
import plistlib
from urllib.parse import parse_qs, urlsplit

from catalog_pages import catalog, install_fixture, start, stop
from okta_verify import OPEN, VerifySite, start_sign_in_sites
from workflows import fixture_tls
from workspace import FixtureServer, NATIVE, packet, temporary_home, wait
from workspace_sso import ACCOUNTS, CALENDAR, MAIL, TENANT


class ReturningAccount(VerifySite):
    def send_header(self, key, value):
        if key == "Set-Cookie":
            value += "; Max-Age=3600"
        super().send_header(key, value)

    def route(self, posted):
        url = urlsplit(self.path)
        host = self.headers["Host"].split(":")[0]
        if host == ACCOUNTS and url.path == "/ServiceLogin" and self.server.previous:
            # Compare only the fixed test markers in these disposable stores.
            if "fixtureGoogle=" + self.server.previous not in self.headers.get("Cookie", ""):
                self.server.errors.append("missing or crossed returning account")
                return self.send_error(409)
            if self.server.previous != self.server.case:
                self.server.steps.append("expired")
                return self.redirect(f"https://{TENANT}/app/google/fixture/sso/saml",
                                     f"fixtureInProgress={self.server.case}; Domain=google.com")
            self.server.steps.append("reuse")
            if parse_qs(url.query).get("service") == ["cl"]:
                return self.redirect(f"https://{CALENDAR}/calendar/r")
            return self.redirect(f"https://{MAIL}/mail/")
        super().route(posted)


def run(app, *, loopback):
    if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("Use a disposable fixture")
    catalog_index = {entry["id"]: entry for entry in catalog(app)}
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), ReturningAccount) as server, \
            FixtureServer(("127.0.0.1", 0), ReturningAccount) as issuer:
        entries = [catalog_index[key] for key in ("gmail", "gcal", "gmail")]
        folder = install_fixture(app, home, entries, server.server_port)
        def mappings():
            return json.loads(json.loads((folder / "workspace.json").read_text())["workspace"])["stores"]
        original = mappings()
        assert len(set(original.values())) == 2
        server.hosts = [TENANT, ACCOUNTS, MAIL, CALENDAR]
        server.tls = fixture_tls(home, folder, original.values(), server.hosts)
        server.errors = []
        start_sign_in_sites(server, issuer)
        proc, sock = None, None
        try:
            # Establish two profiles, expire just one and confirm both after
            # another cold launch. Calendar always uses the first Gmail store.
            for index, previous, account, restart in [
                (0, None, "primary", False), (1, "primary", "primary", False),
                (2, None, "other", False), (2, "other", "other", True),
                (0, "primary", "renewed", False), (1, "renewed", "renewed", False),
                (1, "renewed", "renewed", True), (2, "other", "other", False),
                (0, "renewed", "renewed", False),
            ]:
                expected = [] if account == previous else OPEN
                if loopback:
                    # The first two Google stores must decide separately for
                    # the same tenant. On renewal only the permission persists.
                    previous = previous and "loopback-" + previous
                    account = "loopback-" + account
                    expected = [] if previous else ["loopback"]
                if restart:
                    stop(app, proc)
                    proc = None
                    assert original == mappings()
                server.case, server.previous = account, previous
                server.contacts, server.direct = 0, False
                server.steps, server.actions, server.finished = [], [], False
                if proc is None:
                    proc, sock = start(app, home, folder, background=True)
                else:
                    packet(sock, dict(type="focus-service", serviceId=f"fixture-{index}"))
                def state():
                    return packet(sock)["services"][index]
                target = "calendar" if index == 1 else "gmail"
                if previous != account:
                    if loopback:
                        wait(lambda: server.errors or "/contact-ok" in server.actions, proc, "local response", 12)
                        assert server.direct and server.contacts == 1
                    else:
                        wait(lambda: server.errors or state()["verification"] == OPEN, proc, "device request", 12)
                    assert not server.errors and state()["oktaSignIn"] and state()["verification"] == expected
                    assert server.steps == ["expired" if previous else "start", "provider", "verify"]
                    server.finished = True
                wait(lambda: server.errors or (server.steps[-1:] == [target] and state()["pageState"] == "loaded"),
                     proc, "Google identity after verification", 10)
                assert not server.errors and state()["responseCode"] == 200
                assert state()["verification"] == expected
                assert server.contacts == int(loopback and previous != account)
                assert server.steps[-2:] == ["reuse" if account == previous else "callback", target]
                print("Passed", "local" if loopback else "device link", "restart" if restart else "switch",
                      index, server.steps, "prompts", expected, flush=True)
            assert original == mappings()
        finally:
            if proc:
                stop(app, proc)
            server.shutdown()
            issuer.shutdown()


if __name__ == "__main__":
    for same_device in (False, True):
        run(NATIVE, loopback=same_device)
