#!/usr/bin/env python3
"""Stage Safari resources without changing the Mozilla-signed Firefox sources."""
import json
from pathlib import Path
import shutil
import sys

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / 'browser/extension'


ASSETS = {'_locales', 'background', 'bootstrap', 'common', 'content', 'css',
          'fonts', 'icons', 'options', 'popups'}
EXTENSIONS = {'.css', '.html', '.js', '.json', '.png', '.svg', '.woff2'}
POLYFILL = 'common/browser-polyfill.min.js'


def stage(destination):
    destination = destination.resolve()
    if destination == SOURCE or SOURCE in destination.parents:
        raise ValueError('Refusing to overwrite the shared browser sources')
    manifest = json.loads((SOURCE / 'manifest.json').read_text())
    manifest.pop('browser_specific_settings')
    manifest.pop('optional_permissions')
    manifest['options_ui'].pop('open_in_tab')
    manifest['permissions'] = [p for p in manifest['permissions']
                               if p not in ('webRequestBlocking', 'webRequest', 'notifications')]
    # Never inject unsupported passkey overrides into Safari pages.
    manifest['content_scripts'] = [item for item in manifest['content_scripts']
                                   if 'content/passkeys-inject.js' not in item['js']]
    manifest['web_accessible_resources'].remove('content/passkeys.js')
    for item in manifest['content_scripts']:
        item['js'].remove(POLYFILL)
        item['matches'] = ['https://*/*', 'http://*/*']
    scripts = manifest['background']['scripts']
    scripts.remove(POLYFILL)
    scripts.insert(scripts.index('background/init.js'), 'background/safari.js')
    manifest['background']['persistent'] = True
    destination.mkdir(parents=True, exist_ok=True)
    for path in SOURCE.rglob('*'):
        rel = path.relative_to(SOURCE)
        if path.is_symlink() or any(name.startswith('.') for name in rel.parts):
            continue
        if not path.is_file() or rel.as_posix() == POLYFILL or path.name.startswith('passkeys'):
            continue
        if rel.as_posix() not in ('LICENSE', 'UPSTREAM.md') and (
                rel.parts[0] not in ASSETS or path.suffix not in EXTENSIONS):
            continue
        target = destination / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        if path.suffix == '.html':
            html = path.read_text().replace(f'<script src="../{POLYFILL}"></script>', '')
            target.write_text(html.replace('BROWSER.md#rw-pass-browser', 'BROWSER.md#safari-on-macos'))
        elif rel.parts[0] == '_locales':
            target.write_text(path.read_text().replace('Firefox', 'Safari'))
        else:
            shutil.copyfile(path, target)
    shutil.copyfile(ROOT / 'browser/safari/transport.js', destination / 'background/safari.js')
    # Safari provides neither Chrome managed storage nor extension notifications.
    def replace(name, old, new):
        path = destination / name
        text = path.read_text()
        if text.count(old) != 1:
            raise RuntimeError(f'Review Safari compatibility for {name}')
        path.write_text(text.replace(old, new))
    replace('background/page.js', 'page.isFirefox ? browser.storage.managed : chrome.storage.managed',
            'undefined')
    # Pending form submissions belong to this background page only.
    credentials = destination / 'background/credentials.js'
    credentials.write_text(credentials.read_text().replace('browser.storage.session', 'safariForms'))
    replace('common/global.js', 'browser.notifications.create(', 'browser.notifications?.create(')
    replace('background/browserAction.js', 'browserActionWrapper.setBadgeBackgroundColor(',
            'browserActionWrapper.setBadgeBackgroundColor?.(')
    replace('options/options.html', '</body>', '<script src="safari.js"></script>\n</body>')
    shutil.copyfile(ROOT / 'browser/safari/options.js', destination / 'options/safari.js')
    (destination / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')


if __name__ == '__main__':
    stage(Path(sys.argv[1]))
