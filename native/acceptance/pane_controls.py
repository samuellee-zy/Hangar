"""Verify pane controls and capture window-only images of the disposable Chromium fixture."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading

from placement import APP, Page, check_documents, seed_profile
from workspace import BUILD, FixtureServer, temporary_home


def run(appearances, capture=True, window_keys=False):
    output = Path(tempfile.mkdtemp(prefix="pane-controls-", dir=BUILD))
    print("Fixture screenshots:" if capture else "Controls only, diagnostics:", output, flush=True)
    server = FixtureServer(("127.0.0.1", 0), Page)
    server.readings = {}
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        for appearance in appearances:
            with temporary_home(False) as home:
                store = seed_profile(server.server_port, home)
                env = dict(os.environ, CFFIXED_USER_HOME=str(home), PLACEMENT_OUTPUT=str(output),
                           PLACEMENT_MODE="reduced" if appearance == "reduced" else "standard",
                           PANE_CONTROLS=appearance)
                if not capture:
                    env["PANE_CONTROLS_NO_CAPTURE"] = "1"
                env["PANE_CONTROLS_WINDOW_KEYS"] = "1" if window_keys else "0"
                server.popout_scale = output / (appearance + "-popout-scale")
                server.readings.clear()
                exe = APP / "MacOS/Hangar"
                subprocess.run([exe], env=env, check=True, timeout=90)
                if appearance == "sidebar":
                    for service in ("0", "28"):
                        rows = server.readings[service]
                        assert len({r["instance"] for r in rows}) == 1
                        assert all(r["draft"] == "draft-" + service for r in rows)
                    print("Add stayed visible through long lists on all four edges, expanded and compact", flush=True)
                    continue
                try:
                    check_documents(server.readings, appearance, zoom_popout=True)
                except AssertionError:
                    (output / (appearance + "-documents.json")).write_text(json.dumps(server.readings))
                    raise
                for service in range(4):
                    assert len(server.readings[str(service)]) >= 2
                zooms = [entry["zoom"] for entry in server.readings["4"]]
                assert "1.1" in zooms and zooms[-1] == "1", ("Pop-out zoom and reset", zooms)
                layout = json.loads(json.loads(store.read_text())["workspace"])["config"]["layouts"]["test"]
                subprocess.run([exe], env=dict(env, PLACEMENT_RESTART="1"), check=True, timeout=45)
                restored = json.loads(json.loads(store.read_text())["workspace"])["config"]["layouts"]["test"]
                assert restored == layout, "Layout changed on relaunch"
                route = "pop-out keyboard events" if window_keys else "pop-out menu commands"
                print(appearance, "passed", route, "accessibility actions, documents and relaunch", flush=True)
    finally:
        server.shutdown()
        server.server_close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--appearance", nargs="+", choices=["light", "dark", "contrast", "reduced", "sidebar"],
                        default=["light", "dark", "contrast", "reduced"])
    parser.add_argument("--no-capture", action="store_true",
                        help="Check controls and live document state without recording window images")
    parser.add_argument("--window-keys", action="store_true",
                        help="Test pop-out keyboard events addressed to the window instead of menu commands")
    args = parser.parse_args()
    run(args.appearance, capture=not args.no_capture, window_keys=args.window_keys)
