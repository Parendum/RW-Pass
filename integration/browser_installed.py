#!/usr/bin/env python3
"""Installed Chromium extension → real native host → Flutter → Rust E2E.

Runs only in a disposable HOME/profile and a private Xvnc display. Requires
Chromium, Xvnc, Openbox, xdotool, ImageMagick and Flutter; installs
websocket-client into a temporary venv. RW_PASS_E2E_WM can point to an
Openbox binary extracted into a temporary directory without system installation.
No browser API, native transport or Flutter approval is mocked.
"""
from __future__ import annotations
import argparse
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[1]


def emit(**event):
    print(json.dumps(event), flush=True)
    print('E2E '+json.dumps(event), file=sys.stderr, flush=True)


def wait_for(function, timeout=20):
    deadline = time.monotonic() + timeout
    last = None
    while time.monotonic() < deadline:
        try:
            value = function()
            if value:
                return value
        except Exception as error:
            last = error
        time.sleep(.1)
    raise TimeoutError(f'Timed out waiting for browser state: {last}')


class CDP:
    def __init__(self, url):
        import websocket
        self.socket = websocket.create_connection(url, timeout=20, suppress_origin=True)
        self.serial = 0

    def call(self, method, **params):
        self.serial += 1
        self.socket.send(json.dumps(dict(id=self.serial, method=method, params=params)))
        while True:
            response = json.loads(self.socket.recv())
            if response.get('id') != self.serial:
                continue
            if 'error' in response:
                raise RuntimeError(f'{method}: {response["error"]}')
            return response.get('result', {})

    def value(self, expression):
        response = self.call('Runtime.evaluate', expression=expression, returnByValue=True)
        if 'exceptionDetails' in response:
            raise RuntimeError(response['exceptionDetails'])
        return response['result'].get('value')

    def close(self):
        self.socket.close()


def driver():
    home = Path(os.environ['HOME'])
    if not home.name.startswith('rw-pass-browser-e2e-'):
        raise RuntimeError('Refusing to use a non-disposable HOME.')
    profile = home / 'chromium-profile'
    log = (home / 'chromium.log').open('w')
    process = subprocess.Popen([
        'chromium', '--no-first-run', '--no-default-browser-check',
        '--disable-background-networking', '--disable-sync', '--disable-gpu', '--ozone-platform=x11',
        '--enable-unsafe-extension-debugging', '--remote-debugging-port=0',
        '--remote-allow-origins=*', '--window-size=1280,900',
        f'--user-data-dir={profile}', 'about:blank',
    ], stdout=log, stderr=log)
    server = None
    connections = []
    popup = None
    stage = 'starting'
    try:
        port_file = profile / 'DevToolsActivePort'
        wait_for(port_file.exists)
        port = port_file.read_text().splitlines()[0]
        base = f'http://127.0.0.1:{port}'
        browser = CDP(json.load(urllib.request.urlopen(base + '/json/version'))['webSocketDebuggerUrl'])
        connections.append(browser)
        extension = browser.call('Extensions.loadUnpacked', path=str(ROOT / 'browser/extension'))['id']
        native_binary = home / '.rw-pass/bin/rw-pass-browser-host'
        native_binary.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        shutil.copy2(ROOT / 'browser/host/target/release/rw-pass-browser-host', native_binary)
        native_binary.chmod(0o700)
        manifest = dict(name='wang.ruiz.rw_pass', description='RW Pass isolated E2E',
                        path=str(native_binary), type='stdio',
                        allowed_origins=[f'chrome-extension://{extension}/'])
        for directory in [profile / 'NativeMessagingHosts', home / '.config/chromium/NativeMessagingHosts']:
            directory.mkdir(parents=True, exist_ok=True)
            (directory / 'wang.ruiz.rw_pass.json').write_text(json.dumps(manifest))

        class FormHandler(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass
            def do_GET(self):
                content = b'''<!doctype html><title>RW Pass disposable login</title>
                <style>body{font:20px sans-serif;padding:50px}input{display:block;margin:15px;padding:12px}</style>
                <h1>Disposable login form</h1><form><input id="username" autocomplete="username">
                <input id="password" type="password"><button>Sign in</button></form>
                <script>window.submitted=false;document.querySelector('form').addEventListener('submit',e=>{e.preventDefault();window.submitted=true})</script>'''
                self.send_response(200)
                self.send_header('Content-Type', 'text/html')
                self.end_headers()
                self.wfile.write(content)

        server = ThreadingHTTPServer(('127.0.0.1', 0), FormHandler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        origin = f'http://127.0.0.1:{server.server_port}'
        target = browser.call('Target.createTarget', url=origin + '/login')['targetId']
        def targets():
            return json.load(urllib.request.urlopen(base + '/json/list'))
        page_info = wait_for(lambda: next((p for p in targets() if p['id'] == target), None))
        page = CDP(page_info['webSocketDebuggerUrl'])
        connections.append(page)
        wait_for(lambda: page.value('document.readyState === "complete" && location.origin === '+json.dumps(origin)))
        emit(event='ready', origin=origin, extension_id=extension, chromium=subprocess.check_output(['chromium','--version'],text=True).strip())
        for line in sys.stdin:
            command = json.loads(line)
            mode = command['command']
            if mode == 'quit':
                break
            if mode not in ('approve', 'deny', 'locked'):
                raise RuntimeError('Unexpected test command')
            page.call('Page.bringToFront')
            try:
                windows = subprocess.check_output(['xdotool', 'search', '--name', 'RW Pass disposable login'], text=True).splitlines()
            except subprocess.CalledProcessError:
                subprocess.run(['xwininfo', '-root', '-tree'], stdout=sys.stderr)
                print('DISPLAY='+str(os.environ.get('DISPLAY')), file=sys.stderr, flush=True)
                raise
            subprocess.run(['xdotool', 'windowactivate', '--sync', windows[0]], check=True)
            page.value('document.querySelector("form").reset(); window.submitted=false')
            subprocess.run(['xdotool', 'key', '--clearmodifiers', 'ctrl+shift+y'], check=True)
            try:
                popup_info = wait_for(lambda: next((p for p in targets() if p['url'] == f'chrome-extension://{extension}/popup.html'), None))
            except TimeoutError:
                print('Popup targets: '+json.dumps(targets()), file=sys.stderr, flush=True)
                raise
            # Avoid inspecting the initial popup: Chromium deliberately keeps
            # inspected extension popups alive on blur, invalidating this test.
            # The native popup is anchored inside Chromium's browser window.
            # Click its visible Fill button with real pointer input; never
            # attach DevTools to the initial popup (it would stay open on blur).
            subprocess.run(['xdotool', 'mousemove', '--window', windows[0], '980', '265', 'click', '1'], check=True)
            time.sleep(.3)
            # Current Chromium intentionally keeps popups open across app blur.
            # A real user Escape dismisses it, exercising the stricter invariant:
            # the request must survive actual popup destruction before approval.
            subprocess.run(['xdotool', 'key', '--clearmodifiers', 'Escape'], check=True)
            stage = 'focusing Flutter window'
            app_windows = subprocess.check_output(['xdotool', 'search', '--onlyvisible', '--pid', str(os.getppid())], text=True).splitlines()
            app_windows = [w for w in app_windows if subprocess.check_output(['xdotool','getwindowname',w],text=True).strip() == 'RW Pass']
            if not app_windows: raise RuntimeError('No visible Flutter app window with expected title')
            subprocess.run(['xdotool', 'windowactivate', '--sync', app_windows[0]], check=True)
            subprocess.run(['xdotool', 'mousemove', '--window', app_windows[0], '100', '100', 'click', '1'], check=True)
            subprocess.run(['xdotool', 'windowfocus', '--sync', app_windows[0]], check=True)
            focus = subprocess.check_output(['xdotool','getwindowfocus'],text=True).strip()
            stage = 'waiting for popup to close after OS focus: '+focus+' app='+app_windows[0]
            wait_for(lambda: not any(p['id'] == popup_info['id'] for p in targets()))
            assert focus == app_windows[0], 'Flutter did not receive actual OS focus'
            emit(event='requested', mode=mode, origin=origin, popup_closed=True, app_focused=True)
            # Keep the real Flutter window focused until its approval/denial.
            if mode != 'locked':
                response = json.loads(sys.stdin.readline())
                assert response['command'] == 'responded'
            # Reopening reports completion; the original popup was destroyed.
            def completed():
                return page.value('document.querySelector("#password").value !== ""') if mode == 'approve' else True
            wait_for(completed, timeout=65)
            time.sleep(.4)
            page.call('Page.bringToFront')
            subprocess.run(['xdotool', 'windowactivate', '--sync', windows[0]], check=True)
            subprocess.run(['xdotool', 'key', '--clearmodifiers', 'ctrl+shift+y'], check=True)
            popup_info = wait_for(lambda: next((p for p in targets() if p['url'] == f'chrome-extension://{extension}/popup.html'), None))
            popup = CDP(popup_info['webSocketDebuggerUrl'])
            connections.append(popup)
            status = wait_for(lambda: (lambda s: s if s and 'Approve this login' not in s and 'Unlock your vault, then' not in s else None)(popup.value('document.querySelector("#status").textContent')), timeout=65)
            state = page.value('({username:document.querySelector("#username").value,password:document.querySelector("#password").value,submitted:window.submitted})')
            if mode == 'approve':
                assert state == dict(username='e2e-user@example.test', password='disposable-E2E-secret-43!', submitted=False), 'Actual web form did not receive the selected Rust-vault login'
                assert status == 'Login filled. Review it and sign in.', status
            else:
                assert state == dict(username='', password='', submitted=False), 'Denied/locked request filled credentials'
                assert ('declined' in status.lower()) if mode == 'deny' else ('unlock' in status.lower()), status
            if mode == 'approve':
                time.sleep(.6)  # Wait for the native popup fade-in to finish.
                artifact_dir = Path(os.environ['RW_PASS_E2E_ARTIFACT_DIR'])
                artifact_dir.mkdir(parents=True, exist_ok=True)
                subprocess.run(['import', '-window', 'root', str(artifact_dir/'browser-installed-filled.png')], check=True)
            emit(event='result', mode=mode, passed=True, status=status, submitted=state['submitted'])
            # Close the real popup; action on the next case creates a new popup.
            browser.call('Target.closeTarget', targetId=popup_info['id'])
            popup.close()
            connections.remove(popup)
    except Exception as error:
        context = ''
        subprocess.run(['import', '-window', 'root', '/tmp/rw-pass-popup-after.png'])
        if popup is None:
            try:
                p = next(p for p in targets() if p['url'].endswith('/popup.html'))
                popup = CDP(p['webSocketDebuggerUrl'])
            except Exception: pass
        if popup:
            try: context = popup.value('document.body.innerText')
            except Exception: pass
        emit(event='error', message=str(error), stage=stage, popup=context)
        raise
    finally:
        for connection in connections:
            try:
                connection.close()
            except Exception:
                pass
        if server:
            server.shutdown()
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
        log.close()


def run():
    with tempfile.TemporaryDirectory(prefix='rw-pass-browser-e2e-') as temporary:
        home = Path(temporary)
        display = next(f':{n}' for n in range(90, 150) if not Path(f'/tmp/.X11-unix/X{n}').exists())
        (home/'.run').mkdir(mode=0o700)
        env = dict(os.environ, HOME=str(home), XDG_RUNTIME_DIR=str(home/'.run'), XDG_CONFIG_HOME=str(home / '.config'),
                   XDG_CACHE_HOME=str(home / '.cache'), XDG_DATA_HOME=str(home / '.local/share'),
                   DISPLAY=display, GDK_BACKEND='x11',
                   PUB_CACHE=os.environ.get('PUB_CACHE', str(Path.home()/'.pub-cache')),
                   RW_PASS_CORE_LIBRARY=str(ROOT/'core/target/release/librw_pass_core.so'))
        env.pop('WAYLAND_DISPLAY', None)
        venv = home / 'venv'
        subprocess.run([sys.executable, '-m', 'venv', str(venv)], check=True)
        python = str(venv / 'bin/python')
        subprocess.run([python, '-m', 'pip', 'install', '-q', 'websocket-client==1.9.2'], check=True)
        env['RW_PASS_E2E_PYTHON'] = python
        env['RW_PASS_E2E_DRIVER'] = str(Path(__file__).resolve())
        env['RW_PASS_E2E_ARTIFACT_DIR'] = str(ROOT/'artifacts/screenshots')
        xvnc_log = (home/'xvnc.log').open('w')
        xvnc = subprocess.Popen(['Xvnc', display, '-geometry', '1600x1000', '-SecurityTypes', 'None', '-localhost', 'yes', '-rfbport', '0'],env=env, stdout=xvnc_log, stderr=xvnc_log)
        flutter = None
        wm = None
        try:
            wait_for(lambda: Path('/tmp/.X11-unix/X'+display[1:]).exists())
            wm_binary = shutil.which(os.environ.get('RW_PASS_E2E_WM', 'openbox'))
            if wm_binary is None:
                raise RuntimeError('Openbox is required; set RW_PASS_E2E_WM to its binary.')
            wm_env = dict(env)
            prefix = Path(wm_binary).resolve().parent.parent
            if prefix != Path('/usr'):
                wm_env['LD_LIBRARY_PATH'] = str(prefix/'lib')
                wm_env['XDG_DATA_DIRS'] = str(prefix/'share')+':/usr/share'
            wm = subprocess.Popen([wm_binary], env=wm_env, stdout=xvnc_log, stderr=xvnc_log)
            flutter = subprocess.Popen(['flutter','test','integration_test/browser_flow_test.dart','-d','linux'], cwd=ROOT/'app', env=env, start_new_session=True)
            return flutter.wait(timeout=300)
        finally:
            if flutter:
                try:
                    os.killpg(flutter.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass
            if wm: wm.terminate()
            xvnc.terminate()
            xvnc.wait(timeout=5)
            xvnc_log.close()

if __name__ == '__main__':
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument('--driver', action='store_true')
    options = args.parse_args()
    if options.driver:
        driver()
    else:
        sys.exit(run())
