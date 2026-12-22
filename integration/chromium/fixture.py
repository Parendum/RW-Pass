#!/usr/bin/env python3
"""Create a disposable KDBX and serve a loopback-only, non-submitting login form."""
import argparse
import ctypes
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
USER = 'tester@example.org'
PASSWORD = 'RW-QA-Example-Only-42'
MASTER = 'Chromium-Test-Only-42'


def create(library, vault, url):
    if vault.exists():
        raise FileExistsError('Choose a new test vault path')
    core = ctypes.CDLL(str(library.resolve()))
    core.rw_call.argtypes = [ctypes.c_char_p]
    core.rw_call.restype = ctypes.c_void_p
    core.rw_free.argtypes = [ctypes.c_void_p]
    core.rw_free.restype = None

    def call(op, **args):
        data = core.rw_call(json.dumps(dict(op=op, **args)).encode())
        if not data:
            raise RuntimeError(op)
        try:
            result = json.loads(ctypes.string_at(data))
            if not result['ok']:
                raise RuntimeError(result['error'])
            return result['data']
        finally:
            core.rw_free(data)

    vault.parent.mkdir(exist_ok=True, parents=True)
    call('create', path=str(vault.resolve()), password=MASTER, name='RW Pass Chromium QA')
    saved = call('upsert_entry', entry=dict(title='Chromium QA', username=USER,
                                            password=PASSWORD, url=url))
    call('otp_set', id=saved['entries'][0]['id'],
         config=dict(secret='JBSWY3DPEHPK3PXP', algorithm='SHA1', digits=6, period=30))
    call('save')
    call('lock')


class Login(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        if self.path != '/' or self.headers.get('Host') not in self.server.hosts:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Security-Policy', "default-src 'none'; script-src 'unsafe-inline'; "
                         "style-src 'unsafe-inline'; form-action 'none'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(b"""<!doctype html><meta charset="utf-8"><title>RW Pass Chromium QA</title>
<style>body{font:18px system-ui;max-width:28em;margin:10vh auto;color:#164644}
input{display:block;width:100%;margin:8px 0 24px;padding:12px;font:inherit}
output{display:block;background:#e1f3eb;padding:16px;margin:12px 0}</style>
<h1>RW Pass Chromium QA</h1><p>Local test only. Nothing is submitted.</p>
<form onsubmit="return false">
<label>Test account<input id="login" name="username" autocomplete="username"></label>
<label>Test password<input id="secret" name="password" type="password" autocomplete="current-password"></label>
<label>Test code<input name="otp" id="otp" autocomplete="one-time-code" inputmode="numeric" maxlength="6"></label>
<button type="submit">Sign in</button></form>
<output id="result">Empty</output><output id="code">No OTP</output>
<script>
setInterval(() => {
 const ok = login.value === 'tester@example.org' && secret.value === 'RW-QA-Example-Only-42';
 result.textContent = ok ? 'PASS - test login filled' : 'Waiting for test login';
 code.textContent = /^[0-9]{6}$/.test(otp.value) ? 'PASS - six digits' : 'No OTP';
}, 250);
</script>""")


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('library', type=Path)
    parser.add_argument('--vault', type=Path, default=ROOT / 'artifacts/chromium/Chrome-QA.kdbx')
    parser.add_argument('--port', type=int, default=48657)
    args = parser.parse_args()
    with ThreadingHTTPServer(('127.0.0.1', args.port), Login) as server:
        server.hosts = [f'{host}:{server.server_port}' for host in ('127.0.0.1', 'localhost')]
        url = f'http://{server.hosts[0]}/'
        create(args.library, args.vault, url)
        print(url, args.vault, flush=True)
        server.serve_forever()
