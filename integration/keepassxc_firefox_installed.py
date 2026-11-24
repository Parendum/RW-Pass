#!/usr/bin/env python3
"""KeePassXC-Browser → native host → Flutter → Rust, disposable Firefox.

No extension, crypto, native messaging, approval UI or vault operation is mocked.
The driver calls the installed extension's normal runtime/content-script actions.
By default it uses the signed upstream extension; --rw-pass uses the local RW Pass
fork as a temporary unsigned extension.
Linux only: requires Firefox, Xvnc, Flutter and Python; downloads the Mozilla-signed XPI and
installs marionette_driver only in a temporary virtual environment. Never uses a
personal Firefox profile, HOME, native-host manifest or vault.
"""
from __future__ import annotations
import argparse
import json
import hashlib
import hmac
import struct
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[1]
EXTENSION = 'keepassxc-browser@keepassxc.org'


def wait_for(fn, timeout=30):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        try:
            value = fn()
            if value:
                return value
        except Exception as error:
            last = error
        time.sleep(.1)
    raise TimeoutError(f'Timed out waiting for disposable browser: {last}')


def emit(**event):
    print(json.dumps(event), flush=True)
    # Only statuses and public fixture metadata are logged, never credentials.
    print('Firefox E2E '+json.dumps(event), file=sys.stderr, flush=True)


def driver():
    if sys.platform != 'linux':
        raise RuntimeError('Official Firefox E2E requires isolated Linux native-host discovery; macOS is not supported')
    from marionette_driver.marionette import Marionette
    from marionette_driver.addons import Addons
    from marionette_driver.by import By
    from marionette_driver.keys import Keys
    home = Path.home()
    if not home.name.startswith('rw-pass-browser-e2e-'):
        raise RuntimeError('Refusing to use a non-disposable HOME')
    profile = home/'firefox-profile'
    profile.mkdir()
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    (profile/'user.js').write_text(f'user_pref("marionette.port", {port});\n'
        'user_pref("browser.shell.checkDefaultBrowser", false);\n'
        'user_pref("datareporting.policy.dataSubmissionEnabled", false);\n')
    fork = os.environ.get('RW_PASS_E2E_FORK') == '1'
    extension_id = 'rw-pass-browser@ruiz.wang' if fork else EXTENSION
    install = [sys.executable, str(ROOT/'scripts/install-browser-host.py'), '--protocol',
               'rw_pass_browser' if fork else 'both']
    if not fork:
        install.append('--takeover-keepassxc')
    subprocess.run(install, check=True, stdout=sys.stderr, stderr=sys.stderr)
    log = (home/'firefox.log').open('w')
    firefox = subprocess.Popen(['firefox', '--headless', '--no-remote', '--marionette',
        '-remote-allow-system-access', '-profile', str(profile), 'about:blank'], stdout=log, stderr=log)
    server = None
    try:
        m = Marionette(port=port)
        m.raise_for_port(timeout=30)
        m.start_session()
        m.timeout.script = 75
        Addons(m).install(os.environ['RW_PASS_KPXC_XPI'], temp=fork)
        m.set_context('chrome')
        uuids = json.loads(m.execute_script('return Services.prefs.getStringPref("extensions.webextensions.uuids")'))
        m.set_context('content')
        m.navigate(f'moz-extension://{uuids[extension_id]}/options/options.html')
        options_handle = m.current_window_handle

        def js(code):
            return m.execute_async_script('const done=arguments[arguments.length-1]; '
                '(async()=>{'+code+'})().then(x=>done(JSON.stringify({value:x})))'
                '.catch(e=>done(JSON.stringify({error:String(e)})));', sandbox=None)

        def value(code):
            result = json.loads(js(code))
            if 'error' in result:
                raise RuntimeError(result['error'])
            return result.get('value')

        # Use actual extension settings to make each retrieval test deliberate.
        value('const s=await browser.runtime.sendMessage({action:"load_settings"}); '
              's.autoRetrieveCredentials=false; s.autoFillSingleEntry=false; s.autoSubmit=false; '
              's.autoCompleteUsernames=true; s.credentialSorting="sortByTitle"; '
              'await browser.runtime.sendMessage({action:"save_settings",args:s}); return true;')

        class Form(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass
            def do_GET(self):
                body = b'''<!doctype html><title>Disposable KeePassXC login</title>
                <form><input id="username" name="username" autocomplete="username">
                <input id="password" name="password" type="password" autocomplete="current-password">
                <input id="totp" name="totp" autocomplete="one-time-code">
                <button>Sign in</button></form><script>document.documentElement.dataset.submitted="false";
                document.querySelector('form').addEventListener('submit',e=>{e.preventDefault();document.documentElement.dataset.submitted="true"})</script>'''
                self.send_response(200)
                self.send_header('Content-Type', 'text/html')
                self.end_headers()
                self.wfile.write(body)
        server = ThreadingHTTPServer(('127.0.0.1', 0), Form)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        origin = f'http://127.0.0.1:{server.server_port}'
        value('window.e2eTab = await browser.tabs.create({url:'+json.dumps(origin+'/login')+',active:true}); return true;')
        form_handle = wait_for(lambda: next((handle for handle in m.window_handles if handle != options_handle), None))
        time.sleep(1)
        def dom(code):
            return value('return (await browser.tabs.executeScript(e2eTab.id,{code:'+json.dumps(code)+'}))[0];')
        def start(code):
            value('window.e2eResult=null; (async()=>{'+code+'})()'
                  '.then(x=>{window.e2eResult={done:true,value:x}}).catch(e=>{window.e2eResult={error:String(e)}}); return true;')
        def result():
            out = wait_for(lambda:value('return window.e2eResult;'),timeout=70)
            if out.get('error'):
                raise RuntimeError(out['error'])
            return out.get('value')
        def msg(action, args=None):
            body={'action':action}
            if args is not None: body['args']=args
            return 'await browser.runtime.sendMessage('+json.dumps(body)+')'
        def reload_form():
            value('await browser.tabs.reload(e2eTab.id); return true;')
            time.sleep(1)
            wait_for(lambda:dom('document.readyState === "complete" && !!document.querySelector("#password")'))
            dom('document.querySelector("form").reset(); document.querySelectorAll("input").forEach(e=>e.value=""); true')
        def form_values():
            return dom('({username:document.querySelector("#username").value,password:document.querySelector("#password").value,totp:document.querySelector("#totp").value,submitted:document.documentElement.dataset.submitted === "true"})')

        def select_dropdown(index, expected_uuids):
            # Read the actual extension's content-generated login list, not a
            # substitute chooser. Its inline dropdown uses a closed shadow root.
            logins = wait_for(lambda: value('return '+msg('get_login_list')+';'))
            assert len(logins) == 2, 'Official extension did not receive both matching logins'
            assert {login['uuid'] for login in logins} == set(expected_uuids), 'Unexpected dropdown candidates'
            assert not form_values()['password'], 'A login filled before browser selection'
            m.switch_to_window(form_handle)
            try:
                field = m.find_element(By.ID, 'username')
                # Native Marionette key events are trusted. Dispatching scripted
                # DOM events would be rejected by the official extension.
                for _ in range(index + 1):
                    field.send_keys(Keys.ARROW_DOWN)
                    time.sleep(.1)
                field.send_keys(Keys.ENTER)
            finally:
                m.switch_to_window(options_handle)
                value('await browser.tabs.update(e2eTab.id,{active:true}); return true;')

        emit(event='ready',origin=origin,firefox=subprocess.check_output(['firefox','--version'],text=True).strip(),
             extension_version=value('return browser.runtime.getManifest().version;'))
        entry_uuid = None
        group_uuid = None
        for line in sys.stdin:
            item = json.loads(line)
            command = item['command']
            entry_uuid = item.get('entry_uuid', entry_uuid)
            if command == 'quit': break
            if command == 'pair':
                start('await browser.runtime.sendMessage({action:"reconnect"}); return '+msg('associate')+';')
            elif command in ('fill_first','fill_second','locked','disabled'):
                reload_form()
                dom('document.querySelector("#username").focus(); true')
                start('return await browser.tabs.sendMessage(e2eTab.id,{action:"fill_username_password"});')
            elif command == 'totp':
                dom('document.querySelector("#totp").focus(); true')
                start('return await browser.tabs.sendMessage(e2eTab.id,{action:"fill_totp"});')
            elif command == 'create_group':
                start('return '+msg('create_new_group',['Browser logins'])+';')
            elif command == 'save':
                start('return '+msg('add_credentials',['saved-user','Saved-test-password-84!',origin+'/saved','Browser logins', group_uuid])+';')
            elif command == 'update':
                start('return '+msg('update_credentials',[entry_uuid,'e2e-user@example.test','Updated-test-password-59!',origin+'/login','',''])+';')
            elif command == 'deny_save':
                start('return '+msg('add_credentials',['denied-user','Never-saved-test-password!',origin+'/denied','',''])+';')
            elif command == 'cache_locked':
                wait_for(lambda:value('return '+msg('get_status',[True])+';').get('databaseClosed'),timeout=10)
                info=value('return '+msg('get_tab_information')+';')
                assert not info.get('credentials'), 'Lock notification did not clear cached credentials'
                dom('document.querySelector("form").reset(); true')
                start('return await browser.tabs.sendMessage(e2eTab.id,{action:"fill_username_password"});')
            elif command == 'groups':
                groups=value('return '+msg('get_database_groups')+';')
                assert groups and 'groups' in groups, 'Official group chooser response missing'
                emit(event='result',mode=command,passed=True)
                continue
            elif command == 'reconnect':
                # Keep the native port alive: verify the official extension's
                # database-unlocked recovery, including outstanding approvals.
                try:
                    wait_for(lambda:value('return '+msg('get_status',[False])+';').get('associated'),timeout=15)
                except TimeoutError:
                    print('Reconnect status: '+json.dumps(value('return '+msg('get_status',[True])+';')),file=sys.stderr,flush=True)
                    raise
                emit(event='result',mode=command,passed=True)
                continue
            else:
                raise RuntimeError('Unexpected command')
            emit(event='requested',mode=command)
            if command not in ('fill_first','fill_second','locked','disabled','cache_locked'):
                acknowledgement=json.loads(sys.stdin.readline())
                assert acknowledgement['command']=='responded'
            response=result()
            if command=='pair':
                status=value('return '+msg('get_status',[False])+';')
                assert status['associated'], 'Extension rejected pairing'
            elif command in ('fill_first','fill_second','locked','disabled','cache_locked'):
                if command in ('fill_first','fill_second'):
                    index = 0 if command == 'fill_first' else 1
                    select_dropdown(index, item['matching_uuids'])
                    wait_for(lambda:form_values()['password'])
                    fields=form_values()
                    expected = [('e2e-user@example.test', 'disposable-E2E-secret-43!'),
                                ('second-user@example.test', 'disposable-second-E2E-secret-72!')][index]
                    assert (fields['username'],fields['password']) == expected, 'Selected dropdown login filled incorrectly'
                    assert not fields['submitted']
                else:
                    time.sleep(.5)
                    fields=form_values()
                    assert fields['username']==fields['password']==fields['totp']==''
                    assert not fields['submitted']
            elif command=='totp':
                wait_for(lambda:form_values()['totp'])
                fields=form_values()
                counter=int(time.time())//30
                def expected(slot):
                    digest=hmac.new(b'12345678901234567890',struct.pack('>Q',slot),hashlib.sha1).digest()
                    offset=digest[-1]&15
                    return str((int.from_bytes(digest[offset:offset+4],'big')&0x7fffffff)%1000000).zfill(6)
                assert fields['totp'] in (expected(counter),expected(counter-1)) and not fields['submitted']
                persisted=value('return JSON.stringify(await browser.storage.local.get(null));')
                assert 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ' not in persisted
                assert 'disposable-E2E-secret-43!' not in persisted
            elif command=='create_group':
                assert response['name']=='Browser logins' and len(response['uuid'])==32
                group_uuid=response['uuid']
            elif command in ('save','update'):
                assert response==('created' if command=='save' else 'updated'), f'Official extension rejected save: {response!r}'
            elif command == 'deny_save':
                assert response not in ('created','updated'), 'Declined save was acknowledged as persisted'
            emit(event='result',mode=command,passed=True)
    finally:
        if server: server.shutdown()
        firefox.terminate()
        try: firefox.wait(timeout=10)
        except subprocess.TimeoutExpired: firefox.kill()
        log.close()


def run(options):
    if sys.platform != 'linux':
        raise RuntimeError('Official Firefox E2E is Linux-only; use a separate Linux desktop/test VM instead of a personal macOS profile')
    artifact=ROOT/'artifacts'
    artifact.mkdir(exist_ok=True)
    xpi=Path(options.xpi).resolve() if options.xpi else artifact/'keepassxc-browser-signed.xpi'
    if options.rw_pass:
        import zipfile
        xpi = artifact/'rw-pass-browser-firefox-test.zip'
        with zipfile.ZipFile(xpi, 'w', zipfile.ZIP_DEFLATED) as archive:
            source = ROOT/'browser/extension'
            for path in source.rglob('*'):
                if path.is_file():
                    archive.write(path, path.relative_to(source))
    elif not xpi.exists():
        info=json.load(urllib.request.urlopen('https://addons.mozilla.org/api/v5/addons/addon/keepassxc-browser/'))
        urllib.request.urlretrieve(info['current_version']['file']['url'],xpi)
    with tempfile.TemporaryDirectory(prefix='rw-pass-browser-e2e-') as temporary:
        home=Path(temporary)
        (home/'.run').mkdir(mode=0o700)
        display=next(f':{n}' for n in range(90,150) if not Path(f'/tmp/.X11-unix/X{n}').exists())
        env=dict(os.environ,HOME=str(home),XDG_RUNTIME_DIR=str(home/'.run'),XDG_CONFIG_HOME=str(home/'.config'),
                 XDG_CACHE_HOME=str(home/'.cache'),XDG_DATA_HOME=str(home/'.local/share'),DISPLAY=display,GDK_BACKEND='x11',
                 PUB_CACHE=os.environ.get('PUB_CACHE',str(Path.home()/'.pub-cache')),
                 CARGO_HOME=os.environ.get('CARGO_HOME',str(Path.home()/'.cargo')),
                 RUSTUP_HOME=os.environ.get('RUSTUP_HOME',str(Path.home()/'.rustup')),
                 RW_PASS_CORE_LIBRARY=str(Path(options.core).resolve()),RW_PASS_KPXC_XPI=str(xpi))
        if options.rw_pass:
            env['RW_PASS_E2E_FORK'] = '1'
        env['MOZ_REMOTE_ALLOW_SYSTEM_ACCESS'] = '1'
        env.pop('WAYLAND_DISPLAY',None)
        venv=home/'venv'
        subprocess.run([sys.executable,'-m','venv',str(venv)],check=True)
        python=str(venv/'bin/python')
        subprocess.run([python,'-m','pip','install','-q','marionette_driver==3.7.1'],check=True)
        env['RW_PASS_E2E_PYTHON']=python
        env['RW_PASS_E2E_DRIVER']=str(Path(__file__).resolve())
        log=(home/'xvnc.log').open('w')
        xvnc=subprocess.Popen(['Xvnc',display,'-geometry','1600x1000','-SecurityTypes','None','-localhost','yes','-rfbport','0'],env=env,stdout=log,stderr=log)
        flutter=None
        try:
            wait_for(lambda:Path('/tmp/.X11-unix/X'+display[1:]).exists())
            # Isolate the new native tray item from the user's desktop panel too.
            flutter=subprocess.Popen(['dbus-run-session','--',options.flutter,'test','integration_test/keepassxc_browser_flow_test.dart','-d','linux'],cwd=options.app,env=env,start_new_session=True)
            return flutter.wait(timeout=420)
        finally:
            if flutter:
                try: os.killpg(flutter.pid,signal.SIGTERM)
                except ProcessLookupError: pass
            xvnc.terminate(); xvnc.wait(timeout=10); log.close()

if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--driver',action='store_true')
    parser.add_argument('--xpi')
    parser.add_argument('--rw-pass',action='store_true',help='Test the temporarily installed RW Pass Browser extension')
    parser.add_argument('--app',default=str(ROOT/'app'))
    parser.add_argument('--core',default=str(ROOT/'core/target/release/librw_pass_core.so'))
    parser.add_argument('--flutter',default='flutter')
    args=parser.parse_args()
    if args.driver: driver()
    else: sys.exit(run(args))
