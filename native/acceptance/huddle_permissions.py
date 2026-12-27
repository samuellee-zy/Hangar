"""Verify Slack capture prompts and live tracks in the signed app's disposable profiles."""
import argparse
import collections
import json
import os
from pathlib import Path
import subprocess
import threading
import time

from workflows import BUILD, CONTRACT, FixtureServer, Pages, packet, setup, temporary_home, wait

ALLOW = 'Always allow for this site'
SITE = 'https://app.slack.com'


def run(app, os_denied):
    subprocess.run(['codesign', '--verify', '--deep', '--strict', app], check=True)
    with temporary_home(False) as home, FixtureServer(('127.0.0.1', 0), Pages) as server:
        server.commands = {}
        server.events = collections.Counter()
        directory = setup(app, home, server, 1, 0, capture=True)
        stores = json.loads(json.loads((directory/'workspace.json').read_text())['workspace'])['stores']
        sock = directory/'control.sock'
        threading.Thread(target=server.serve_forever, daemon=True).start()
        proc = None
        seq = 0

        if os_denied:
            # Model an installation where Chromium has already allowed this site.
            mic = {SITE + ':443,*': {'setting': 1}}
            prefs = {'profile': {'content_settings': {'exceptions': {'media_stream_mic': mic}}}}
            (directory/'Chromium'/stores['a1']/'Preferences').write_text(json.dumps(prefs))

        def launch():
            nonlocal proc
            server.commands.clear()
            server.events.clear()
            with (home/'fixture.log').open('a') as log:
                proc = subprocess.Popen([app/'Contents/MacOS/Hangar'],
                                        env=dict(os.environ, CFFIXED_USER_HOME=str(home)), stdout=log, stderr=log)
            wait(lambda: packet(sock) and seen('ready-slack'), proc, 'Slack conversation')
            focus(2)

        def quit_app():
            server.commands.clear()
            subprocess.run([CONTRACT, 'quit', str(proc.pid), app], check=True)
            if proc.wait(15) != 0:
                raise RuntimeError('Hangar exited abnormally')

        def focus(index):
            packet(sock, dict(type='focus-service', serviceId=f'fixture-{index}'))
            packet(sock, dict(type='show-window'))

        def seen(event):
            return server.events[event, '1']

        def event(name, old=0):
            wait(lambda: seen(name) > old, proc, name, seconds=18)

        def send(page, cmd):
            nonlocal seq
            seq += 1
            server.commands[page] = (cmd, seq)
            return seq

        def ax(action):
            return subprocess.check_output([BUILD/'workflow-input', str(proc.pid), app, action],
                                           text=True, timeout=10).strip()

        def control(action, title):
            wait(lambda: ax(action + ' ' + title) == 'found', proc, action + ' ' + title, seconds=10)

        def click(page, cmd):
            old = seen('armed')
            send(page, cmd)
            event('armed', old)
            ax('enter')

        def prompt(device='microphone', decision=ALLOW, site=SITE):
            control('find', f'Allow {site} to use your {device}?')
            if decision:
                control('press', decision)

        def track(page, serial, index=0, denied=False):
            event(('NotAllowedError-' if denied else 'live-') + f'{page}-{serial}-{index}')

        def reset():
            control('press', 'Settings')
            control('press', 'Connections')
            control('press', 'edit-connection-fixture-2')
            control('press', 'Reset microphone and camera permissions')
            control('find', 'Permissions reset for ' + SITE + ' · Fixture Slack')
            control('press', 'Cancel')
            control('press', 'Done')
            event('cookie-' + str(send('slack', 'cookie')))

        try:
            launch()
            if os_denied:
                # Run on a Mac with Hangar's microphone switched off in System Settings.
                serial = send('slack', 'mic')
                track('slack', serial, denied=True)
                assert ax('find ' + ALLOW) == 'absent'
                print('Microphone denied with macOS access disabled', flush=True)
                return

            serial = send('slack', 'mic')
            prompt(decision='Not now')
            track('slack', serial, denied=True)

            for action, observation in [('navigate-popup', 'ready-moved'), ('close-popup', 'closed')]:
                started = seen('started')
                click('slack', 'popup')
                event('started', started)
                send('slack', 'popup-mic')
                prompt(decision=None)
                old = seen(observation)
                send('slack', action)
                event(observation, old)
                wait(lambda: ax('find ' + ALLOW) == 'absent', proc, 'dismiss orphaned capture sheet')
                if action == 'navigate-popup':
                    old = seen('closed')
                    send('slack', 'close-popup')
                    event('closed', old)
            print('Not now, popup navigation and closing allowed a fresh request', flush=True)

            # Two getUserMedia calls during one join. Only one button is pressed.
            serial = send('slack', 'join-with-mic')
            prompt()
            track('slack', serial)
            track('slack', serial, 1)
            started = seen('started')
            click('slack', 'popup')
            event('started', started)
            serial = send('slack', 'popup-mic')
            track('slack', serial)
            old = seen('closed')
            send('slack', 'close-popup')
            event('closed', old)
            click('slack', 'direct')
            event('joined')
            track('call', send('call', 'mic'))
            ax('close-call')
            print('One approval produced two live tracks and carried into both Huddle windows', flush=True)

            # The two additional Slack services use a different store and a different origin.
            for index, page, site in [(7, 'slack-B', SITE), (8, 'slack-site', 'https://fixture.slack.com')]:
                focus(index)
                event('ready-' + page)
                serial = send(page, 'mic')
                prompt(site=site)
                track(page, serial)
            focus(2)
            serial = send('slack', 'mic-camera')
            prompt('camera')
            track('slack', serial)
            track('slack', send('slack', 'mic-camera'))
            quit_app()

            # Load a pre-existing Chromium block from the second account.
            prefs_file = directory/'Chromium'/stores['slack-B']/'Preferences'
            prefs = json.loads(prefs_file.read_text())
            entries = prefs['profile']['content_settings']['exceptions']['media_stream_mic']
            entry, = [v for k, v in entries.items() if k.split(',')[0] == SITE + ':443' or k.split(',')[0] == SITE]
            entry['setting'] = 2  # Chromium CONTENT_SETTING_BLOCK
            prefs_file.write_text(json.dumps(prefs))

            launch()
            serial = send('slack', 'join-with-mic')
            track('slack', serial)
            track('slack', serial, 1)
            focus(7)
            event('ready-slack-B')
            track('slack-B', send('slack-B', 'mic'), denied=True)
            track('slack-B', send('slack-B', 'mic-camera'), denied=True)
            focus(2)
            reset()
            serial = send('slack', 'mic-camera')
            prompt('microphone and camera', 'Not now')
            track('slack', serial, denied=True)
            focus(8)
            event('ready-slack-site')
            track('slack-site', send('slack-site', 'mic'))
            focus(2)
            click('slack', 'direct')
            event('joined')
            serial = send('call', 'mic')
            # Chromium owns the durable choice in the standalone window.
            native_allow = 'Allow while visiting the site'
            control('find', native_allow)
            def approved_in_chrome():
                if seen(f'live-call-{serial}-0'):
                    return True
                # Chromium can ignore a press while its permission bubble animates in.
                if ax('press ' + native_allow) == 'found':
                    time.sleep(.5)
                return False
            wait(approved_in_chrome, proc, 'live track after Chromium approval', seconds=18)
            click('call', 'share')
            wait(lambda: any(label in ax('controls').lower()
                             for label in ['choose what to share', 'screen to share', 'entire screen']),
                 proc, 'Chromium display source picker', seconds=12)
            ax('escape')
            event('share-NotAllowedError')
            ax('close-call')
            track('slack', send('slack', 'mic'))
            quit_app()
            print('Relaunch, saved block, camera, scoped reset, Chrome approval and screen picker passed', flush=True)
        except Exception:
            print('Fixture events:', dict(server.events), flush=True)
            if proc and proc.poll() is None:
                print('Fixture controls:', ax('controls'), flush=True)
            raise
        finally:
            if proc and proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(5)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
            server.shutdown()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app', type=Path, default=BUILD/'Hangar.app')
    parser.add_argument('--os-denied', action='store_true', help='Expect macOS microphone access to be switched off')
    args = parser.parse_args()
    run(args.app.resolve(), args.os_denied)
