#!/usr/bin/env python3
"""Build an unpacked Chromium extension or a Chrome Web Store upload."""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'browser/extension'
CHROMIUM = ROOT / 'browser/chromium'
HOSTS = ['https://*/*', 'http://*/*']


def development_id(key):
    digest = hashlib.sha256(base64.b64decode(key, validate=True)).hexdigest()[:32]
    return ''.join(chr(ord('a') + int(n, 16)) for n in digest)


def replace(path, old, new):
    text = path.read_text(encoding='utf-8')
    if text.count(old) != 1:
        raise ValueError(f'Check Chromium adapter for {path.name}: expected one {old!r}')
    path.write_text(text.replace(old, new), encoding='utf-8')


def stage(out, *, store=False):
    manifest = json.loads((SOURCE / 'manifest.json').read_text(encoding='utf-8'))
    manifest.pop('browser_specific_settings')
    manifest['manifest_version'] = 3
    manifest['minimum_chrome_version'] = '105'
    if not store:
        manifest['key'] = (CHROMIUM / 'development-key.txt').read_text(encoding='utf-8').strip()
    manifest['action'] = manifest.pop('browser_action')
    manifest['icons'] = {str(n): 'icons/rw-pass.png' for n in (16, 32, 48, 128)}
    manifest['action']['default_icon'] = 'icons/rw-pass-colored-normal.png'
    scripts = manifest['background']['scripts']
    manifest['background'] = {'service_worker': 'worker.js'}
    manifest['permissions'] = [p for p in manifest['permissions']
                               if p not in (*HOSTS, 'webRequestBlocking')]
    manifest['permissions'].extend(['webRequestAuthProvider', 'alarms'])
    manifest['host_permissions'] = HOSTS
    manifest['storage'] = {'managed_schema': 'managed_storage.json'}
    # RW Pass does not handle passkeys. Do not intercept navigator.credentials.
    manifest['content_scripts'] = [cs for cs in manifest['content_scripts']
                                   if 'content/passkeys-inject.js' not in cs['js']]
    for cs in manifest['content_scripts']:
        cs['matches'] = HOSTS
        cs.pop('exclude_matches', None)
    manifest['web_accessible_resources'] = [{
        'resources': [r for r in manifest['web_accessible_resources']
                      if r != 'content/passkeys.js'],
        'matches': HOSTS,
    }]
    for path in SOURCE.rglob('*'):
        rel = path.relative_to(SOURCE)
        if path.is_symlink() or not path.is_file() or any(p.startswith('.') for p in rel.parts):
            continue
        if path.name.startswith('passkeys') or path.name == 'manifest.json':
            continue
        if rel.as_posix() not in ('LICENSE', 'UPSTREAM.md', 'managed_storage.json') and (
                rel.parts[0] not in {'_locales', 'background', 'bootstrap', 'common', 'content',
                                     'css', 'fonts', 'icons', 'options', 'popups'}
                or path.suffix not in {'.css', '.html', '.js', '.json', '.png', '.svg', '.woff2'}):
            continue
        target = out / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        if path.suffix == '.html':
            target.write_text(path.read_text(encoding='utf-8').replace('BROWSER.md#rw-pass-browser', 'BROWSER.md#chromium'), encoding='utf-8')
        elif rel.parts[0] == '_locales':
            target.write_text(path.read_text(encoding='utf-8').replace('Firefox', 'Chromium'), encoding='utf-8')
        else:
            shutil.copyfile(path, target)
    for icon in (CHROMIUM / 'icons').glob('*.png'):
        shutil.copyfile(icon, out / 'icons' / icon.name)

    # Keep shared handlers but replace the persistent background page startup.
    init = out / 'background/init.js'
    definitions, marker, startup = init.read_text(encoding='utf-8').partition('\n(async () => {')
    if not marker or 'await initListeners();' not in startup:
        raise ValueError('Check Chromium initialization against the Firefox entry point')
    init.write_text(definitions, encoding='utf-8')
    action = out / 'background/browserAction.js'
    replace(action, "window.matchMedia('(prefers-color-scheme: dark)').matches",
            "globalThis.matchMedia?.('(prefers-color-scheme: dark)')?.matches")
    replace(action, '${state}.svg', '${state}.png')
    # Never select a WebSocket from an imported set of preferences.
    replace(out / 'background/page.js', 'page.settings.autoReconnect = false;',
            'page.settings.autoReconnect = false;\n        page.settings.connectionMethod = ConnectionMethod.NATIVE_MESSAGING;')
    # Status polling can overlap an interactive approval. Use the identity
    # returned by that approval, not a mutable value from a later status check.
    client = out / 'background/keepass.js'
    replace(client, 'keepass.setCryptoKey(response.id, idKey);',
            "if (!response.hash) return AssociatedAction.NOT_ASSOCIATED;\n"
            "            keepass.saveKey(response.hash, response.id, idKey);")
    replace(client, 'const hash = response.hash || 0;\n            keepass.deleteKey(hash);',
            '// A missing reply does not authorize removal of a saved pairing.')
    replace(client, 'const [ enableTimeout = false, triggerUnlock = false ] = args;\n    const kpAction = kpActions.GET_DATABASE_HASH;',
            'const [ enableTimeout = false, triggerUnlock = false, attempt = 0 ] = args;\n    const kpAction = kpActions.GET_DATABASE_HASH;')
    replace(client, 'if (response.message && response.nonce) {', """// A busy bridge rejects concurrent status probes. Retry only passive reads.
        if (Number(response?.errorCode) === 6 && !triggerUnlock && attempt < 2) {
            await new Promise(resolve => setTimeout(resolve, 75 * (attempt + 1)));
            return keepass.getDatabaseHash(tab, [enableTimeout, false, attempt + 1]);
        }
        if (response.message && response.nonce) {""")
    replace(client, 'keepass.handleError(tab, response.errorCode, response.error);',
            """const code = Number(response.errorCode);
            const message = code === 1 ? tr('usernameLockedFieldText')
                : code === 6 ? tr('rwPassBusy') : response.error;
            keepass.handleError(tab, response.errorCode, message);""")
    for language, text in [('en', 'RW Pass is busy. Try again shortly.'),
                           ('es', 'RW Pass está ocupado. Vuelve a intentarlo en unos segundos.')]:
        locale = out / '_locales' / language / 'messages.json'
        messages = json.loads(locale.read_text(encoding='utf-8'))
        messages['rwPassBusy'] = {'message': text}
        locale.write_text(json.dumps(messages, ensure_ascii=False, indent=2), encoding='utf-8')
    replace(out / 'popups/popup.html',
            '<div id="database-not-opened">\n        <p data-i18n="popupErrorEncountered"></p>',
            '<div id="database-not-opened">')
    # Pairing is independent of page access. Internal pages, restricted sites
    # and tabs opened before installation may have no content script.
    replace(out / 'popups/popup.js', """    await browser.tabs.sendMessage(tab.id, {
        action: message
    });

    return true;""", """    if (!tab.url?.startsWith('https://') && !tab.url?.startsWith('http://')) {
        return false;
    }
    try {
        await browser.tabs.sendMessage(tab.id, { action: message });
        return true;
    } catch (error) {
        if (!error.message?.includes('Receiving end does not exist')
            && !error.message?.includes('No tab with id')) throw error;
        return false;
    }""")
    worker = 'importScripts(' + ',\n    '.join(map(json.dumps, scripts)) + ');\n'
    (out / 'worker.js').write_text(worker + (CHROMIUM / 'worker.js').read_text(encoding='utf-8'), encoding='utf-8')
    if store:
        from chrome_store import prepare
        prepare(out, CHROMIUM / 'store', manifest, replace)
    (out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
    return manifest['version'] if store else development_id(manifest['key'])


def package(destination):
    if destination.is_symlink():
        raise ValueError('Choose a directory, not a symlink')
    destination = destination.resolve()
    key = (CHROMIUM / 'development-key.txt').read_text(encoding='utf-8').strip()
    if destination.exists() and any(destination.iterdir()):
        if any(path.is_symlink() for path in destination.rglob('*')):
            raise ValueError('Refusing to overwrite links in the build directory')
        old = destination / 'manifest.json'
        if not old.is_file() or json.loads(old.read_text(encoding='utf-8')).get('key') != key:
            raise ValueError('Choose an empty directory or an existing RW Pass Chromium build')
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        result = stage(Path(tmp))
        shutil.copytree(tmp, destination, dirs_exist_ok=True)
    return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('destination', type=Path, nargs='?', help='Unpacked output directory')
    parser.add_argument('--store', action='store_true',
                        help='Build the upload ZIP and listing assets under artifacts/chrome-store')
    parser.add_argument('--install', choices=['chrome', 'chromium', 'edge', 'brave'],
                        help='Also build and register the native bridge for this browser only')
    args = parser.parse_args()
    if args.store:
        if args.install or args.destination:
            parser.error('--store cannot install or overwrite an unpacked build')
        from chrome_store import release
        release(ROOT / 'artifacts/chrome-store', stage)
        sys.exit(0)
    args.destination = args.destination or ROOT / 'artifacts/chromium/extension'
    extension_id = package(args.destination)
    if args.install:
        subprocess.run([sys.executable, str(ROOT / 'scripts/install-browser-host.py'),
                        '--protocol', 'rw_pass_browser', '--chrome-id', extension_id,
                        '--chromium-target', args.install], check=True)
        print(f'Load unpacked from {args.destination.resolve()}')
    print(extension_id)
