"""Exercise the signed Muse panel against disposable Gmail, Slack and Muse HTTPS pages."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import threading
import time
from urllib.parse import parse_qs, urlsplit

from workflows import Pages, fixture_tls
from workspace import BUILD, CONTRACT, NATIVE, FixtureServer, fixture, packet, temporary_home, wait

HOSTS = ('mail.google.com', 'app.slack.com', 'muse.ai')
CHAT = '/chat/HANGAR-TEST'
HTML = b"""<!doctype html><meta charset=utf-8><title>Hangar test</title><textarea></textarea>
<script>
const muse = location.hostname === 'muse.ai';
const page = muse ? 'Muse' : location.pathname.slice(1);
const input = document.querySelector('textarea');
const id = crypto.randomUUID();
const signedIn = document.cookie.includes('fixture=present');
const entry = location.pathname;
if (muse) {
  document.cookie = 'fixture=present; Max-Age=3600; Path=/; Secure';
  history.replaceState({}, '', '/chat/HANGAR-TEST');
}
input.value = page + ' draft';
let reply = false;
async function report() {
  const result = await fetch('/observe?' + new URLSearchParams({page, id, entry, signedIn,
    draft: input.value, focus: document.hasFocus(), width: innerWidth, reply}));
  reply ||= muse && (await result.text()) === 'reply';
}
report(); setInterval(report, 160);
</script>"""


class PanelPages(Pages):
    def do_CONNECT(self):
        if self.path.split(':', 1)[0] in HOSTS:
            self.server.connections.add(self.path)
        super().do_CONNECT()

    def do_GET(self):
        url = urlsplit(self.path)
        content = HTML
        if url.path == '/observe':
            state = {k: v[0] for k, v in parse_qs(url.query).items()}
            self.server.states[state['page']] = state
            content = b'reply' if self.server.reply else b'waiting'
        self.send_response(200)
        self.send_header('Content-Type', 'text/plain' if url.path == '/observe' else 'text/html')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(content)))
        self.end_headers()
        self.wfile.write(content)


def run():
    app = NATIVE
    with temporary_home(False) as home, FixtureServer(('127.0.0.1', 0), PanelPages) as server:
        server.hosts, server.states, server.reply = HOSTS, {}, False
        server.connections = set()
        directory = home/'Library/Application Support/Hangar Native'
        directory.mkdir(parents=True)
        socket = directory/'control.sock'
        store = directory/'workspace.json'
        cfg = fixture(server.server_port, 4)
        for i, s in enumerate(cfg['services']):
            catalog, host = ('slack', 'app.slack.com') if i == 2 else ('gmail', 'mail.google.com')
            s.update(name='Slack' if i == 2 else 'Gmail', catalogId=catalog,
                     url='https://' + host + '/page-' + str(i), allowedHosts=[host])
        other = cfg['workspaces'][0]['items'].pop()
        cfg['workspaces'].append(dict(id='other', name='Other', items=[other]))
        cfg['layouts']['other'] = dict(panes=[dict(id='other-pane', serviceId=other['id'])],
                                       focusedPaneId='other-pane', shape='columns', weights=[], rowWeights=[])
        cfg['preferences']['network']['proxy'] = dict(mode='http', host='127.0.0.1', port=server.server_port)
        source = home/'seed.json'
        source.write_text(json.dumps(cfg))
        subprocess.run([CONTRACT, app/'Contents/Resources/catalog.json', source, store], check=True)
        def config():
            return json.loads(json.loads(store.read_text())['workspace'])
        settings = config()
        trust = directory/'Chromium/muse-fixture-cert'
        browser = directory/'Chromium/Muse'
        server.tls = fixture_tls(home, directory, [*settings['stores'].values(), trust.name], HOSTS)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        def layout():
            saved = config()['config']['layouts']['test']
            return {k:v for k,v in saved.items() if k != 'focusedPaneId'}
        original = layout()
        with (home/'app.log').open('a') as log:
            def launch():
                return subprocess.Popen([app/'Contents/MacOS/Hangar'], stdout=log, stderr=log,
                                        env=dict(os.environ, CFFIXED_USER_HOME=str(home)))
            proc = launch()
            def until(check, label):
                result = wait(check, proc, label, seconds=40 if label == 'first Gmail page' else 18)
                print(label, flush=True)
                return result
            def observed(page, **fields):
                return all(server.states.get(page, {}).get(k) == v for k,v in fields.items())
            def control(action):
                result = subprocess.check_output([BUILD/'workflow-input', str(proc.pid), app,
                                                   action], text=True).strip()
                return result == 'found'
            def toggle():
                until(lambda: control('find toggle-muse'), 'Muse toolbar available')
                assert control('press toggle-muse'), 'Missing Muse toolbar button'
            def palette():
                choose('open-palette')
                until(lambda: control('find command-toggle-muse'), 'Muse command in palette')
                assert control('press command-toggle-muse')
            def choose(command, **values):
                packet(socket, dict(type=command, **values))
            def quit_app():
                subprocess.run([CONTRACT, 'quit', str(proc.pid), app], check=True)
                proc.wait(15)
            try:
                until(lambda: packet(socket) and 'page-0' in server.states, 'first Gmail page')
                # Accessibility can press a background button. A physical toolbar
                # click first makes the workspace window key.
                choose('show-window')
                until(lambda: observed('page-0', focus='true'), 'workspace ready for keyboard input')
                assert not browser.exists() and 'Muse' not in server.states
                # Trust only our loopback leaf. Hangar itself must allocate the remaining profile files.
                browser.mkdir()
                shutil.copyfile(trust/'ServerCertificate', browser/'ServerCertificate')
                toggle()
                until(lambda: observed('Muse', focus='true'), 'opening focuses Muse')
                assert layout() == original
                muse_id = server.states['Muse']['id']
                mail_id = server.states['page-0']['id']
                choose('focus-service', serviceId='fixture-2')
                until(lambda: observed('page-2', focus='true'), 'Slack focus with Muse open')
                choose('set-workspace', workspaceId='other')
                until(lambda: observed('page-4', focus='true'), 'other workspace')
                toggle()
                server.reply = True
                until(lambda: observed('Muse', reply='true'), 'reply delivered while hidden')
                palette()
                until(lambda: observed('Muse', id=muse_id, draft='Muse draft', focus='true', reply='true'),
                      'same chat, reply and draft')
                old_width = int(server.states['Muse']['width'])
                assert control('decrement Muse panel width'), 'Missing adjustable divider'
                until(lambda: int(server.states['Muse']['width']) < old_width, 'visible panel resize')
                saved_width = json.loads((directory/'muse-panel.json').read_text())['width']
                assert control('command-w')
                until(lambda: observed('page-4', focus='true'), '⌘W closes Muse and restores work focus')
                assert layout() == original
                choose('set-workspace', workspaceId='test')
                choose('focus-service', serviceId='fixture-0')
                until(lambda: observed('page-0', id=mail_id, draft='page-0 draft', focus='true'), 'original Gmail draft')
                assert layout() == original
                subprocess.run([CONTRACT, 'resize', str(proc.pid), app], check=True)
                time.sleep(.7)
                before = server.states['page-0']['width']
                toggle()
                until(lambda: observed('Muse', focus='true'), 'narrow overlay')
                assert server.states['page-0']['width'] == before and layout() == original
                assert json.loads((directory/'muse-panel.json').read_text())['chat'].endswith(CHAT)
                quit_app()
                server.states.clear()
                proc = launch()
                until(lambda: packet(socket) and 'page-0' in server.states, 'restored workspace')
                assert 'Muse' not in server.states
                toggle()
                until(lambda: observed('Muse', entry=CHAT, signedIn='true', focus='true'), 'saved account and chat URL')
                assert abs(int(server.states['Muse']['width']) + 7 - saved_width) <= 1
                print('Signed app passed palette, saved width, lazy creation, four panes, focus, two drafts, hidden reply, overlay and relaunch.')
            except Exception:
                print('Fixture connections:', server.connections, 'document states:', server.states, flush=True)
                print((home/'app.log').read_text()[-1200:], flush=True)
                if proc.poll() is None:
                    print(subprocess.run([BUILD/'workflow-input', str(proc.pid), app, 'controls'],
                                         capture_output=True, text=True).stdout, flush=True)
                raise
            finally:
                if proc.poll() is None:
                    try:
                        quit_app()
                    except (subprocess.SubprocessError, TimeoutError):
                        proc.terminate()
                        proc.wait(8)
                server.shutdown()


if __name__ == '__main__':
    run()
