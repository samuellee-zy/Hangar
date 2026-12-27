"""Drive the disposable native drag fixture. Videos contain only the local fixture window."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler
from urllib.parse import parse_qs, urlsplit

from workspace import BUILD, CONTRACT, FixtureServer, fixture, temporary_home

APP = BUILD / "placement-contract/Hangar.app/Contents"
OUTPUT = BUILD / "placement-recordings"
PAGE = b"""<!doctype html><meta name="viewport" content="width=device-width">
<style>*{margin:0}body{background:#335;color:white;height:4000px}header,footer{height:12px;
position:fixed;left:0;right:0}header{background:lime;top:0}footer{background:magenta;bottom:0}
main{position:fixed;top:24px;left:14px;font:18px system-ui}input{width:72px}</style>
<header></header><main>Fixture <input id="draft"></main><footer></footer><script>
const id=location.pathname.slice(1), instance=crypto.randomUUID();
let initialized=false;
setInterval(()=>{
  if(document.readyState!=='complete' || innerHeight<25 || innerWidth<2 || document.visibilityState!=='visible') return;
  if(!initialized) { draft.value='draft-'+id; scrollTo(0,82); initialized=true }
  fetch('/observed?id='+id+'&instance='+instance+'&draft='+draft.value+
    '&zoom='+getComputedStyle(document.documentElement).zoom+
    '&scroll='+scrollY+'&bottom='+document.querySelector('footer').getBoundingClientRect().bottom+
    '&height='+innerHeight+'&width='+innerWidth+'&content='+document.scrollingElement.scrollHeight)
},80)</script>"""


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        url = urlsplit(self.path)
        if url.path == "/observed":
            values = {key: values[0] for key, values in parse_qs(url.query).items()}
            values["time"] = time.monotonic()
            self.server.readings.setdefault(values["id"], []).append(values)
            if values["id"] == "4" and hasattr(self.server, "popout_scale"):
                self.server.popout_scale.write_text(values["zoom"])
            self.send_response(204)
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(PAGE)

    def log_message(self, *args):
        pass


def seed_profile(port, home):
    config = fixture(port, 1)
    # Two Gmail logins deliberately share both their service and account names.
    for account in config["accounts"][:2]:
        account["label"] = "Work"
    for i in (0, 2):
        config["services"][i].update(name="Gmail", catalogId="gmail")
    config["preferences"]["appearance"] = {
        "compactRail": True, "railPosition": "top", "paneHeaders": True
    }
    extra = []
    for i in range(5, 29):
        service = dict(
            config["services"][4], id=f"fixture-{i}", name=f"Extra {i}",
            url=f"http://127.0.0.1:{port}/{i}",
        )
        config["services"].append(service)
        extra.append(service["id"])
    config["workspaces"][0]["items"].append(
        dict(id="folder", name="Folder", kind="folder", serviceIds=extra, collapsed=True)
    )
    config["workspaces"].append(dict(id="other", name="Other", items=[]))
    directory = home / "Library/Application Support/Hangar Native"
    directory.mkdir(parents=True)
    source = home / "fixture.json"
    source.write_text(json.dumps(config))
    store = directory / "workspace.json"
    subprocess.run([CONTRACT, APP / "Resources/catalog.json", source, store], check=True)
    return store


def check_documents(readings, mode, *, zoom_popout=False):
    for i in range(5):
        service = str(i)
        samples = readings.get(service, [])
        assert samples and len({row["instance"] for row in samples}) == 1, (
            mode, service, "missing or recreated document"
        )
        for row in samples:
            if row["zoom"] != "1":
                # Only the separate pop-out may change scale. Its footer uses
                # scaled CSS pixels until Reset Zoom restores the original view.
                assert zoom_popout and i == 4 and row["zoom"] == "1.1", (mode, "zoom escaped the pop-out", row)
                assert row["draft"] == "draft-4", row
                continue
            assert (row["draft"], row["scroll"], row["bottom"]) == (
                "draft-" + service, "82", row["height"]
            ), (mode, service, "draft, scroll or footer changed", row)


def run(sidebar_only=False):
    OUTPUT.mkdir(exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix="run-", dir=OUTPUT))
    print("Drop timings" if sidebar_only else "Window recordings", output, flush=True)
    server = FixtureServer(("127.0.0.1", 0), Page)
    server.readings = {}
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        for mode in ["standard", "reduced"]:
            with temporary_home(False) as home:
                store = seed_profile(server.server_port, home)
                env = dict(os.environ, CFFIXED_USER_HOME=str(home), PLACEMENT_MODE=mode,
                           PLACEMENT_OUTPUT=str(output), PLACEMENT_SIDEBAR_ONLY="1" if sidebar_only else "0")
                server.readings.clear()
                executable = APP / "MacOS/Hangar"
                subprocess.run([executable], env=env, check=True, timeout=140)
                if sidebar_only:
                    rows = server.readings["0"]
                    assert len({r["instance"] for r in rows}) == 1 and all(r["draft"] == "draft-0" for r in rows)
                    print(mode, "passed drag, cancel, autoscroll, folders and draft retention", flush=True)
                    continue
                (output / (mode + "-documents.json")).write_text(json.dumps(server.readings))
                check_documents(server.readings, mode)
                saved = json.loads(json.loads(store.read_text())["workspace"])["config"]
                order = [item["id"] for item in saved["workspaces"][0]["items"]]
                assert order == ["fixture-1", "fixture-0", "fixture-2", "fixture-3", "fixture-4", "folder"]
                subprocess.run([executable], env=dict(env, PLACEMENT_RESTART="1"),
                               check=True, timeout=45)
                print(mode, "passed window, document and restart checks", flush=True)
    finally:
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sidebar-only", action="store_true", help="Check sidebar drag interactions without recording the window")
    run(parser.parse_args().sidebar_only)
