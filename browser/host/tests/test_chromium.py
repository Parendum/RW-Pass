"""Regression checks for the unpacked RW Pass Browser build."""
import importlib.util
import json
from pathlib import Path
import tempfile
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

    def test_reject_foreign_destination(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            (out / 'manifest.json').write_text('{}')
            with self.assertRaises(ValueError):
                build.package(out)
            self.assertEqual((out / 'manifest.json').read_text(encoding='utf-8'), '{}')
