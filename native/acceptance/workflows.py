"""Exercise the actual signed app with synthetic provider pages and private browser stores."""
import argparse
import collections
import hashlib
from http.server import BaseHTTPRequestHandler
import json
import os
from pathlib import Path
import sqlite3
import socket
import ssl
import subprocess
import threading
import time

from workspace import BUILD, CONTRACT, FixtureServer, fixture, packet, temporary_home, wait

HOSTS = ('app.slack.com', 'fixture.slack.com', 'drive.google.com', 'docs.google.com', 'forms.gle', 'accounts.google.com',
         'meet.google.com', 'teams.microsoft.com', 'calendar.google.com', 'outlook.office.com', 'mail.google.com', 'chat.google.com')
PAGES = Path(__file__).with_name('workflow_pages.html').read_bytes()


class Pages(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_CONNECT(self):
        # This listener only serves fixed fixture content. It never connects to a destination.
        if self.path not in {host + ':443' for host in getattr(self.server, 'hosts', HOSTS)}:
            self.send_response_only(403)
            self.end_headers()
            return
        self.send_response_only(200)
        self.end_headers()
        try:
            with self.server.tls.wrap_socket(self.connection, server_side=True) as channel:
                type(self)(channel, self.client_address, self.server)
        except (ssl.SSLError, OSError):
            pass

    def do_GET(self):
        path = self.path.split('?', 1)[0]
        host = self.headers.get('Host')
        if path == '/fixture/redirect':
            self.send_response(302)
            self.send_header('Location', 'https://example.org/path?entry=a%2Bb#part')
            self.end_headers()
            return
        if host == 'forms.gle' and path in ('/FIXTURE','/ACCESS'):
            self.send_response(302)
            target = ('https://accounts.google.com/fixture-sign-in' if path == '/ACCESS' else
                      'https://docs.google.com/forms/d/e/FIXTURE/viewform?entry.1=a%2Bb#part')
            self.send_header('Location', target)
            self.end_headers()
            return
        if host == "accounts.google.com" and path == "/fixture-sign-in":
            self.server.events["request-signin", "1"] += 1
        data = PAGES
        if path.startswith('/fixture/event/'):
            event, ok = path.split('/')[-2:]
            self.server.events[event, ok] += 1
            data = b''
        elif path.startswith('/fixture/next/'):
            command, serial = self.server.commands.get(path.split('/')[-1], ('', 0))
            data = json.dumps(dict(command=command, serial=serial)).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json' if path.startswith('/fixture/next/') else 'text/html')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def fixture_tls(home, directory, stores, hosts=HOSTS):
    # Trust this expendable server's leaf only in these newly created Chromium profiles.
    # The host keychain and the installed application's daily profile are never opened.
    config = home / 'openssl.cnf'
    config.write_text('[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=leaf\n'
                      '[dn]\nCN=Hangar local workflow fixture\n[leaf]\nbasicConstraints=critical,CA:FALSE\n'
                      'extendedKeyUsage=serverAuth\nsubjectAltName=' + ','.join('DNS:' + h for h in hosts))
    cert, key = home / 'leaf.pem', home / 'fixture.key'
    subprocess.run(['openssl', 'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1', '-sha256',
                    '-config', config, '-keyout', key, '-out', cert], check=True, capture_output=True)
    der = ssl.PEM_cert_to_DER_cert(cert.read_text())
    for store in stores:
        profile = directory / 'Chromium' / store
        profile.mkdir(parents=True)
        with sqlite3.connect(profile / 'ServerCertificate') as db:
            db.execute('CREATE TABLE certificates(sha256hash_hex TEXT PRIMARY KEY, der_cert BLOB NOT NULL, trust_settings BLOB NOT NULL)')
            db.execute('INSERT INTO certificates VALUES(?,?,?)',
                       (hashlib.sha256(der).hexdigest(), der, bytes.fromhex('0a020803')))
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.load_cert_chain(cert, key)
    return tls


def setup(app, home, server, google_accounts, teams_accounts, capture=False, chat_files=False):
    cfg = fixture(server.server_port, 4)
    definitions = [('gdrive','google','https://drive.google.com/fixture/drive-A'),
                   ('gdocs','google','https://docs.google.com/fixture/docs'),
                   ('slack','slack','https://app.slack.com/client/T1/C1'),
                   ('gdrive','google','https://drive.google.com/fixture/drive-B'),
                   ('gsheets','google','https://docs.google.com/fixture/sheets')]
    for i, (service, (catalog, provider, url)) in enumerate(zip(cfg['services'], definitions)):
        group = [0, 0, 1, 2, 0][i]
        if group == 2 and google_accounts == 1:
            group, url = 0, 'https://drive.google.com/fixture/secondary'
        account = cfg['accounts'][group]
        account.update(provider=provider, label=['Fixture A','Fixture Slack','Fixture B'][group])
        service.update(catalogId=catalog, accountId=account['id'], url=url)
        service.pop('allowedHosts')
    for catalog, host in [('meet','meet.google.com'), ('teams','teams.microsoft.com'), ('gcal','calendar.google.com')]:
        if catalog == 'teams' and not teams_accounts: continue
        sid = 'fixture-' + str(len(cfg['services']))
        account = 'teams-account' if catalog == 'teams' else 'a0'
        if catalog == 'teams':
            cfg['accounts'].append(dict(id=account,label='Fixture Teams',provider='microsoft',partition='persist:fixture-teams'))
        cfg['services'].append(dict(cfg['services'][0],id=sid,name=catalog,catalogId=catalog,
                                    accountId=account,url='https://'+host+'/fixture/'+catalog))
        cfg['workspaces'][0]['items'].append(dict(kind='service', id=sid))
    if teams_accounts == 2:
        cfg['accounts'].append(dict(id='teams-B', label='Second Teams', provider='microsoft', partition='persist:teams-b'))
        for catalog, url in [('teams','https://teams.microsoft.com/fixture/teams-B'),
                             ('outlook','https://outlook.office.com/fixture/outlook')]:
            sid = 'fixture-' + str(len(cfg['services']))
            cfg['services'].append(dict(cfg['services'][0], id=sid, name=catalog, catalogId=catalog,
                                        accountId='teams-B', url=url))
            cfg['workspaces'][0]['items'].append(dict(kind='service', id=sid))
    if chat_files:
        cfg['services'].append(dict(cfg['services'][0], id='gmail-files', name='Gmail',
                                    catalogId='gmail', accountId='a0', url='https://mail.google.com/fixture/gmail'))
        cfg['workspaces'][0]['items'].append(dict(kind='service', id='gmail-files'))
    if capture:
        cfg['accounts'].append(dict(id='slack-B', label='Second Slack', provider='slack', partition='persist:slack-b'))
        for account, url in [('slack-B', 'https://app.slack.com/fixture/slack-B'),
                             ('a1', 'https://fixture.slack.com/fixture/slack-site')]:
            sid = 'fixture-' + str(len(cfg['services']))
            cfg['services'].append(dict(cfg['services'][2], id=sid, accountId=account, url=url))
            cfg['workspaces'][0]['items'].append(dict(kind='service', id=sid))
    cfg['preferences']['behaviour']['routeLinks'] = True
    cfg['preferences']['network']['proxy'] = dict(mode='http', host='127.0.0.1', port=server.server_port)
    directory = home/'Library/Application Support/Hangar Native'
    directory.mkdir(parents=True)
    src = home/'fixture.json'
    src.write_text(json.dumps(cfg))
    store = directory/'workspace.json'
    subprocess.run([CONTRACT, app/'Contents/Resources/catalog.json', src, store], check=True)
    workspace = json.loads(json.loads(store.read_text())['workspace'])
    server.tls = fixture_tls(home, directory, workspace['stores'].values())
    return directory


def run(app, baseline=False, google_accounts=2, teams_accounts=2, in_process=False, chat_files=False,
        sign_in_only=False, verify_store="A"):
    with temporary_home(False) as home, FixtureServer(('127.0.0.1',0), Pages) as server:
        server.commands = {}
        server.events = collections.Counter()
        directory = setup(app, home, server, google_accounts, teams_accounts, chat_files=chat_files)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        sock = directory/'control.sock'
        env = dict(os.environ, CFFIXED_USER_HOME=str(home))
        if in_process:
            env.update(WORKFLOW_INPUT='1', PLACEMENT_MODE='standard', PLACEMENT_OUTPUT=str(home))
            env['WORKFLOW_TEST_BROWSER_HANDOFF'] = '1'
        with (home/'fixture.log').open('w') as log:
            proc = subprocess.Popen([app/'Contents/MacOS/Hangar'], env=env, stdout=log, stderr=log)
        def input_action(action):
            if in_process:
                request, response = home/'action', home/'response'
                staged = home/'action.tmp'
                staged.write_text(action)
                staged.replace(request)
                wait(response.exists, proc, action, seconds=8)
                result = response.read_text()
                response.unlink()
                return result
            return subprocess.check_output([BUILD/'workflow-input', str(proc.pid), app, action], text=True).strip()
        def seen(event):
            return server.events[event, '1']
        def command(page, name):
            seq = server.commands.get(page, (None, 0))[1] + 1
            server.commands[page] = (name, seq)
        def sleep_saved_page(index, page):
            service = 'fixture-' + str(index)
            idle = seen('idle-' + page)
            command(page,'idle')
            wait(lambda:seen('idle-' + page)>idle,proc,'saved fixture draft')
            def sleeping():
                packet(sock,dict(type='sleep-service',serviceId=service))
                return any(v['sleeping'] for v in packet(sock)['services'] if v['id']==service)
            wait(sleeping,proc,'sleep ' + page,seconds=15)
        def click(index, page, action):
            service = index if isinstance(index, str) else 'fixture-' + str(index)
            def focus():
                try:
                    return packet(sock, dict(type='focus-service', serviceId=service))['focusedServiceId'] == service
                except socket.timeout:
                    return False
            wait(focus, proc, 'focus ' + page, seconds=12)
            packet(sock, dict(type='show-window'))
            count = seen('armed')
            command(page, action)
            wait(lambda: seen('armed') > count, proc, page + ' ' + action + ' fixture button focus')
            if in_process:
                prefix = {'modified':'command-click-', 'middle':'middle-click-'}.get(action, 'page-click-')
                input_action(prefix + service)
            else:
                time.sleep(.12)
                input_action('enter')
        try:
            wait(lambda: packet(sock), proc, 'workspace')
            wait(lambda: seen('ready-drive-A') and seen('ready-slack'), proc, 'synthetic HTTPS pages', seconds=12)
            print(('AppKit fixture' if in_process else 'Signed release') + ' loaded local Drive and Slack pages', flush=True)
            if in_process: input_action('prepare')
            if sign_in_only:
                packet(sock, dict(type='focus-service', serviceId='fixture-6'))
                wait(lambda: seen('ready-teams'), proc, 'switch away from Drive')
                click(0, 'drive-A', 'signin')
                wait(lambda: seen('pressed-signin'),proc,'Drive link after returning',seconds=8)
                wait(lambda:seen('access-prompt-A'),proc,'account verification stayed in the first Google profile',seconds=12)
                assert not seen('access-prompt-B')
                assert not (home/'browser-handoff').exists(), 'Account verification left the app'
                print('Account verification stayed in the fixture browser', flush=True)
                return
            if chat_files:
                click(2,'slack','history')
                wait(lambda:seen('pushed-slack'),proc,'Slack fixture in place')
                command('slack','idle')
                wait(lambda:seen('idle-slack'),proc,'clean document')
                time.sleep(2.7)
                command('slack','edit-now')
                wait(lambda:seen('edited-slack'),proc,'new draft')
                refusal = packet(sock,dict(type='sleep-service',serviceId='fixture-2'),error=True)
                assert 'draft' in refusal['error'], refusal
                assert input_action('sync-unchanged') == 'preserved'
                assert input_action('sync-remove') == 'preserved'
                assert input_action('import-remove') == 'preserved'
                print('Immediate sleep, sync and import retained the original page',flush=True)
                outside = 'https://example.org/path?entry=a%2Bb#part'
                drive = 'https://drive.google.com/drive/folders/abc?key=x%2By#part'
                form = 'https://docs.google.com/forms/d/e/FIXTURE/viewform?entry.1=a%2Bb#part'
                doc = 'https://docs.google.com/document/d/HANGAR-TEST/edit?resourcekey=a%2Bb#bookmark'
                office = 'https://test.sharepoint.com/:w:/r/sites/work/Shared%20Documents/test.docx?e=a%2Bb#part'
                record = home/'browser-handoff'
                expected = []
                for idx, page, action, url in [(2,'slack','delayed-outside',outside),
                        (2,'slack','delayed-drive',drive), (2,'slack','delayed-file',doc),
                        (2,'slack','outside',outside), (2,'slack','sameTab','https://app.slack.com/fixture/another'),
                        (2,'slack','modified','https://app.slack.com/fixture/internal'),
                        (2,'slack','middle','https://app.slack.com/fixture/internal'),
                        (2,'slack','redirect',outside),
                        (2,'slack','form',form), (0,'drive-A','newform',form), (0,'drive-A','form',form),
                        (3,'drive-B','short','https://forms.gle/FIXTURE'), (0,'drive-A','drive',drive),
                        (0,'drive-A','doc','https://docs.google.com/document/d/FIXTURE'),
                        (0,'drive-A','sheet','https://docs.google.com/spreadsheets/d/FIXTURE'),
                        ('gmail-files','chat','outside',outside), ('gmail-files','chat','chatnew',doc),
                        ('gmail-files','chat','chatdoc',doc), ('gmail-files','chat','delayed-file',doc),
                        (6,'teams','office',office), (6,'teams','card',office), (6,'teams','delayed-file',doc)]:
                    close_count = seen('file-window-closed')
                    click(idx, page, action)
                    expected.append(url)
                    wait(lambda: record.exists() and record.read_text().splitlines() == expected,
                         proc, page + ' ' + action + ' exact browser handoff', seconds=9)
                    if action.startswith('delayed-'):
                        wait(lambda: seen('file-window-closed') > close_count, proc, 'file popup cleanup')
                    count = seen('draft')
                    command(page, 'inspect')
                    wait(lambda: seen('draft') > count, proc, 'original chat and draft')
                    print(page, action, 'opened once and retained the draft', flush=True)
                time.sleep(.35)
                assert record.read_text().splitlines() == expected, 'duplicate handoff'
                assert input_action('forms') == '0'
                # Drive A returns to a pane previously occupied by Teams. Drive B
                # stays visible throughout. Check which store reaches verification.
                click(0 if verify_store == 'A' else 3, 'drive-' + verify_store, 'signin')
                wait(lambda: seen('pressed-signin'), proc, 'Drive sign-in link activation', seconds=8)
                wait(lambda:seen('access-prompt-' + verify_store),proc,'account verification used the selected Google profile')
                assert not seen('access-prompt-' + ('B' if verify_store == 'A' else 'A'))
                assert record.read_text().splitlines() == expected
                print('Account verification stayed in profile', verify_store, 'after 22 handoffs', flush=True)
                return
            if not teams_accounts:
                click(2,'slack','invite')
                wait((home/'browser-handoff').exists,proc,'default browser handoff of exact invite')
                assert packet(sock)['focusedServiceId'] == 'fixture-2'
                print('Zero Teams accounts handed the intact invite to the browser opener', flush=True)
                return
            if google_accounts == 1:
                # Establish the synthetic login before closing the browser that owns it.
                packet(sock,dict(type='focus-service',serviceId='fixture-6'))
                wait(lambda:seen('ready-teams'),proc,'signed-in Teams fixture')
                sleep_saved_page(6,'teams')
                click(2,'slack','invite')
                wait(lambda:seen('teams-invite-A'),proc,'invite into sole background Teams account',seconds=12)
                assert packet(sock)['focusedServiceId'] == 'fixture-2'
                input_action('close-teams')
                print('An invite opened the sleeping Teams connection without replacing Slack', flush=True)
                return
            if baseline:
                click(0,'drive-A','form')
                wait(lambda: seen('form-A'),proc,'installed Drive navigation')
                print('Installed Drive loaded Forms in place; temporary windows:', input_action('forms'), flush=True)
                click(2,'slack','direct')
                wait(lambda:seen('joined'),proc,'installed direct join')
                packet(sock,dict(type='reload-service',serviceId='fixture-2'))
                time.sleep(.5)
                print('Installed Join reloaded the call instead of the original conversation:',
                      seen('joined') > 1,flush=True)
                click(3,'drive-B','sheet')
                wait(lambda:seen('sheet'),proc,'installed shared-host Sheets routing')
                assert packet(sock)['focusedServiceId'] == 'fixture-3'
                print('Installed Drive also consumed a Sheets link with routing enabled',flush=True)
                return
            click(2,'slack','popup')
            wait(lambda:seen('started'),proc,'provider-created Start popup with opener and account',seconds=8)
            closed = seen('closed')
            command('slack','close-popup')
            wait(lambda:seen('closed')>closed,proc,'provider popup closed')
            click(2,'slack','popup-join')
            wait(lambda:seen('opener') and seen('joined'),proc,'provider-created Join popup',seconds=8)
            closed = seen('closed')
            command('slack','close-popup')
            wait(lambda:seen('closed')>closed,proc,'provider popup closed')
            before = seen('joined')
            click(2,'slack','direct')
            wait(lambda:seen('joined')>before,proc,'direct join')
            click(2,'slack','direct')
            time.sleep(.6)
            assert seen('joined') == before + 1
            command('call','focus')
            wait(lambda:seen('call-focused'),proc,'existing call window regained document focus')
            input_action('close-call')
            before = seen('joined')
            click(2,'slack','direct')
            wait(lambda:seen('joined')>before,proc,'direct huddle retry after close')
            input_action('close-call')
            click(2,'slack','inline')
            wait(lambda:seen('inline'),proc,'inline start')
            command('slack','inspect')
            wait(lambda:seen('draft')>=1,proc,'Slack draft')
            assert seen('ready-slack') == 1
            print('Slack passed inline, blank popup, populated popup, repeated focus and retry after close',flush=True)
            for idx, name in [(5,'meet'),(6,'teams')]:
                click(idx,name,'popup')
                wait(lambda:seen(('started-' if name == 'teams' else 'refused-')+name),proc,name+' popup policy')
                if name == 'teams':
                    wait(lambda:any(v.get('meeting',{}).get('inCall') for v in packet(sock)['services']
                                    if v['id']=='fixture-6'),proc,'Teams popup meeting controls',seconds=15)
                    closed = seen('closed')
                    command(name,'close-popup')
                    wait(lambda:seen('closed')>closed,proc,'Teams popup closed')
                if name == 'teams':
                    # Teams is awake behind Slack when its own incoming-call action becomes available.
                    packet(sock,dict(type='focus-service',serviceId='fixture-2'))
                    command('teams','ring')
                    wait(lambda:seen('ringing-teams'),proc,'awake Teams received fixture call behind Slack')
                    click(idx,name,'answer')
                else:
                    click(idx,name,'inline')
                wait(lambda:seen(('answered-' if name == 'teams' else 'inline-')+name),proc,name+' inline controls')
                wait(lambda:any(v.get('meeting',{}).get('inCall') for v in packet(sock)['services']
                                if v['id']=='fixture-'+str(idx)),proc,name+' native meeting observation',seconds=15)
            packet(sock,dict(type='focus-service',serviceId='fixture-2'))
            command('teams','idle')
            wait(lambda:seen('idle-teams'),proc,'background Teams draft saved')
            time.sleep(2.2)
            refusal = packet(sock,dict(type='sleep-service',serviceId='fixture-6'),error=True)
            assert 'capture' in refusal['error'], refusal
            packet(sock,dict(type='focus-service',serviceId='fixture-8'))
            wait(lambda:seen('ready-teams-B'),proc,'second synthetic Teams login')
            click(9,'outlook','newinvite')
            wait(lambda:seen('teams-invite-B'),proc,'Outlook invite in matching Teams store',seconds=12)
            before = seen('invite-focus')
            click(9,'outlook','invite')
            wait(lambda:seen('invite-focus')>before,proc,'same invite raised its existing window')
            assert seen('teams-invite-B') == 1
            input_action('close-teams')
            before = seen('draft')
            command('outlook','inspect')
            wait(lambda:seen('draft')>before,proc,'Outlook draft')
            click(2,'slack','invite')
            time.sleep(.4)
            input_action('escape')
            click(2,'slack','invite')
            time.sleep(.4)
            input_action('enter')
            wait(lambda:seen('teams-invite-A'),proc,'Teams chooser selected first account')
            input_action('close-teams')
            print('Teams passed inline and popup calls, account selection, focus reuse, and draft preservation',flush=True)
            click(7,'gcal','reminders')
            wait(lambda:seen('reminders'),proc,'Calendar reminders returned without dialogs',seconds=6)
            print('Calendar reminder variants passed through the Chromium dialog handler', flush=True)
            click(7,'gcal','history')
            wait(lambda:seen('pushed-gcal'),proc,'same-page history added')
            wait(lambda:input_action('back-state-fixture-7') == 'enabled',proc,'Back became enabled')
            input_action('back-press-fixture-7')
            wait(lambda:seen('back-gcal'),proc,'same-page Back')
            wait(lambda:input_action('back-state-fixture-7') == 'disabled',proc,'first entry disabled')
            click(7,'gcal','next')
            wait(lambda:seen('ready-history'),proc,'ordinary document navigation')
            shown = seen('shown-gcal')
            input_action('back-press-fixture-7')
            wait(lambda:seen('shown-gcal')>shown,proc,'Back returned to previous document')
            click(7,'gcal','history')
            wait(lambda:input_action('back-state-fixture-7') == 'enabled',proc,'history before sleep')
            sleep_saved_page(7,'gcal')
            assert input_action('back-state-fixture-7') == 'disabled'
            packet(sock,dict(type='focus-service',serviceId='fixture-2'))
            packet(sock,dict(type='focus-service',serviceId='fixture-7'))
            wait(lambda:any(not v['sleeping'] for v in packet(sock)['services'] if v['id']=='fixture-7'),
                 proc,'wake calendar')
            assert input_action('back-state-fixture-7') == 'disabled'
            print('The visible Back button passed browser and same-page history checks',flush=True)
        except Exception:
            print('Fixture observations:', dict(server.events), 'process:', proc.poll(), flush=True)
            if proc.poll() is None:
                print(input_action('summary'),flush=True)
            print((home/'fixture.log').read_text()[-1800:], flush=True)
            raise
        finally:
            if proc.poll() is None:
                # Only the test process uses this disposable profile; an active fake call may prompt on Quit.
                proc.terminate()
                try: proc.wait(4)
                except subprocess.TimeoutExpired: proc.kill(); proc.wait()
            server.shutdown()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app',type=Path,default=BUILD/'Hangar.app')
    parser.add_argument('--baseline',action='store_true')
    parser.add_argument('--in-process', action='store_true', help='Use the AppKit placement contract bundle for input')
    parser.add_argument('--chat-files', action='store_true', help='Verify disposable chat document handoffs with the AppKit driver')
    parser.add_argument('--account-window', action='store_true', help='Isolate the provider sign-in popup check')
    parser.add_argument('--verify-store', choices=['A','B'], default='A',
                        help='After the file checks, verify the reattached (A) or continuously visible (B) Drive account')
    parser.add_argument('--invite-variants', action='store_true', help='Test invites with one sleeping account and no Teams account')
    args = parser.parse_args()
    if args.invite_variants:
        for count in (1, 0):
            run(BUILD/'placement-contract/Hangar.app', google_accounts=1, teams_accounts=count, in_process=True)
        raise SystemExit(0)
    if args.account_window:
        run(BUILD/'placement-contract/Hangar.app', in_process=True, chat_files=True, sign_in_only=True)
        raise SystemExit(0)
    if args.chat_files:
        run(BUILD/'placement-contract/Hangar.app', in_process=True, chat_files=True, verify_store=args.verify_store)
        raise SystemExit(0)
    app = BUILD/'placement-contract/Hangar.app' if args.in_process else args.app.resolve()
    run(app, args.baseline, in_process=args.in_process)
    if not args.baseline:
        run(app, google_accounts=1, teams_accounts=1, in_process=args.in_process)
        if args.in_process:
            run(app, google_accounts=1, teams_accounts=0, in_process=True)
