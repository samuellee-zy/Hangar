"""Opt-in checks of bundled HTTPS start pages. Does not inspect or use the daily workspace.

Run separately from check.sh. Only identifiers, public hosts, timings and status codes
leave the short-lived test directory. A loaded document cannot prove authentication.
"""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import time
from urllib.parse import urlsplit

from catalog_pages import catalog, install_fixture, start, stop
from workspace import BUILD, packet, temporary_home


def public_pages(app):
    # The staged app must match the project's reviewed catalog. There is no
    # arbitrary URL, workspace import, custom connection or deep-link option.
    with temporary_home(False) as home:
        check = home / "bundled.json"
        subprocess.run(["node", Path(__file__).resolve().parents[1]/"scripts/catalog.mjs", check], check=True)
        bundled = (app / "Contents/Resources/catalog.json").read_bytes()
        if check.read_bytes() != bundled:
            raise ValueError("Rebuild the app to match the current catalog")
    entries = catalog(app)
    for entry in entries:
        link = urlsplit(entry["url"])
        if (link.scheme != "https" or not link.hostname or link.username is not None or link.password is not None
                or link.port is not None or link.fragment or link.query or "." not in link.hostname):
            raise ValueError("Review the public start URL for " + entry["id"])
    return entries, hashlib.sha256(bundled).hexdigest()


def host(value):
    if value and len(value) <= 253 and re.fullmatch("[A-Za-z0-9.-]+", value):
        return value.lower()
    return None


def http(link):
    # -q must come first to ignore curlrc. No cookies, tokens, browser headers,
    # content, Location header or query string are saved to disk or printed.
    try:
        response = subprocess.run([
            "/usr/bin/curl", "-q", "--silent", "--location", "--proto", "=https", "--proto-redir", "=https",
            "--connect-timeout", "8", "--max-time", "22", "--max-redirs", "8", "--max-filesize", "12582912",
            "--output", os.devnull, "--write-out", "%{http_code}\\t%{num_redirects}\\t%{time_total}\\t%{url_effective}",
            "--url", link], capture_output=True, text=True, errors="replace", timeout=26)
        code, hops, seconds, destination = response.stdout.split("\t", 3)
        status = "transport-error" if response.returncode else "ok" if 200 <= int(code) < 300 else "http-error"
        return dict(status=status, code=int(code) or None, curl=response.returncode, redirects=int(hops),
                    host=host(urlsplit(destination).hostname), seconds=round(float(seconds), 2))
    except subprocess.TimeoutExpired:
        return dict(status="timeout", code=None)
    except ValueError:
        return dict(status="invalid-response", code=None)


def visit(sock, proc, index, first, settle):
    start_time = time.monotonic()
    expected = "fixture-" + str(index)
    if not first:
        packet(sock, dict(type="focus-service", serviceId=expected))
    previous, changed = None, start_time
    cues = []
    while True:
        if proc.poll() is not None:
            raise RuntimeError("The isolated app closed")
        state = packet(sock)
        if state["focusedServiceId"] != expected:
            raise RuntimeError("Unexpected selected connection")
        page = next(item for item in state["services"] if item["id"] == expected)
        result = dict(status=page.get("pageState", "loading"), code=page.get("responseCode"),
                      host=host(page.get("host")), blocked=host(page.get("refusedHost")))
        indicator = page.get("publicPage")
        if indicator in {"waiting", "verification", "sign-in-form", "sign-in-link", "site-error",
                         "unsupported-browser", "content", "text", "empty"}:
            result["indicator"] = indicator
        now = time.monotonic()
        if result != previous:
            previous, changed = result, now
        # A page may draw its shell long before an SSO redirect or login form.
        # Record only the allowlisted cues, never page data or a redirect URL.
        cue = result.get("indicator")
        if cue and (not cues or cues[-1]["cue"] != cue) and len(cues) < 16:
            cues.append(dict(cue=cue, seconds=round(now - start_time, 2)))
        settled = result["status"] not in ("sleeping", "loading", "slow") and now - changed >= settle
        if settled:
            break
        if now - start_time > max(25, settle + 15):
            if result["status"] in ("sleeping", "loading", "slow"):
                result["status"] = "timeout"
            break
        time.sleep(.25)
    return dict(result, seconds=round(now - start_time, 2), settled=settled, cues=cues,
                commits=page.get("commits"), replies=page.get("replies"), busy=page.get("loading"))


def embedded(app, entries, indices, record, settle_seconds=None):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    if info["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("Use native/build.sh --fixture for anonymous embedded checks")
    os.environ["HANGAR_PUBLIC_CHECK"] = "1"
    # Bound the number of live stores. A provider may keep a renderer active
    # after navigation. Each batch gets a new private, disposable Mac home.
    for offset in range(0, len(indices), 6):
        batch = indices[offset:offset+6]
        with temporary_home(False) as home:
            folder = install_fixture(app, home, entries, initial=batch[0])
            # The provider check reads page state through the local socket. It
            # needs no keyboard focus and should not displace the daily app.
            proc, sock = start(app, home, folder, background=True)
            try:
                for n, index in enumerate(batch):
                    item = entries[index]
                    settle = settle_seconds or (5 if item["id"] == "x" else 2)
                    result = visit(sock, proc, index, n == 0, settle)
                    record(item, result)
                    if n:
                        packet(sock, dict(type="sleep-service", serviceId="fixture-" + str(batch[n-1])))
            finally:
                stop(app, proc)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--public", action="store_true", required=True,
                        help="Allow requests to public providers using this Mac's connection")
    parser.add_argument("--mode", choices=["http", "embedded"], required=True)
    parser.add_argument("--app", type=Path, default=BUILD/"fixture/Hangar.app")
    parser.add_argument("--only", nargs="+", help="Subset of bundled catalog IDs")
    parser.add_argument("--settle-seconds", type=int, metavar="N",
                        help="Wait for stable page indicators for 1–30 seconds in embedded mode")
    parser.add_argument("--report", type=Path, required=True)
    options = parser.parse_args()
    if options.settle_seconds is not None and (
            options.mode != "embedded" or not 1 <= options.settle_seconds <= 30):
        parser.error("--settle-seconds requires embedded mode and an integer from 1 to 30")
    app = options.app.resolve()
    entries, digest = public_pages(app)
    indices = [i for i, item in enumerate(entries) if not options.only or item["id"] in options.only]
    if options.only and len(indices) != len(set(options.only)):
        parser.error("Choose only valid catalog IDs")
    output = dict(mode=options.mode, started=datetime.now(timezone.utc).isoformat(), catalog=digest,
                  expected=len(indices), results={}, complete=False)
    options.report.parent.mkdir(parents=True, exist_ok=True)

    def save():
        staged = options.report.with_suffix(".part")
        staged.write_text(json.dumps(output, indent=2) + "\n")
        staged.replace(options.report)

    def record(item, result):
        output["results"][item["id"]] = result
        save()
        print(item["id"], result["status"], result.get("code"), flush=True)

    if options.mode == "http":
        # Jira and Confluence currently share one public address.
        with ThreadPoolExecutor(max_workers=3) as pool:
            requests = {link: pool.submit(http, link) for link in dict.fromkeys(entries[i]["url"] for i in indices)}
            for index in indices:
                item = entries[index]
                record(item, requests[item["url"]].result())
    else:
        embedded(app, entries, indices, record, options.settle_seconds)
    output["complete"] = True
    save()
    print(len(output["results"]), "results", dict(Counter(r["status"] for r in output["results"].values())))


if __name__ == "__main__":
    main()
