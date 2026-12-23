"""Regression checks for development and Chrome Web Store builds."""
import importlib.util
import json
from pathlib import Path
import hashlib
import shutil
import struct
import subprocess
import sys
import tempfile
from zipfile import ZipFile
import unittest

ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location('package_chromium', ROOT / 'scripts/package-chromium.py')
build = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(build)


class ChromiumBuild(unittest.TestCase):
    def test_worker_and_manifest(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / 'extension'
            identifier = build.package(out)
            self.assertEqual(identifier, 'bfkaillllbaegcjpoicjpjnbbdobigjf')
            self.assertEqual(build.package(out), identifier)
            data = json.loads((out / 'manifest.json').read_text(encoding='utf-8'))
            self.assertEqual(data['manifest_version'], 3)
            self.assertNotIn('browser_specific_settings', data)
            self.assertNotIn('browser_action', data)
            self.assertNotIn('webRequestBlocking', data['permissions'])
            self.assertIn('nativeMessaging', data['permissions'])
            self.assertEqual(data['host_permissions'], ['https://*/*', 'http://*/*'])
            self.assertFalse(list(out.rglob('passkeys*.js')))
            paths = [data['action']['default_popup'], data['action']['default_icon'],
                     data['options_ui']['page'], data['storage']['managed_schema'],
                     *data['icons'].values()]
            for item in data['content_scripts']:
                self.assertEqual(item['matches'], data['host_permissions'])
                paths.extend(item['js'])
            for item in data['web_accessible_resources']:
                self.assertEqual(item['matches'], data['host_permissions'])
                paths.extend(item['resources'])
            for name in paths:
                self.assertTrue((out / name).is_file(), name)
            worker = (out / data['background']['service_worker']).read_text(encoding='utf-8')
            shared = json.loads((build.SOURCE / 'manifest.json').read_text(encoding='utf-8'))
            self.assertEqual(shared['manifest_version'], 2)
            for name in shared['background']['scripts']:
                self.assertIn(json.dumps(name), worker)
                self.assertTrue((out / name).is_file())
            self.assertIn('wang.ruiz.rw_pass_browser', (out / 'background/client.js').read_text(encoding='utf-8'))
            self.assertNotIn('window.matchMedia', (out / 'background/browserAction.js').read_text(encoding='utf-8'))
            self.assertNotIn('await initListeners()', (out / 'background/init.js').read_text(encoding='utf-8'))
            self.assertLess(worker.index('initListeners();'), worker.index('const ready ='))

    def test_store_upload(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for path in ('browser/extension', 'browser/chromium'):
                shutil.copytree(ROOT / path, root / path)
            (root / 'browser/chromium/development-key.txt').unlink()
            (root / 'scripts').mkdir()
            for script in ('package-chromium.py', 'chrome_store.py'):
                shutil.copyfile(ROOT / 'scripts' / script, root / 'scripts' / script)
            cmd = [sys.executable, str(root / 'scripts/package-chromium.py'), '--store']
            subprocess.run(cmd, check=True, capture_output=True)
            out = root / 'artifacts/chrome-store'
            archive, = out.glob('*.zip')
            original = archive.read_bytes()
            self.assertEqual(archive.with_suffix('.zip.sha256').read_text().split()[0],
                             hashlib.sha256(original).hexdigest())
            (out / 'unrelated.js').write_text('must not ship')
            subprocess.run(cmd, check=True, capture_output=True)
            self.assertEqual(archive.read_bytes(), original)
            with ZipFile(archive) as package:
                self.assertIsNone(package.testzip())
                manifest = json.loads(package.read('manifest.json'))
                self.assertEqual(manifest['manifest_version'], 3)
                self.assertFalse({'key', 'update_url', 'homepage_url'} & manifest.keys())
                self.assertEqual(set(manifest['permissions']), {
                    'nativeMessaging', 'contextMenus', 'notifications', 'storage',
                    'webNavigation', 'webRequest', 'webRequestAuthProvider', 'alarms'})
                self.assertEqual(manifest['host_permissions'], build.HOSTS)
                self.assertEqual(manifest['optional_permissions'], ['privacy'])
                self.assertIn("connect-src 'none'", manifest['content_security_policy']['extension_pages'])
                self.assertEqual(package.read('privacy.html'), (out / 'privacy.html').read_bytes())
                icon = package.read(manifest['icons']['128'])
                self.assertEqual(struct.unpack('>II', icon[16:24]), (128, 128))
                self.assertEqual(icon, (out / 'store-128.png').read_bytes())
                for file in ('help.html', 'worker.js', 'LICENSE', 'UPSTREAM.md'):
                    self.assertIn(file, package.namelist())
                for name in package.namelist():
                    self.assertNotIn(Path(name).suffix, {'.py', '.key', '.kdbx', '.zip'})
                    self.assertNotIn(name, ['unrelated.js', 'development-key.txt'])
                    if name.endswith('.html'):
                        self.assertNotIn(b'github.com/iruizr7', package.read(name))
                        self.assertNotIn(b'github.com/Parendum/RW-Pass', package.read(name))
                    if name.endswith('messages.json'):
                        message = json.loads(package.read(name))['extensionDescription']['message']
                        self.assertLessEqual(len(message), 132)
                self.assertNotIn(b'browser.cookies', package.read('background/page.js'))
                self.assertNotIn(b'new WebSocket', package.read('background/client.js'))
                self.assertNotIn(b'fetch(', package.read('background/keepass.js'))
            for flags in (['--install', 'chrome'], [str(root / 'extension')]):
                self.assertEqual(subprocess.run(cmd + flags, capture_output=True).returncode, 2)

    def test_reject_foreign_destination(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            (out / 'manifest.json').write_text('{}')
            with self.assertRaises(ValueError):
                build.package(out)
            self.assertEqual((out / 'manifest.json').read_text(encoding='utf-8'), '{}')
