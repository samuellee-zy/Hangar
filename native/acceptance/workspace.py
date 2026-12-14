"""Run signed-app acceptance against loopback pages in disposable macOS profiles."""
import argparse
from collections import defaultdict
from contextlib import contextmanager
import errno
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import shutil
import socket
import stat
import subprocess
import tempfile
import threading
import time
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / ".build"
NATIVE = Path(os.environ.get("HANGAR_NATIVE_APP_DIR", BUILD)).resolve() / "Hangar.app"
CONTRACT = BUILD / "workspace-contract"

class FixtureServer(ThreadingHTTPServer):
    request_queue_size = 64

@contextmanager
def temporary_home(benchmark):
    home = Path(tempfile.mkdtemp(dir="/private/tmp", prefix="hg-bench-" if benchmark else "hg-"))
    try:
        yield home
    finally:
        # macOS preferences can finish writing just after the application exits.
        for attempt in range(10):
            try:
                shutil.rmtree(home)
                break
            except FileNotFoundError:
                if not home.exists():
                    break
            except OSError as error:
                if error.errno != errno.ENOTEMPTY or attempt == 9:
                    raise
            time.sleep(.15)

class Pages(BaseHTTPRequestHandler):
    def do_GET(self):
        path = urlparse(self.path).path
        self.server.seen.add(path)
        if path.startswith("/resize/"):
            self.server.resized[path.split("/")[-1]]=time.monotonic()
            self.send_response(204)
            self.end_headers()
            return
        if path.startswith("/focus/"):
            self.server.focused[path.split("/")[-1]] = time.monotonic()
            self.send_response(204)
            self.end_headers()
            return
        if path.startswith("/keyboard/"):
            self.server.keyboard[path.split("/")[-1]] = time.monotonic()
            self.send_response(200)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            if path == "/keyboard/0":
                self.wfile.write(self.server.draft_action.encode())
            return
        if path.startswith("/draft/"):
            self.send_response(204)
            self.end_headers()
            return
        if path.startswith("/ready/"):
            self.server.rendered[path.split("/")[-1]].append(self.headers.get("Cookie", ""))
            self.send_response(204)
            self.end_headers()
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Cache-Control", "no-store")
        if path == "/0":
            self.server.initial_cookie = self.headers.get("Cookie", "")
            self.send_header("Set-Cookie", "fixture=shared; Path=/; Max-Age=86400")
        self.end_headers()
        self.wfile.write(b'<!doctype html><title>Hangar fixture</title><textarea aria-label="Draft"></textarea><script>requestAnimationFrame(()=>requestAnimationFrame(()=>fetch("/ready"+location.pathname)));addEventListener("focus",()=>requestAnimationFrame(()=>fetch("/focus"+location.pathname)));addEventListener("resize",()=>requestAnimationFrame(()=>fetch("/resize"+location.pathname)))</script>')
        if self.server.verify:
            self.wfile.write(b"""<script>
            const editor = document.querySelector("textarea");
            let last = "";
            setInterval(() => {
              if (!document.hasFocus()) return;
              requestAnimationFrame(async () => {
                if (!document.hasFocus()) return;
                const action = await (await fetch("/keyboard" + location.pathname)).text();
                if (!action || action === last) return;
                last = action;
                if (action === "edit") editor.value = "unsaved";
                if (editor.value === "unsaved") fetch("/draft/" + action);
              });
            }, 150);
            </script>""")

    def log_message(self, *args):
        pass

def fixture(port, count):
    accounts = [dict(id="a"+str(i), label="Account "+str(i), provider="custom", partition="persist:fixture-"+str(i)) for i in range(3)]
    services = [dict(id=f"fixture-{i}", catalogId="__custom", name=f"Fixture {i}", accountId=accounts[min(2,max(0,i-1))]["id"], url=f"http://127.0.0.1:{port}/{i}", allowedHosts=["127.0.0.1"], hibernate=True, keepRunning=False, zoom=1, notifications=True) for i in range(5)]
    panes = [dict(id=f"p{i}",serviceId=services[i]["id"]) for i in range(count)]
    return dict(version=5, activeWorkspaceId="test",accounts=accounts,services=services,workspaces=[dict(id="test",name="Acceptance",items=[dict(kind="service",id=s["id"]) for s in services])],layouts={"test":dict(panes=panes, focusedPaneId=panes[0]["id"],shape="columns",weights=[2,1] if count==4 else [],rowWeights=[3,2] if count==4 else [])},preferences=dict(behaviour=dict(confirmQuit=False,closeToTray=False,routeLinks=False,keepAllRunning=False),network=dict(blockAds=False),notifications=dict(enabled=False,push=False)))

def wait(check, process, label, seconds=30):
    end = time.monotonic()+seconds
    while time.monotonic()<end:
        if process.poll() is not None:
            raise RuntimeError(f"App exited with {process.returncode} before {label}")
        if value:=check():
            return value
        time.sleep(.04)
    raise RuntimeError(f"Timed out waiting for {label}")

def packet(sockpath, command=None, error=False):
    try:
        with socket.socket(socket.AF_UNIX,socket.SOCK_STREAM) as sock:
            sock.settimeout(3)
            sock.connect(str(sockpath))
            with sock.makefile("rb") as stream:
                data=json.loads(stream.readline())
                if command:
                    sock.sendall((json.dumps(dict(type="command",command=command))+"\n").encode())
                    if command["type"]=="focus-service" and data["state"].get("focusedServiceId")!=command["serviceId"]:
                        while True:
                            row=json.loads(stream.readline())
                            if row["type"]=="error": raise RuntimeError(row["error"])
                            if row.get("state",{}).get("focusedServiceId")==command["serviceId"]:return row["state"]
                    if error:
                        while True:
                            reply=json.loads(stream.readline())
                            if reply["type"]=="error":return reply

                return data["state"]
    except (ConnectionRefusedError,FileNotFoundError):
        return None

def process_sample(pid):
    listing=subprocess.check_output(["/bin/ps","-axo","pid=,ppid=,rss=,time="],text=True)
    rows=[line.split() for line in listing.splitlines() if len(line.split())==4]
    family={str(pid)}
    while relatives:={r[0] for r in rows if r[1] in family}-family:
        family.update(relatives)
    resident=0; cpu={}
    for child,parent,rss,used in rows:
        if child in family:
            resident+=int(rss)
            seconds=0
            for part in used.split(":"):seconds=seconds*60+float(part)
            cpu[child]=seconds
    return resident,cpu

def run_app(app,home,profiles,server,count,verify=False,*,is_native):
    profile=profiles[is_native]
    server.seen.clear()
    server.verify = verify
    server.keyboard.clear()
    server.rendered.clear()
    server.focused.clear()
    server.resized.clear()
    server.initial_cookie = ""
    server.draft_action = ""
    executable=plistlib.loads((app/"Contents/Info.plist").read_bytes())["CFBundleExecutable"]
    run_env=dict(os.environ,CFFIXED_USER_HOME=str(home),HANGAR_USER_DATA=str(profile))
    run_env.pop("ELECTRON_RUN_AS_NODE",None)
    path=profile/"control.sock"
    started=time.monotonic()
    with (home/"launch.log").open("ab") as log:
        proc=subprocess.Popen([str(app/"Contents/MacOS"/executable)],env=run_env,stdin=subprocess.DEVNULL,stdout=log,stderr=log)
        try:
            wait(lambda:packet(path),proc,"owner control socket")
            wait(lambda:all(server.rendered.get(str(i)) for i in range(count)),proc,"rendered loopback pages")
            metrics=dict(launch_ms=round((time.monotonic()-started)*1000),layout=count)
            assert stat.S_IMODE(path.stat().st_mode)==0o600
            state=packet(path)
            assert len(state["services"])==5 and state["activeWorkspaceId"]=="test"
            packet(path,dict(type="show-window"))
            if verify:
                if not home.name.startswith("hg-bench-"):
                    def compact():
                        outer=json.loads((profile/"workspace.json").read_text())
                        return json.loads(outer["workspace"])["config"]["preferences"].get("appearance",{}).get("compactRail",False)
                    old=compact()
                    pressed=subprocess.check_output([str(CONTRACT),"sidebar",str(proc.pid),str(app)],text=True).strip()
                    metrics["sidebar_button"]=pressed
                    if pressed=="pressed":wait(lambda:compact()!=old,proc,"sidebar toggle persistence")
                assert not any(k in json.dumps(state) for k in ["databaseKey","inputJson","bodyText"])
                before=len(server.rendered["1"])
                packet(path,dict(type="reload-service",serviceId="fixture-1"))
                wait(lambda:len(server.rendered["1"])>before,proc,"second connection reload")
                assert "fixture=shared" in server.rendered["1"][-1]
                assert "fixture=shared" not in server.rendered["2"][-1]
                packet(path,dict(type="open-inbox"),error=True)
                packet(path,dict(type="set-dnd",on=True,until=None))
                wait(lambda:packet(path)["dnd"],proc,"Do Not Disturb change")
            time.sleep(2)
            samples=[]
            for _ in range(3):
                rss0,cpu0=process_sample(proc.pid)
                t=time.monotonic()
                time.sleep(.6)
                rss1,cpu1=process_sample(proc.pid)
                cpu=sum(max(0,v-cpu0.get(k,v)) for k,v in cpu1.items())
                samples.append(dict(rss_mib=round(rss1/1024,1),cpu_pct=round(cpu*100/(time.monotonic()-t),1),processes=len(cpu1)))
            metrics["idle"]=samples
            switches=[]
            frame_switches=[]
            for i in [1,0,1,0]:
                start=time.monotonic()
                packet(path,dict(type="focus-service",serviceId=f"fixture-{i}"))
                wait(lambda:packet(path)["focusedServiceId"]==f"fixture-{i}",proc,f"focus switch to fixture-{i}")
                switches.append(round((time.monotonic()-start)*1000))
                end=time.monotonic()+.6
                while server.focused.get(str(i),0)<start and time.monotonic()<end: time.sleep(.008)
                frame_switches.append(round((server.focused[str(i)]-start)*1000) if server.focused.get(str(i),0)>=start else None)
            metrics["warm_focus_poll_ms"]=switches[2:]
            metrics["warm_page_focus_frame_ms"]=frame_switches[2:]
            if verify:
                for i in [1,0]:
                    packet(path,dict(type="focus-service",serviceId=f"fixture-{i}"))
                    start = time.monotonic()
                    wait(lambda:server.keyboard.get(str(i),0) > start,proc,
                         f"document.hasFocus() in fixture-{i}",seconds=3)
                metrics["document_keyboard_focus"] = [1,0]
            if count == 4:
                resize_frames = []
                for _ in range(2):
                    start = time.monotonic()
                    packet(path, dict(type="toggle-maximise-pane"))
                    deadline = start + 2
                    while server.resized.get("0", 0) < start and time.monotonic() < deadline:
                        time.sleep(.008)
                    frame = server.resized.get("0", 0)
                    resize_frames.append(round((frame-start)*1000) if frame >= start else None)
                metrics["pane_maximise_restore_frame_ms"] = resize_frames
            if not verify or home.name.startswith("hg-bench-"):
                started_resize=time.monotonic()
                change=subprocess.check_output([str(CONTRACT),"resize",str(proc.pid),str(app)],text=True).strip()
                if change=="resized":
                    until=time.monotonic()+2
                    while server.resized.get("0",0)<started_resize and time.monotonic()<until:time.sleep(.01)
                    if server.resized.get("0",0)>=started_resize:metrics["resize_helper_to_frame_ms"]=round((server.resized["0"]-started_resize)*1000)
                metrics["resize_status"]=change
                packet(path,dict(type="focus-service",serviceId="fixture-4"))
                deadline = time.monotonic()+6
                while not server.rendered.get("4") and time.monotonic()<deadline:
                    time.sleep(.05)
                if server.rendered.get("4") and packet(path)["focusedServiceId"]=="fixture-4":
                    for attempt in range(7):
                        packet(path,dict(type="sleep-service",serviceId="fixture-0"))
                        time.sleep(.5)
                        if next(s["sleeping"] for s in packet(path)["services"] if s["id"]=="fixture-0"):break
                    else:
                        metrics["wake_status"] = "Background fixture did not enter sleep"
                else:
                    metrics["wake_status"] = "Foreground replacement did not report its first rendered frame"
                if "wake_status" not in metrics:
                    n=len(server.rendered["0"])
                    peak=process_sample(proc.pid)[0]
                    wake=time.monotonic()
                    packet(path,dict(type="focus-service",serviceId="fixture-0"))
                    while (len(server.rendered["0"])==n or time.monotonic()-wake<1) and time.monotonic()-wake<12:
                        peak=max(peak,process_sample(proc.pid)[0])
                        time.sleep(.08)
                    if len(server.rendered["0"]) > n:
                        metrics["wake_peak_rss_mib"]=round(peak/1024,1)
                    else:
                        metrics["wake_status"] = "No fresh rendered frame after selecting the sleeping service"
            if verify:
                # Run on the packaged binary after timing, with no in-process
                # test hooks. The last normal poll saw a clean editor.
                count_before = len(server.rendered["0"])
                server.draft_action = "edit"
                wait(lambda: "/draft/edit" in server.seen, proc, "newly edited draft")
                refusal = packet(path, dict(type="sleep-service", serviceId="fixture-0"), error=True)
                assert "draft" in refusal["error"], refusal
                server.draft_action = "preserved"
                wait(lambda: "/draft/preserved" in server.seen, proc, "draft after immediate Sleep")
                assert len(server.rendered["0"]) == count_before, "Sleep reloaded the document"
                metrics["immediate_draft_retained"] = True
            return metrics
        except Exception:
            print("Fixture requests",sorted(server.seen),flush=True)
            if proc.poll() is None:print("Fixture socket",packet(path),flush=True)
            raise
        finally:
            if proc.poll() is None:
                try:
                    subprocess.run([str(CONTRACT),"quit",str(proc.pid),str(app)],check=True,timeout=8,stdout=subprocess.DEVNULL)
                    proc.wait(12)
                except (subprocess.SubprocessError,TimeoutError):
                    proc.terminate()
                    try:proc.wait(5)
                    except subprocess.TimeoutExpired:proc.kill();proc.wait()
                    raise RuntimeError("App did not quit cleanly")

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native",type=Path,default=NATIVE,help="Native candidate bundle to exercise")
    parser.add_argument("--compare",type=Path)
    parser.add_argument("--rounds",type=int,default=1)
    parser.add_argument("--output",type=Path,required=True)
    args=parser.parse_args()
    candidate=args.native.resolve()
    server=FixtureServer(("127.0.0.1",0),Pages)
    server.seen=set()
    server.rendered=defaultdict(list)
    server.focused={}
    server.keyboard={}
    server.resized={}
    threading.Thread(target=server.serve_forever,daemon=True).start()
    results=[]
    try:
        for n in range(args.rounds):
            for count in ([1,4] if args.compare else [4]):
                for app in ([args.compare.resolve(),candidate] if args.compare else [candidate]):
                    with temporary_home(bool(args.compare)) as home:
                        native=home/"Library/Application Support/Hangar Native"
                        electron=home/"electron"
                        for p in (native,electron):p.mkdir(parents=True)
                        config=electron/"config.json"
                        config.write_text(json.dumps(fixture(server.server_port,count)))
                        profile=native/"workspace.json"
                        subprocess.run([str(CONTRACT),str(candidate/"Contents/Resources/catalog.json"),str(config),str(profile)],check=True)
                        try:
                            metrics=run_app(app,home,{True:native,False:electron},server,count,verify=not args.compare,is_native=app==candidate)
                            if not args.compare:
                                resumed=run_app(app,home,{True:native,False:electron},server,count,verify=True,is_native=True)
                                assert resumed["layout"]==4 and "fixture=shared" in server.initial_cookie, "Lost persistent browser store on restart"
                                metrics["restart"] = {
                                    "document_keyboard_focus": resumed["document_keyboard_focus"],
                                    "sidebar_button": resumed["sidebar_button"],
                                    "shared_cookie_recovered": True,
                                }
                            results.append(dict(app="native" if app==candidate else "electron",round=n+1,**metrics))
                            args.output.write_text(json.dumps(results,indent=2)+"\n")
                        except Exception:
                            # Only the synthetic fixture and diagnostic messages are involved.
                            if (home/"launch.log").exists():print((home/"launch.log").read_bytes()[-4000:].decode(errors="replace"),flush=True)
                            raise
    finally:server.shutdown();server.server_close()
if __name__=="__main__":main()
