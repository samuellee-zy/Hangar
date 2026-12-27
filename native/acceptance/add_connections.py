"""Exercise the actual app sheet with a draft, two accounts and a local proxy that denies all HTTPS."""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import threading
import time
import uuid

from switching import CONNECTIONS, Pages, setup
from workspace import BUILD, FixtureServer, temporary_home, packet, wait


class Offline(Pages):
    def do_CONNECT(self):
        if self.path == "x.com:443":
            self.server.attempts += 1
        self.send_response_only(403)
        self.end_headers()


def window_action(home, proc, value):
    """Ask the disposable AppKit test window to activate or read a control."""
    staged, request, response = (home / name for name in ("action.tmp", "action", "response"))
    staged.write_text(value)
    staged.replace(request)
    wait(response.exists, proc, value, seconds=10)
    result = response.read_text()
    response.unlink()
    return result


def run(appearance, capture, controls_only=False, window_keys=False):
    verify_editor = not (controls_only or window_keys)
    app = BUILD / "placement-contract/Hangar.app"
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), Offline) as server:
        server.pages = {}
        server.loads = {s[0]: 0 for s in CONNECTIONS}
        server.loads["custom"] = 0
        server.attempts = 0
        sock = setup(app, home, server.server_port)
        saved = sock.parent / "workspace.json"
        data = json.loads(saved.read_text())
        workspace = json.loads(data["workspace"])
        saved_id = str(uuid.uuid4())
        review = window_keys or verify_editor
        (home / ".login-test").touch()
        if review:
            (sock.parent / "Chromium" / saved_id).mkdir(parents=True)
            workspace["stores"]["previous"] = saved_id
        workspace["saved_logins"] = [dict(account_id="previous", label="Previous", provider="google",
                                          store_id=saved_id, recovery=review, block_ads=None)]
        prefs = workspace["config"]["preferences"]
        prefs["network"]["proxy"] = dict(mode="http", host="127.0.0.1", port=server.server_port)
        prefs["appearance"] = dict(theme=appearance)
        data["workspace"] = json.dumps(workspace)
        saved.write_text(json.dumps(data))
        env = dict(os.environ, CFFIXED_USER_HOME=str(home), WORKFLOW_INPUT="1", WORKFLOW_TEST_BROWSER_HANDOFF="1",
                   PLACEMENT_OUTPUT=str(home), PLACEMENT_MODE="standard")
        if controls_only:
            env["RENDER_FIXTURE_SHEETS"] = "1"
        threading.Thread(target=server.serve_forever, daemon=True).start()
        with (home / "app.log").open("w") as logs:
            proc = subprocess.Popen([app / "Contents/MacOS/Hangar"], env=env, stdout=logs, stderr=logs)

        def action(value):
            return window_action(home, proc, value)

        def check(control, expected="enabled"):
            wait(lambda: action("control " + control) == expected, proc, control + " " + expected, seconds=5)

        def shot(name):
            if capture and (not controls_only or action("sheet") == "open"):
                action("capture " + name)
                capture.mkdir(parents=True, exist_ok=True)
                shutil.copy(home / ("workflow-" + name + ".png"), capture / (appearance + "-" + name + ".png"))

        def key(value):
            if controls_only:
                assert value in ("escape", "enter")
                action("activate " + ("Cancel" if value == "escape" else "add-to-workspace"))
            else:
                action("switching " + value)
            time.sleep(.25)

        def choose(query):
            if controls_only:
                action("request-add " + query)
                check("add-search")
            else:
                key("add")
                check("add-search")
                key("type " + query)

        def close():
            key("escape")
            wait(lambda: action("sheet") == "closed", proc, "dismiss sheet")
            if verify_editor:
                wait(lambda: server.pages["personal"]["focus"] == "true", proc, "restore page focus")

        try:
            wait(lambda: packet(sock) and "personal" in server.pages, proc, "draft fixture")
            packet(sock, dict(type="show-window"))
            action("prepare")
            if verify_editor:
                wait(lambda: server.pages["personal"].get("focus") == "true" and
                     server.pages["personal"]["caret"] == "7", proc, "initial focused draft")
                key("type z")
                wait(lambda: server.pages["personal"]["caret"] == "8", proc, "typing before Add")
            action("activate sidebar-add-connection")
            check("add-search")
            check("add-saved-login")
            shot("add-google")
            check("add-to-workspace", "disabled")
            action("activate add-login")
            check("add-to-workspace")
            check("Open connection")
            action("activate add-new-login")
            check("add-account-name")
            close()
            assert len(packet(sock)["services"]) == 4
            choose("twitter")
            check("add-service-x")
            check("add-to-workspace")
            shot("add-x")
            action("activate add-open-browser")
            target = (home / "browser-handoff").read_text().strip()
            assert target == "https://x.com/home", "Unexpected external destination"
            close()
            if verify_editor:
                key("type a")
                wait(lambda: server.pages["personal"]["caret"] == "9", proc, "restored draft and caret")
                assert server.pages["personal"]["text"] == "Confirmza the Tuesday meeting"
                print("Passed keyboard, Escape and draft return", flush=True)
            else:
                assert server.pages["personal"]["text"] == "Confirm the Tuesday meeting"
                assert server.pages["personal"]["caret"] == "7"
            assert server.pages["personal"]["scroll"] == "610" and server.loads["personal"] == 1
            print("Passed sidebar, explicit reuse, new profile and browser handoff", flush=True)
            if not controls_only:
                for term, control in [("x.com", "add-service-x"), ("example.org/team", "add-website")]:
                    key("open")
                    check("switcher-search")
                    key("type " + term)
                    check("switcher-add")
                    key("enter")
                    check("add-search")
                    check(control)
                    close()
                    assert len(packet(sock)["services"]) == 4 and not server.attempts
                print("Return on an exact app or URL opened Add without contacting the site", flush=True)
            if controls_only:
                def compact():
                    current = json.loads(json.loads(saved.read_text())["workspace"])
                    return current["config"]["preferences"]["appearance"].get("compactRail", False)
                before = compact()
                for value in (not before, before):
                    action("activate toggle-sidebar")
                    wait(lambda: compact() == value, proc, "sidebar toggle persistence")
            sleeping = {s["id"] for s in packet(sock)["services"] if s["sleeping"]}
            action("settings-connections")
            check("settings-add-connection")
            wait(lambda: action("control settings-website-work") != "absent", proc, "sleeping page status")
            check("settings-open-work")
            time.sleep(.4)
            shot("settings-connections")
            action("activate settings-add-connection")
            check("add-search")
            action("activate Cancel")
            check("add-search", "absent")
            check("settings-add-connection")
            if review:
                assert action("cancel-forget") == "chosen"
                assert not (sock.parent / "unused-website-stores.json").exists()
            action("activate Use Previous, Google")
            check("add-search")
            check("add-service-gmail")
            check("add-service-x", "absent")
            check("add-service-__custom", "absent")
            check("add-saved-login")
            check("add-to-workspace")
            action("activate Cancel")
            check("add-search", "absent")
            action("activate Done")
            wait(lambda: action("sheet") == "closed", proc, "exit settings")
            assert sleeping and sleeping == {s["id"] for s in packet(sock)["services"] if s["sleeping"]}
            assert json.loads(json.loads(saved.read_text())["workspace"])["saved_logins"][0]["store_id"] == saved_id
            print("Passed Settings, nested Add, previous profile and Cancel without waking other connections", flush=True)
            choose("file:///tmp/test")
            check("add-website")
            action("activate add-to-workspace")
            check("add-error")
            shot("add-error")
            assert len(packet(sock)["services"]) == 4
            close()
            choose("x.com")
            check("add-service-x")
            key("enter")
            wait(lambda: action("sheet") == "closed", proc, "Add submitted")
            wait(lambda: server.attempts and packet(sock)["services"][-1].get("pageState") == "network-error",
                 proc, "HTTPS tunnel denial", seconds=20)
            state = packet(sock)
            assert len(state["services"]) == 5 and state["services"][-1]["catalogId"] == "x"
            assert state["focusedServiceId"] == state["services"][-1]["id"]
            check("connection-retry")
            check("connection-browser")
            shot("denied")
            before = server.attempts
            action("activate connection-retry")
            wait(lambda: server.attempts > before, proc, "Retry existing X service")
            assert len(packet(sock)["services"]) == 5
            print("Passed URL validation, failed X load, safe retry and duplicate prevention", flush=True)
            if not controls_only:
                key("open")
                check("switcher-search")
                key("type twitter.com")
                check("connection-daily-" + state["focusedServiceId"])
                check("switcher-add", "absent")
                key("enter")
                wait(lambda: action("sheet") == "closed", proc, "switch to existing X")
                assert len(packet(sock)["services"]) == 5
            choose("twitter")
            check("add-login")
            check("Open connection")
            action("activate add-to-workspace")
            wait(lambda: action("sheet") == "closed", proc, "open existing X")
            assert len(packet(sock)["services"]) == 5
            choose("calendar")
            check("add-saved-login")
            action("activate add-saved-login")
            check("add-to-workspace")
            shot("reuse-google")
            if review:
                check("Review profile…")
                assert action("cancel-previous") == "chosen"
                assert action("sheet") == "open" and len(packet(sock)["services"]) == 5
                waiting = json.loads(json.loads(saved.read_text())["workspace"])
                assert waiting["stores"]["previous"] == saved_id and waiting["saved_logins"][0]["recovery"]
                assert action("open-previous") == "chosen"
                print("Passed cancelling Forget, cancelling review and explicitly opening a previous profile", flush=True)
            else:
                action("activate add-to-workspace")
            wait(lambda: action("sheet") == "closed", proc, "previous Google login selected")
            restored = json.loads(json.loads(saved.read_text())["workspace"])
            assert restored["stores"]["previous"] == saved_id and not restored.get("saved_logins")
            assert len(packet(sock)["services"]) == 6
            choose("http://127.0.0.1:" + str(server.server_port) + "/custom")
            check("add-website")
            key("enter")
            wait(lambda: server.loads["custom"] == 1, proc, "custom URL opened")
            assert len(packet(sock)["services"]) == 7
            print("Passed opening existing X, saved Google profile selection and a custom website", flush=True)
            wait(lambda: packet(sock)["services"][-1].get("pageState") == "loaded", proc, "custom document")
            assert action("simulate-renderer-exit") == "simulated"
            last = packet(sock)["services"][-1]
            assert last.get("pageState") == "unavailable" and last.get("responseCode") is None
            check("connection-retry")
            action("activate connection-retry")
            wait(lambda: server.loads["custom"] > 1 and packet(sock)["services"][-1].get("pageState") == "loaded",
                 proc, "reopen after simulated renderer failure")
            assert packet(sock)["focusedServiceId"] == last["id"] and len(packet(sock)["services"]) == 7
            print("Passed recovery after simulated renderer termination", flush=True)
        except BaseException:
            if proc.poll() is None:
                print("Sheet", action("sheet"), "search", action("control add-search"), "sidebar", action("control sidebar-add-connection"))
                try:
                    shot("failed")
                except RuntimeError:
                    pass
            print((home / "app.log").read_text(errors="replace")[-400:])
            raise
        finally:
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(8)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            server.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture", type=Path)
    parser.add_argument("--theme", default="light", choices=["light", "dark", "system"])
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--controls-only", action="store_true",
                      help="Check control actions and prefilled searches without exercising keyboard focus")
    mode.add_argument("--window-keys", action="store_true",
                      help="Exercise sheet keyboard events without sending keystrokes into the web editor")
    args = parser.parse_args()
    run(args.theme, args.capture, args.controls_only, args.window_keys)
