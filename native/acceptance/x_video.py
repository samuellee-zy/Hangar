"""Prove a real Chromium click on a quoted X error card finds the right MP4. Loopback only."""
import gzip
import json
import os
import plistlib
import threading
from urllib.parse import urlsplit

from catalog_pages import catalog, install_fixture, start, stop
from workflows import Pages, fixture_tls
from workspace import FixtureServer, NATIVE, packet, temporary_home, wait

MP4 = "https://video.twimg.com/ext_tw_video/456/pu/vid/avc1/160x90/example.mp4?tag=1"
HTML = b"""<!doctype html><meta charset=utf-8><title>Synthetic timeline</title>
<style>body{margin:0} .media{width:320px;height:180px;box-sizing:border-box;padding-top:75px;text-align:center;background:#ddd}</style>
<article><a href="/example/status/123"><time></time></a>
  <div data-testid="quoteTweet"><div class="media">
    <span>The media could not be played.</span><div><button>Reload</button></div>
  </div></div>
</article>
<script>
(async () => {
  const read = async name => {
    const r = await fetch('/i/api/graphql/local/' + name, {method: name === 'HomeLatestTimeline' ? 'POST' : 'GET'});
    const j = await r.json();
    if (j.padding.length !== 150000) throw Error();
  };
  await read('HomeTimeline');
  await read('UnrelatedOperation');
  await new Promise(resolve => setTimeout(resolve, 200));
  document.querySelector("article").id = "synthetic-video-case";
  fetch('/loaded');
})().catch(()=>fetch('/bad-response'));
</script>"""


class XSite(Pages):
    def do_POST(self):
        if self.path != "/i/api/graphql/local/HomeLatestTimeline":
            return self.send_error(400)
        self.do_GET()

    def do_GET(self):
        path = urlsplit(self.path).path
        if self.headers["Host"].split(":")[0] != "x.com":
            return self.send_error(403)
        if path in ("/loaded", "/bad-response"):
            self.server.result = path
            self.send_response(204)
            self.end_headers()
            return
        if path == "/home":
            data = HTML.replace(b"HomeTimeline", b"HomeLatestTimeline") if self.server.case == "post" else HTML
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
        elif path.startswith("/i/api/graphql/local/"):
            source = MP4 if path.endswith(("/HomeTimeline", "/HomeLatestTimeline")) else MP4.replace("example", "ignored")
            if self.server.case == "unavailable" and source == MP4:
                source += "&token=synthetic"
            media = {"video_info": {"variants": [{"content_type": "video/mp4", "url": source}]}}
            quoted = {"legacy": {"id_str": "789", "extended_entities": {"media": [media]}}}
            post = {"legacy": {"id_str": "123"}, "quoted_status_result": {"result": quoted}}
            data = gzip.compress(json.dumps({"data": {"items": [post]}, "padding": "x"*150000}).encode())
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Encoding", "gzip")
        else:
            return self.send_error(404)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def run(app, case):
    if plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"] != "dev.hangar.mac.fixture":
        raise ValueError("Use a disposable Hangar fixture")
    index = {entry["id"]: entry for entry in catalog(app)}
    with temporary_home(False) as home, FixtureServer(("127.0.0.1", 0), XSite) as server:
        folder = install_fixture(app, home, [index["gmail"], index["gcal"], index["x"]], server.server_port, initial=2)
        stores = json.loads(json.loads((folder / "workspace.json").read_text())["workspace"])["stores"]
        server.hosts, server.result, server.case = ["x.com"], None, case
        server.tls = fixture_tls(home, folder, stores.values(), server.hosts)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        os.environ.update(HANGAR_PUBLIC_CHECK="1", HANGAR_X_VIDEO_FIXTURE="1")
        proc, sock = start(app, home, folder, background=True)
        observed = set()
        try:
            def video_ready():
                state = packet(sock)["services"][2].get("publicPage")
                observed.add(str(state))
                if state in ("video-player-failed", "video-wrong-post", "video-mismatch"):
                    raise AssertionError(state)
                return state == ("video-no-source" if case == "unavailable" else "video-played")
            wait(lambda: server.result, proc, "X timeline", seconds=12)
            assert server.result == "/loaded", "Timeline filtering changed the response to Chromium"
            wait(video_ready, proc, "X video selection, playback and dismissal", seconds=24)
        finally:
            print("X timeline", case, server.result, "control states", sorted(observed), flush=True)
            stop(app, proc)
            server.shutdown()



if __name__ == "__main__":
    for name in ("get", "post", "unavailable"):
        run(NATIVE, name)
    print("Passed compressed X timeline, quote, trusted click, playback, close and signed URL rejection without a CDN request.")
