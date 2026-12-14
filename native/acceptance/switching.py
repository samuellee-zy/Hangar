"""Exercise native connection switching with keyboard input and disposable Chromium pages."""
import argparse
from http.server import BaseHTTPRequestHandler
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import threading
import time
from urllib.parse import parse_qs, urlsplit

from workspace import BUILD, CONTRACT, FixtureServer, fixture, packet, temporary_home, wait


PAGE = b"""<!doctype html><meta charset=utf-8><title>Switching fixture</title>
<body style="min-height:2600px"><h1>Connection switching</h1>
<section style="margin-top:800px"><label>Draft <textarea id="draft"></textarea></label></section>
<script>
const page = location.pathname.slice(1), draft = document.getElementById("draft");
if (page === "personal") {
  draft.value = "Confirm the Tuesday meeting";
  draft.focus({preventScroll:true});
  draft.setSelectionRange(7, 7);
  scrollTo(0, 610);
}
let last = "", sequence = 0;
function report() {
  const data = new URLSearchParams({page, focus:document.hasFocus(), element:document.activeElement.id,
    text:draft.value, caret:draft.selectionStart, scroll:scrollY});
  if (data.toString() === last) return;
  last = data.toString();
  data.set("sequence", ++sequence);
  fetch("/state?" + data).catch(() => {});
}
for (const event of ["input", "focus", "blur", "scroll", "selectionchange"]) {
  window.addEventListener(event, report, true);
}
setInterval(report, 75);
</script>"""

CONNECTIONS = [
    ("work", "Gmail", "gmail", "a0"),
    ("calendar", "Calendar", "gcal", "a0"),
    ("personal", "Gmail", "gmail", "a1"),
    ("studio", "Slack", "slack", "a2"),
]


class Pages(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        url = urlsplit(self.path)
        page = url.path.strip("/")
        data = b""
        if page == "state":
            report = {k: v[0] for k, v in parse_qs(url.query, keep_blank_values=True).items()}
            previous = self.server.pages.get(report["page"], {})
            if int(report["sequence"]) > int(previous.get("sequence", 0)):
                self.server.pages[report["page"]] = report
        elif page in self.server.loads:
            self.server.loads[page] += 1
            data = PAGE
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def setup(app, home, port):
    cfg = fixture(port, 1)
    cfg["services"] = cfg["services"][:len(CONNECTIONS)]
    for account, label, provider in zip(cfg["accounts"], ["Work", "Personal", "Studio"],
                                        ["google", "google", "slack"]):
        account.update(label=label, provider=provider)
    for service, (sid, name, catalog, account) in zip(cfg["services"], CONNECTIONS):
        service.update(id=sid, name=name, catalogId=catalog, accountId=account,
                       url=f"http://127.0.0.1:{port}/{sid}", hibernate=False)
    cfg.update(activeWorkspaceId="daily", workspaces=[], layouts={})
    for wid, title, members in [("daily", "Daily", ["personal", "work"]),
                                ("projects", "Projects", ["studio", "calendar"])]:
        cfg["workspaces"].append(dict(id=wid, name=title, items=[dict(kind="service", id=s) for s in members]))
        pane = dict(id="pane-" + wid, serviceId=members[0])
        cfg["layouts"][wid] = dict(panes=[pane], focusedPaneId=pane["id"], shape="columns",
                                   weights=[], rowWeights=[])
    src = home / "fixture.json"
    src.write_text(json.dumps(cfg))
    directory = home / "Library/Application Support/Hangar Native"
    directory.mkdir(parents=True)
    subprocess.run([CONTRACT, app / "Contents/Resources/catalog.json", src, directory / "workspace.json"], check=True)
    return directory / "control.sock"


def run(app, in_process, measure=None):
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), Pages) as server:
        server.pages = {}
        server.loads = {s[0]: 0 for s in CONNECTIONS}
        sock = setup(app, home, server.server_port)
        env = dict(os.environ, CFFIXED_USER_HOME=str(home))
        driver = home / "switching-input"
        if in_process:
            env.update(WORKFLOW_INPUT="1", PLACEMENT_MODE="standard", PLACEMENT_OUTPUT=str(home))
        else:
            subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-D", "SWITCHING_EXTERNAL",
                            "-module-cache-path", str(BUILD / "module-cache"),
                            str(Path(__file__).with_name("SwitchingInput.swift")), "-o", str(driver)], check=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with (home / "app.log").open("w") as log:
            proc = subprocess.Popen([app / "Contents/MacOS/Hangar"], env=env, stdout=log, stderr=log)

        def action(name):
            if not in_process:
                return subprocess.check_output([driver, str(proc.pid), app, name], text=True).strip()
            staged, request, response = (home / n for n in ("action.tmp", "action", "response"))
            staged.write_text(name if name == "prepare" else "switching " + name)
            staged.replace(request)
            wait(response.exists, proc, name, seconds=8)
            value = response.read_text()
            response.unlink()
            return value

        def switcher():
            return json.loads(action("snapshot"))

        def results(query, expected=None):
            last = {}

            def matching_rows():
                nonlocal last
                last = switcher()
                rows = last["rows"]
                if last.get("query") == query and (bool(rows) if expected is None else rows == expected):
                    return last

            try:
                return wait(matching_rows, proc, f"switcher results for {query!r}", seconds=8)
            except RuntimeError as error:
                raise RuntimeError(f"{error}. Last switcher state {last}") from error

        def open_sheet():
            action("open")
            return results("")

        def focused(sid):
            return packet(sock)["focusedServiceId"] == sid and server.pages.get(sid, {}).get("focus") == "true"

        def select(query, wid, sid, label):
            open_sheet()
            action("type " + query)
            expected = [dict(id=f"connection-{wid}-{sid}", label=label)]
            results(query, expected)
            action("enter")
            wait(lambda: focused(sid) and packet(sock)["activeWorkspaceId"] == wid, proc, "activate " + label)

        def draft(text, caret):
            actual = server.pages.get("personal", {})
            return (focused("personal") and actual.get("element") == "draft" and actual.get("text") == text
                    and actual.get("caret") == str(caret) and actual.get("scroll") == "610")

        def time_tasks():
            def press(label, sid):
                wait(lambda: action("press " + label) == "pressed", proc, "sidebar button " + label)
                wait(lambda: focused(sid), proc, "page focus " + label)

            started = time.monotonic()
            press("Gmail · Work", "work")
            work = time.monotonic()
            if measure == "workspace":
                action("projects")
                press("Calendar · Work", "calendar")
            else:
                select("Work Calendar", "projects", "calendar", "Calendar · Work, Projects")
            calendar = time.monotonic()
            if measure == "workspace":
                action("daily")
                press("Gmail · Personal", "personal")
            else:
                select("Personal Gmail", "daily", "personal", "Gmail · Personal, Daily")
            action("type z")
            wait(lambda: draft("Confirmxz the Tuesday meeting", 9), proc, "resumed draft edit")
            assert server.loads["personal"] == 1
            return [round(1000 * seconds) for seconds in
                    (work - started, calendar - work, time.monotonic() - calendar)]

        try:
            wait(lambda: packet(sock), proc, "disposable workspace")
            wait(lambda: "personal" in server.pages, proc, "initial draft document")
            packet(sock, dict(type="show-window"))
            action("prepare")
            wait(lambda: draft("Confirm the Tuesday meeting", 7), proc, "initial focused draft")
            action("type x")
            wait(lambda: draft("Confirmx the Tuesday meeting", 8), proc, "edit before switching")
            if measure:
                return time_tasks()
            select("Work Gmail", "daily", "work", "Gmail · Work, Daily")
            select("Work Calendar", "projects", "calendar", "Calendar · Work, Projects")

            recents = open_sheet()
            assert [row["id"] for row in recents["rows"][:2]] == [
                "connection-daily-work", "connection-daily-personal"], recents
            action("enter")
            wait(lambda: focused("work"), proc, "Return on the most recent connection")
            action("previous")
            wait(lambda: focused("calendar"), proc, "previous connection across workspaces")

            select("Personal Gmail", "daily", "personal", "Gmail · Personal, Daily")
            wait(lambda: draft("Confirmx the Tuesday meeting", 8), proc, "return to the original editor")
            assert server.loads["personal"] == 1, "The draft page reloaded during the interruption"
            open_sheet()
            action("type qzxnomatch")
            results("qzxnomatch", [])
            action("enter")
            assert switcher().get("query") == "qzxnomatch" and packet(sock)["focusedServiceId"] == "personal"
            action("escape")
            wait(lambda: draft("Confirmx the Tuesday meeting", 8), proc, "Escape restores the interrupted caret")
            action("type z")
            wait(lambda: draft("Confirmxz the Tuesday meeting", 9), proc, "typing immediately after Escape")
            reopened = open_sheet()
            assert [row["id"] for row in reopened["rows"][:2]] == [
                "connection-projects-calendar", "connection-daily-work"], reopened
            action("down")
            action("enter")
            wait(lambda: focused("work"), proc, "arrow key followed by Return")
            print("Passed account search, workspace switching, recent and previous connections, arrow selection, empty results, "
                  "query reset, Escape, draft, caret and scroll.")
        except Exception:
            # Only synthetic pages report to this loopback fixture.
            print("Selected connection:", (packet(sock) or {}).get("focusedServiceId"), flush=True)
            print("Last document reports:", {
                page: {k: v for k, v in report.items() if k != "text"} | {"draft_length": len(report["text"])}
                for page, report in server.pages.items()
            }, flush=True)
            if proc.poll() is None:
                print("Last switcher state:", switcher(), flush=True)
            raise
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            server.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, help="candidate bundle path")
    parser.add_argument("--in-process", action="store_true", help="use the AppKit placement contract bundle")
    parser.add_argument("--measure", choices=["workspace", "switcher"],
                        help="time three fresh-profile task repetitions using the workspace menu shortcuts or global search")
    args = parser.parse_args()
    candidate = args.app or (BUILD / "placement-contract/Hangar.app" if args.in_process else BUILD / "Hangar.app")
    if args.measure:
        samples = [run(candidate.resolve(), args.in_process, args.measure) for _ in range(3)]
        print(json.dumps(dict(route=args.measure, tasks=["Gmail Work", "Calendar Work", "resume Gmail Personal"],
                              samples_ms=samples, medians_ms=[median(values) for values in zip(*samples)])))
    else:
        run(candidate.resolve(), args.in_process)
