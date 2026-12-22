#!/usr/bin/env python3
"""Register per-user browser hosts, with explicit reversible KeePassXC takeover.

The existing RW Pass registration is the default. --protocol keepassxc/both
registers the official extension. Existing KeePassXC registrations are preserved
unless --takeover-keepassxc is explicitly supplied. --restore-keepassxc restores
exact prior registrations and refuses to overwrite a subsequent owner's changes.
"""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import tempfile

OFFICIAL = 'org.keepassxc.keepassxc_browser'
OWN = 'wang.ruiz.rw_pass'
FORK = 'wang.ruiz.rw_pass_browser'
FORK_CHROME = 'lgjckoaefalplkebalkheaklbbefgmlo'  # Parendum's Chrome Web Store item
FORK_FIREFOX = 'rw-pass-browser@ruiz.wang'
OFFICIAL_CHROME = 'oboonakemofpalcgghocfoadofidjkkk'
OFFICIAL_FIREFOX = 'keepassxc-browser@keepassxc.org'
LEDGER = 'keepassxc-registration-backups.json'
MAX_MANIFEST = 64 * 1024


def atomic_write(path, contents, mode=0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix='.rw-pass-', dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as output:
            output.write(contents)
            output.flush()
            os.fsync(output.fileno())
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    finally:
        if os.path.lexists(temporary):
            os.unlink(temporary)


def encoded(value):
    return (json.dumps(value, indent=2) + '\n').encode()


def snapshot(path):
    if path.is_symlink():
        return {'kind': 'symlink', 'target': os.readlink(path)}
    if not path.exists():
        return {'kind': 'absent'}
    details = path.stat()
    if not stat.S_ISREG(details.st_mode) or details.st_size > MAX_MANIFEST:
        raise RuntimeError(f'Registration is not a small regular file: {path}')
    return {'kind': 'file', 'data': base64.b64encode(path.read_bytes()).decode(),
            'mode': stat.S_IMODE(details.st_mode)}


def is_installed_file(original, expected_path):
    if original['kind'] != 'file':
        return False
    try:
        value = json.loads(base64.b64decode(original['data']))
        return value.get('name') == OFFICIAL and value.get('path') == str(expected_path)
    except (ValueError, AttributeError):
        return False


class Registry:
    """Only NativeMessagingHosts' current-user default value is changed."""
    def __init__(self, module=None):
        if module is None:
            import winreg
            module = winreg
        self.api = module

    def snapshot(self, path):
        try:
            with self.api.OpenKey(self.api.HKEY_CURRENT_USER, path) as key:
                value, kind = self.api.QueryValueEx(key, '')
                if not isinstance(value, str):
                    raise RuntimeError('Native host registry value must be a string')
                return {'kind': 'value', 'value': value, 'type': kind}
        except FileNotFoundError:
            return {'kind': 'absent'}

    def install(self, path, value):
        with self.api.CreateKey(self.api.HKEY_CURRENT_USER, path) as key:
            self.api.SetValueEx(key, '', 0, self.api.REG_SZ, value)

    def restore(self, path, original):
        if original['kind'] == 'value':
            with self.api.CreateKey(self.api.HKEY_CURRENT_USER, path) as key:
                self.api.SetValueEx(key, '', 0, original['type'], original['value'])
        else:
            try:
                with self.api.OpenKey(self.api.HKEY_CURRENT_USER, path, 0,
                                      self.api.KEY_SET_VALUE) as key:
                    self.api.DeleteValue(key, '')
            except FileNotFoundError:
                pass
            # Leave an empty key rather than risk deleting unrelated values.


def system_registrations(platform, registry=None):
    """Known machine-wide hosts can be shadowed, but are never modified."""
    if platform == 'win32':
        registry = registry or Registry()
        api = registry.api
        found = []
        for browser in ['Mozilla', r'Google\Chrome', 'Chromium', r'Microsoft\Edge']:
            name = rf'Software\{browser}\NativeMessagingHosts\{OFFICIAL}'
            for view in [getattr(api, 'KEY_WOW64_64KEY', 0), getattr(api, 'KEY_WOW64_32KEY', 0)]:
                try:
                    with api.OpenKey(api.HKEY_LOCAL_MACHINE, name, 0, api.KEY_READ | view):
                        found.append('HKLM\\' + name)
                except FileNotFoundError:
                    pass
        return sorted(set(found))
    if platform == 'darwin':
        base = Path('/Library/Application Support')
        directories = [base / browser / 'NativeMessagingHosts' for browser in
                       ['Mozilla', 'Google/Chrome', 'Chromium', 'Microsoft Edge', 'BraveSoftware/Brave-Browser']]
    else:
        directories = [Path(path) for path in [
            '/usr/lib/mozilla/native-messaging-hosts', '/usr/lib64/mozilla/native-messaging-hosts',
            '/usr/share/mozilla/native-messaging-hosts', '/usr/lib/firefox/native-messaging-hosts',
            '/etc/chromium/native-messaging-hosts', '/etc/opt/chrome/native-messaging-hosts',
            '/etc/opt/chrome-beta/native-messaging-hosts', '/etc/opt/edge/native-messaging-hosts',
            '/etc/brave/native-messaging-hosts']]
    return [str(path) for directory in directories
            if os.path.lexists(path := directory / (OFFICIAL + '.json'))]


def locations(home, platform, config=None):
    if platform == 'darwin':
        base = home / 'Library/Application Support'
        return base / 'Mozilla/NativeMessagingHosts', [
            base / browser / 'NativeMessagingHosts'
            for browser in ('Google/Chrome', 'Chromium', 'Microsoft Edge',
                            'BraveSoftware/Brave-Browser')]
    base = config or home / '.config'
    return home / '.mozilla/native-messaging-hosts', [
        base / browser / 'NativeMessagingHosts'
        for browser in ('google-chrome', 'chromium', 'microsoft-edge',
                        'BraveSoftware/Brave-Browser')]


def registration_plan(args, home, platform, folder, config=None):
    suffix = '.exe' if platform == 'win32' else ''
    own_binary = folder / ('rw-pass-browser-host' + suffix)
    official_binary = folder / ('keepassxc-wrapper' + suffix)
    registrations = []
    manifests = {}
    target = getattr(args, 'chromium_target', None)
    # Only Chrome's targeted registration gets the Parendum store identity.
    # Older release scripts supplied this ID explicitly. Check it if provided.
    store_id = FORK_CHROME if target == 'chrome' else None
    requested = getattr(args, 'chrome_store_id', None)
    if requested is not None and requested != store_id:
        raise ValueError('--chrome-store-id must match Parendum’s ID and requires --chromium-target chrome')
    if target and args.protocol != 'rw_pass_browser':
        raise ValueError('--chromium-target requires --protocol rw_pass_browser')
    if target and not (store_id or args.chrome_id):
        raise ValueError('This browser requires an explicit --chrome-id')
    browsers = ('chrome', 'chromium', 'edge', 'brave')
    if target == 'brave' and platform == 'win32':
        raise ValueError('Brave registration on Windows is not configured')
    for name, binary, firefox_id, chrome_ids in [
        (OWN, own_binary, 'rw-pass@ruiz.wang', [args.chrome_id] if args.chrome_id else []),
        (FORK, official_binary, FORK_FIREFOX, [i for i in (store_id, args.chrome_id) if i]),
        (OFFICIAL, official_binary, OFFICIAL_FIREFOX,
         [OFFICIAL_CHROME] + ([args.keepassxc_chrome_id] if args.keepassxc_chrome_id else [])),
    ]:
        if name == OWN and args.protocol not in ('rw_pass', 'both'):
            continue
        if name == FORK and args.protocol != 'rw_pass_browser':
            continue
        if name == OFFICIAL and args.protocol not in ('keepassxc', 'both'):
            continue
        base = dict(name=name, description='RW Pass browser bridge', path=str(binary), type='stdio')
        firefox = {**base, 'allowed_extensions': [firefox_id]}
        chromium = {**base, 'allowed_origins': [f'chrome-extension://{identifier}/'
                                                for identifier in dict.fromkeys(chrome_ids)]}
        if platform == 'win32':
            prefix = {OFFICIAL: 'keepassxc', FORK: 'rw-pass-browser', OWN: 'rw-pass'}[name]
            firefox_file = folder / f'{prefix}-firefox-host.json'
            if not target:
                manifests[str(firefox_file)] = encoded(firefox)
                registrations.append(dict(kind='registry', path=rf'Software\Mozilla\NativeMessagingHosts\{name}',
                                          value=str(firefox_file), official=name == OFFICIAL))
            if chrome_ids:
                chromium_file = folder / f"{prefix}-{target or 'chromium'}-host.json"
                manifests[str(chromium_file)] = encoded(chromium)
                for kind, browser in zip(browsers, (r'Google\Chrome', 'Chromium', r'Microsoft\Edge')):
                    if target and target != kind:
                        continue
                    registrations.append(dict(kind='registry', path=rf'Software\{browser}\NativeMessagingHosts\{name}',
                                              value=str(chromium_file), official=name == OFFICIAL))
        else:
            firefox_dir, chromium_dirs = locations(home, platform, config)
            if not target:
                registrations.append(dict(kind='file', path=str(firefox_dir / (name + '.json')),
                                          contents=encoded(firefox), official=name == OFFICIAL,
                                          executable=str(binary)))
            if chrome_ids:
                for kind, directory in zip(browsers, chromium_dirs):
                    if target and target != kind:
                        continue
                    registrations.append(dict(kind='file', path=str(directory / (name + '.json')),
                                              contents=encoded(chromium), official=name == OFFICIAL,
                                              executable=str(binary)))
    return registrations, manifests


def read_ledger(folder):
    path = folder / LEDGER
    if not path.exists():
        return {'version': 1, 'entries': []}
    if path.is_symlink() or path.stat().st_size > 1024 * 1024:
        raise RuntimeError('Unsafe registration backup file')
    result = json.loads(path.read_text())
    if result.get('version') != 1 or not isinstance(result.get('entries'), list):
        raise RuntimeError('Invalid registration backup file')
    return result


def install(args, root, home, platform, folder, config=None, registry=None, build=True, system_locations=None):
    registrations, manifests = registration_plan(args, home, platform, folder, config)
    registry = registry or (Registry() if platform == 'win32' else None)
    ledger = read_ledger(folder)
    if args.protocol in ('keepassxc', 'both'):
        systems = system_registrations(platform, registry) if system_locations is None else system_locations
        all_owned_registrations = all(
            (is_installed_file(snapshot(Path(item['path'])), item['executable'])
             if item['kind'] == 'file' else registry.snapshot(item['path']).get('value') == item['value'])
            for item in registrations if item['official'])
        if systems and not args.takeover_keepassxc and not all_owned_registrations:
            raise RuntimeError('Machine-wide KeePassXC registration would be shadowed: ' + ', '.join(systems)
                               + '. Use --takeover-keepassxc after review; system files remain untouched.')
    backups = {(entry['kind'], entry['path']): entry for entry in ledger['entries']}
    for registration in registrations:
        if not registration['official']:
            continue
        original = (snapshot(Path(registration['path'])) if registration['kind'] == 'file'
                    else registry.snapshot(registration['path']))
        owned = (is_installed_file(original, registration['executable'])
                 if registration['kind'] == 'file'
                 else original.get('value') == registration['value'])
        if original['kind'] != 'absent' and not owned and not args.takeover_keepassxc:
            raise RuntimeError(f'Existing KeePassXC registration preserved: {registration["path"]}. '
                               'Review it and use --takeover-keepassxc to back up and replace it explicitly.')
        identifier = (registration['kind'], registration['path'])
        if identifier in backups and not owned and original != backups[identifier]['original']:
            raise RuntimeError(f'Registration changed after its backup; preserved: {registration["path"]}. '
                               'Review the saved backup before taking over a new registration.')
        if identifier not in backups:
            backups[identifier] = {'kind': registration['kind'], 'path': registration['path'],
                                   'original': original}
        entry = backups[identifier]
        entry['installed'] = (hashlib.sha256(registration['contents']).hexdigest()
                              if registration['kind'] == 'file' else registration['value'])
    if args.dry_run:
        for registration in registrations:
            print(f'Would register {registration["path"]}')
        return
    if build:
        subprocess.run(['cargo', 'build', '--release', '--locked', '--manifest-path',
                        str(root / 'browser/host/Cargo.toml')], check=True)
    folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    if platform != 'win32':
        folder.chmod(0o700)
    suffix = '.exe' if platform == 'win32' else ''
    for name in ['rw-pass-browser-host', 'keepassxc-wrapper']:
        source = root / 'browser/host/target/release' / (name + suffix)
        # Atomic replacement permits an already-running native host to finish.
        atomic_write(folder / source.name, source.read_bytes(), 0o700)
    ledger['entries'] = list(backups.values())
    # Persist original registrations BEFORE any takeover, including absent slots.
    if any(registration['official'] for registration in registrations):
        atomic_write(folder / LEDGER, encoded(ledger))
    for path, content in manifests.items():
        atomic_write(Path(path), content)
    for registration in registrations:
        if registration['kind'] == 'file':
            atomic_write(Path(registration['path']), registration['contents'])
        else:
            registry.install(registration['path'], registration['value'])
        print(f'Installed {registration["path"]}')
    print('Select the matching browser integration in RW Pass settings, unlock a vault, '
          'then connect the extension. Browser pairing requires approval in RW Pass.')


def restore(folder, registry=None, dry_run=False):
    ledger = read_ledger(folder)
    entries = ledger['entries']
    if not entries:
        print('No KeePassXC registration backup to restore.')
        return
    if any(entry['kind'] == 'registry' for entry in entries):
        registry = registry or Registry()
    restore_entries = []
    for entry in entries:
        if entry['kind'] == 'file':
            current = snapshot(Path(entry['path']))
            owned = current['kind'] == 'file' and hashlib.sha256(base64.b64decode(current['data'])).hexdigest() == entry['installed']
        else:
            current = registry.snapshot(entry['path'])
            owned = current.get('value') == entry['installed']
        if current == entry['original']:
            continue  # An interrupted restore already completed this slot.
        if not owned:
            raise RuntimeError(f'Registration changed since RW Pass installation; preserved: {entry["path"]}')
        restore_entries.append(entry)
    if dry_run:
        for entry in restore_entries:
            print(f'Would restore {entry["path"]}')
        return
    for entry in restore_entries:
        original = entry['original']
        if entry['kind'] == 'registry':
            registry.restore(entry['path'], original)
        else:
            path = Path(entry['path'])
            if original['kind'] == 'absent':
                path.unlink(missing_ok=True)
            elif original['kind'] == 'file':
                atomic_write(path, base64.b64decode(original['data']), original['mode'])
            elif original['kind'] == 'symlink':
                temporary = path.with_name(path.name + '.rw-pass-restore')
                if os.path.lexists(temporary):
                    raise RuntimeError('Restore temporary path already exists')
                try:
                    temporary.symlink_to(original['target'])
                    os.replace(temporary, path)
                finally:
                    temporary.unlink(missing_ok=True)
        print(f'Restored {entry["path"]}')
    (folder / LEDGER).unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--chrome-id', help='ID of the unpacked RW Pass Chromium extension')
    parser.add_argument('--chrome-store-id',
                        help='Optional check against the built-in RW Pass Browser Chrome Web Store ID')
    parser.add_argument('--chromium-target', choices=['chrome', 'chromium', 'edge', 'brave'],
                        help='Register only this browser. Chrome includes the Parendum store ID automatically')
    parser.add_argument('--protocol', choices=['rw_pass', 'rw_pass_browser', 'keepassxc', 'both'], default='rw_pass')
    parser.add_argument('--keepassxc-chrome-id', help='Optional explicitly trusted unpacked official extension ID')
    parser.add_argument('--takeover-keepassxc', action='store_true', help='Back up and replace existing KeePassXC registrations')
    parser.add_argument('--restore-keepassxc', action='store_true', help='Restore prior official registrations safely')
    parser.add_argument('--dry-run', action='store_true', help='Preview registrations without building or changing files')
    args = parser.parse_args()
    for identifier in [args.chrome_id, args.keepassxc_chrome_id]:
        if identifier and not re.fullmatch('[a-p]{32}', identifier):
            parser.error('Chrome extension IDs must contain 32 lowercase letters a-p')
    if sys.platform not in ('linux', 'darwin', 'win32'):
        parser.error('Requires Linux, macOS or Windows')
    root = Path(__file__).resolve().parents[1]
    home = Path.home()
    folder = (Path(os.environ['LOCALAPPDATA']) / 'RWPass/bin' if sys.platform == 'win32'
              else home / '.rw-pass/bin')
    try:
        if args.restore_keepassxc:
            restore(folder, dry_run=args.dry_run)
        else:
            config = Path(os.environ.get('XDG_CONFIG_HOME', str(home / '.config')))
            install(args, root, home, sys.platform, folder, config)
    except (RuntimeError, ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'{error}\n')


if __name__ == '__main__':
    main()
