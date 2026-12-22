"""Installer tests use only isolated homes and fake Windows registry values."""
import argparse
import base64
import copy
import importlib.util
import json
import os
from pathlib import Path
import stat
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('host_installer', ROOT / 'scripts/install-browser-host.py')
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)


class FakeRegistry:
    def __init__(self):
        self.values = {}

    def snapshot(self, path):
        return copy.deepcopy(self.values.get(path, {'kind': 'absent'}))

    def install(self, path, value):
        self.values[path] = {'kind': 'value', 'value': value, 'type': 1}

    def restore(self, path, original):
        if original['kind'] == 'absent':
            self.values.pop(path, None)
        else:
            self.values[path] = copy.deepcopy(original)


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix='rw-pass-installer-test-')
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.home = self.root / 'home'
        self.folder = self.home / '.rw-pass/bin'
        for suffix in ['', '.exe']:
            for name in ['rw-pass-browser-host', 'keepassxc-wrapper']:
                path = self.root / 'browser/host/target/release' / (name + suffix)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b'disposable-test-binary')
        self.args = argparse.Namespace(protocol='both', chrome_id='a' * 32,
                                       keepassxc_chrome_id=None,
                                       takeover_keepassxc=False, dry_run=False)
        self.official = self.home / '.mozilla/native-messaging-hosts' / (installer.OFFICIAL + '.json')

    def install(self, platform='linux', registry=None):
        installer.install(self.args, self.root, self.home, platform, self.folder,
                          registry=registry, build=False, system_locations=[])

    def original(self):
        self.official.parent.mkdir(parents=True)
        content = b'{"name":"org.keepassxc.keepassxc_browser", "path":"/original/keepassxc-proxy"}\n'
        self.official.write_bytes(content)
        self.official.chmod(0o640)
        return content

    def test_existing_keepassxc_is_preserved_before_any_install_write(self):
        original = self.original()
        with self.assertRaisesRegex(RuntimeError, 'takeover-keepassxc'):
            self.install()
        self.assertEqual(self.official.read_bytes(), original)
        self.assertFalse(self.folder.exists())
        self.assertFalse((self.official.parent / (installer.OWN + '.json')).exists())

    def test_fork_has_separate_host_and_does_not_touch_keepassxc(self):
        original = self.original()
        self.args.protocol = 'rw_pass_browser'
        self.install()
        fork = json.loads((self.official.parent / (installer.FORK + '.json')).read_text())
        self.assertEqual(fork['allowed_extensions'], [installer.FORK_FIREFOX])
        self.assertEqual(fork['path'], str(self.folder / 'keepassxc-wrapper'))
        self.assertEqual(self.official.read_bytes(), original)

    def test_fork_uses_its_own_windows_firefox_registration(self):
        registry = FakeRegistry()
        self.args.chrome_id = None
        self.args.protocol = 'rw_pass_browser'
        self.install(platform='win32', registry=registry)
        key = rf'Software\Mozilla\NativeMessagingHosts\{installer.FORK}'
        manifest = json.loads(Path(registry.values[key]['value']).read_text())
        self.assertEqual(manifest['allowed_extensions'], [installer.FORK_FIREFOX])
        self.assertTrue(manifest['path'].endswith('keepassxc-wrapper.exe'))
        self.assertEqual(len(registry.values), 1)

    def test_chrome_migration_keeps_development_opt_in_and_preserves_firefox(self):
        self.args.protocol = 'rw_pass_browser'
        self.args.chromium_target = 'chrome'
        self.args.chrome_id = 'bfkaillllbaegcjpoicjpjnbbdobigjf'
        self.install(platform='darwin')
        files = list(self.home.rglob('*.json'))
        expected = self.home / 'Library/Application Support/Google/Chrome/NativeMessagingHosts'
        self.assertEqual(files, [expected / (installer.FORK + '.json')])
        manifest = json.loads(files[0].read_text())
        store = 'chrome-extension://lgjckoaefalplkebalkheaklbbefgmlo/'
        self.assertEqual(manifest['allowed_origins'], [store, f'chrome-extension://{self.args.chrome_id}/'])
        self.assertEqual(manifest['path'], str(self.folder / 'keepassxc-wrapper'))
        self.assertNotIn('allowed_extensions', manifest)
        self.args.chrome_id = None
        self.install(platform='darwin')
        self.assertEqual(json.loads(files[0].read_text())['allowed_origins'], [store])

    def test_store_registration_is_scoped_to_chrome(self):
        self.args.protocol = 'rw_pass_browser'
        self.args.chromium_target = 'chrome'
        store = 'chrome-extension://lgjckoaefalplkebalkheaklbbefgmlo/'
        dev = 'chrome-extension://' + 'a' * 32 + '/'
        for platform in ('darwin', 'linux', 'win32'):
            for extra, expected in [(None, [store]), ('a' * 32, [store, dev]), (installer.FORK_CHROME, [store])]:
                self.args.chrome_id = extra
                registrations, manifests = installer.registration_plan(
                    self.args, self.home, platform, self.folder)
                registration, = registrations
                self.assertIn('chrome', registration['path'].lower())
                raw = (manifests[registration['value']] if platform == 'win32'
                       else registration['contents'])
                self.assertEqual(json.loads(raw)['allowed_origins'], expected)

    def test_store_argument_checks_identity_and_target(self):
        self.args.protocol = 'rw_pass_browser'
        self.args.chrome_id = None
        self.args.chrome_store_id = installer.FORK_CHROME
        for target in (None, 'edge', 'chromium', 'brave'):
            self.args.chromium_target = target
            with self.assertRaises(ValueError):
                self.install()
        self.args.chromium_target = 'chrome'
        for wrong in ('*', 'b' * 32):
            self.args.chrome_store_id = wrong
            with self.assertRaises(ValueError):
                self.install()
        self.assertFalse(self.folder.exists())
        self.args.chrome_store_id = installer.FORK_CHROME
        self.install()
        manifest, = self.home.rglob('*.json')
        self.assertEqual(json.loads(manifest.read_text())['allowed_origins'],
                         [f'chrome-extension://{installer.FORK_CHROME}/'])

    def test_fork_edge_on_windows_only(self):
        self.args.protocol = 'rw_pass_browser'
        self.args.chromium_target = 'edge'
        registry = FakeRegistry()
        self.install(platform='win32', registry=registry)
        key = rf'Software\Microsoft\Edge\NativeMessagingHosts\{installer.FORK}'
        self.assertEqual(list(registry.values), [key])
        manifest = json.loads(Path(registry.values[key]['value']).read_text())
        self.assertEqual(manifest['allowed_origins'], ['chrome-extension://' + 'a' * 32 + '/'])

    def test_explicit_takeover_backup_repeated_install_and_exact_restore(self):
        original = self.original()
        self.args.takeover_keepassxc = True
        self.install()
        manifest = json.loads(self.official.read_text())
        self.assertEqual(manifest['allowed_extensions'], [installer.OFFICIAL_FIREFOX])
        self.assertEqual(manifest['path'], str(self.folder / 'keepassxc-wrapper'))
        self.args.takeover_keepassxc = False
        self.install()  # Own registration can be refreshed; original backup retained.
        installer.restore(self.folder)
        self.assertEqual(self.official.read_bytes(), original)
        self.assertEqual(stat.S_IMODE(self.official.stat().st_mode), 0o640)
        chrome = self.home / '.config/google-chrome/NativeMessagingHosts' / (installer.OFFICIAL + '.json')
        self.assertFalse(chrome.exists())
        self.assertTrue((self.official.parent / (installer.OWN + '.json')).exists())
        self.assertFalse((self.folder / installer.LEDGER).exists())
        installer.restore(self.folder)  # Harmless if already restored.

    def test_dry_run_does_not_create_files_or_replace_existing_registration(self):
        self.args.dry_run = True
        self.install()
        self.assertFalse(self.home.exists())
        original = self.original()
        self.args.takeover_keepassxc = True
        self.install()
        self.assertEqual(self.official.read_bytes(), original)
        self.assertFalse(self.folder.exists())

    def test_takeover_again_does_not_destroy_a_new_registration_or_original_backup(self):
        original = self.original()
        self.args.takeover_keepassxc = True
        self.install()
        backup = (self.folder / installer.LEDGER).read_bytes()
        self.official.write_bytes(b'new-keepassxc-registration')
        with self.assertRaisesRegex(RuntimeError, 'changed after its backup'):
            self.install()
        self.assertEqual(self.official.read_bytes(), b'new-keepassxc-registration')
        self.assertEqual((self.folder / installer.LEDGER).read_bytes(), backup)
        self.assertIn(original.decode().strip(), base64.b64decode(
            json.loads(backup)['entries'][0]['original']['data']).decode())

    def test_restore_refuses_a_new_owner_without_restoring_other_slots(self):
        self.original()
        self.args.takeover_keepassxc = True
        self.install()
        current = self.official.read_bytes()
        chrome = self.home / '.config/google-chrome/NativeMessagingHosts' / (installer.OFFICIAL + '.json')
        chrome.write_bytes(b'new-owner')
        with self.assertRaisesRegex(RuntimeError, 'changed since'):
            installer.restore(self.folder)
        self.assertEqual(chrome.read_bytes(), b'new-owner')
        self.assertEqual(self.official.read_bytes(), current)
        self.assertTrue((self.folder / installer.LEDGER).exists())

    @unittest.skipUnless(os.name == 'posix', 'Unix symlink restoration')
    def test_symlink_takeover_restores_link_without_touching_target(self):
        self.official.parent.mkdir(parents=True)
        target = self.root / 'original-manifest.json'
        target.write_bytes(b'original-symlink-target')
        self.official.symlink_to(target)
        self.args.takeover_keepassxc = True
        self.install()
        self.assertFalse(self.official.is_symlink())
        self.assertEqual(target.read_bytes(), b'original-symlink-target')
        installer.restore(self.folder)
        self.assertTrue(self.official.is_symlink())
        self.assertEqual(os.readlink(self.official), str(target))
        self.assertEqual(target.read_bytes(), b'original-symlink-target')

    def test_official_chromium_id_and_explicit_custom_id_are_only_allowed_origins(self):
        self.args.keepassxc_chrome_id = 'b' * 32
        self.args.protocol = 'keepassxc'
        self.install()
        path = self.home / '.config/chromium/NativeMessagingHosts' / (installer.OFFICIAL + '.json')
        manifest = json.loads(path.read_text())
        self.assertEqual(manifest['allowed_origins'], [
            f'chrome-extension://{installer.OFFICIAL_CHROME}/', f'chrome-extension://{"b" * 32}/'])
        self.assertNotIn('allowed_extensions', manifest)
        self.assertFalse((self.official.parent / (installer.OWN + '.json')).exists())

    def test_system_registration_requires_takeover_and_is_never_modified(self):
        system = self.root / 'system-host.json'
        system.write_bytes(b'untouched-system-host')
        with self.assertRaisesRegex(RuntimeError, 'would be shadowed'):
            installer.install(self.args, self.root, self.home, 'linux', self.folder,
                              build=False, system_locations=[str(system)])
        self.assertFalse(self.folder.exists())
        self.args.takeover_keepassxc = True
        installer.install(self.args, self.root, self.home, 'linux', self.folder,
                          build=False, system_locations=[str(system)])
        self.assertEqual(system.read_bytes(), b'untouched-system-host')
        installer.restore(self.folder)
        self.assertFalse(self.official.exists())
        self.assertEqual(system.read_bytes(), b'untouched-system-host')

    def test_macos_uses_per_user_library_paths(self):
        self.install(platform='darwin')
        manifest = self.home / 'Library/Application Support/Mozilla/NativeMessagingHosts' / (installer.OFFICIAL + '.json')
        self.assertTrue(manifest.is_file())
        chrome = self.home / 'Library/Application Support/Google/Chrome/NativeMessagingHosts' / (installer.OFFICIAL + '.json')
        self.assertTrue(chrome.is_file())
        installer.restore(self.folder)
        self.assertFalse(manifest.exists())

    def test_windows_current_user_registry_conflict_backup_restore_and_exe_wrapper(self):
        registry = FakeRegistry()
        name = rf'Software\Mozilla\NativeMessagingHosts\{installer.OFFICIAL}'
        original = {'kind': 'value', 'value': r'C:\Existing\keepassxc.json', 'type': 2}
        registry.values[name] = copy.deepcopy(original)
        with self.assertRaisesRegex(RuntimeError, 'preserved'):
            self.install(platform='win32', registry=registry)
        self.assertEqual(registry.values[name], original)
        self.assertFalse(self.folder.exists())
        self.args.takeover_keepassxc = True
        self.install(platform='win32', registry=registry)
        registration_file = Path(registry.values[name]['value'])
        manifest = json.loads(registration_file.read_text())
        self.assertEqual(manifest['path'], str(self.folder / 'keepassxc-wrapper.exe'))
        self.assertTrue((self.folder / 'keepassxc-wrapper.exe').is_file())
        installer.restore(self.folder, registry=registry)
        self.assertEqual(registry.values[name], original)
        self.assertNotIn(rf'Software\Google\Chrome\NativeMessagingHosts\{installer.OFFICIAL}', registry.values)


if __name__ == '__main__':
    unittest.main()
