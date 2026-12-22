"""Chrome Web Store transformations. Only operate on a fresh staging directory."""
import hashlib
import json
from pathlib import Path
import shutil
import tempfile
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED


def replace_block(path, start, end, replacement=''):
    text = path.read_text(encoding='utf-8')
    if text.count(start) != 1 or text.count(end) != 1:
        raise ValueError(f'Check store adapter for {path.name}: {start!r} to {end!r}')
    first = text.index(start)
    last = text.index(end, first)
    path.write_text(text[:first] + replacement + text[last:], encoding='utf-8')


def prepare(out, assets, manifest, replace):
    # HTTP(S) host access already provides the matching tab URLs. Copying
    # diagnostic text is a user click. Only unsupported auto-type used cookies.
    for permission in ('activeTab', 'tabs', 'clipboardWrite', 'cookies'):
        manifest['permissions'].remove(permission)
    manifest.pop('homepage_url')  # Private checkout. Bundle help for offline use.
    manifest['icons']['128'] = 'icons/store-128.png'
    shutil.copyfile(assets / 'icon-128.png', out / manifest['icons']['128'])
    manifest['content_security_policy'] = {
        'extension_pages': "script-src 'self'; object-src 'none'; connect-src 'none'"
    }
    for command in ('request_autotype', 'show_password_generator', 'lock_database'):
        del manifest['commands'][command]
    background = out / 'background'
    replace_block(background / 'page.js', '/**\n * Gets the top level domain', 'const createContextMenuItem =')
    replace_block(background / 'keepass.js', 'keepass.requestAutotype =', '// Keyring\n')
    replace_block(background / 'keepass.js', '// Implements retrieval of Related Origin', 'keepass.clearErrorMessage =')
    # Ship only the native transport. Fail closed if the shared adapter changes.
    client = background / 'client.js'
    replace_block(client, 'keepassClient.webSocket = null;\n\nconst WEBSOCKET_PORT', 'const kpErrors =')
    replace_block(client, '    if (page?.settings?.connectionMethod === ConnectionMethod.WEBSOCKET &&',
                  "        logError('No native messaging port defined.');",
                  '    if (!keepassClient.nativePort) {\n')
    socket_condition = '    if (page?.settings?.connectionMethod === ConnectionMethod.WEBSOCKET) {'
    replace_block(client, socket_condition, '    const response = await message.promise;',
                  '    keepassClient.nativePort.postMessage(request);\n')
    replace_block(background / 'keepass.js', socket_condition, '    keepass.generateNewKeyPair();',
                  '    keepassClient.connectToNative();\n')
    native, marker, socket = client.read_text(encoding='utf-8').partition('// WebSocket related')
    if not marker or 'new WebSocket(' not in socket:
        raise ValueError('Check native client adapter')
    client.write_text(native, encoding='utf-8')
    for feature, version in [('passkeys', '2.7.7'), ('passkeysDefaultGroup', '2.7.10'),
                             ('passwordGenerator', '2.7.0'), ('downloadFaviconAfterSave', '2.7.0')]:
        replace(background / 'keepass.js', f"{feature}: versionResults['{version}']", f'{feature}: false')
    for line in (
        "    'request_autotype': keepass.requestAutotype,",
        "    'generate_password': keepass.generatePassword,",
        "    'passkeys_get': keepass.passkeysGet,",
        "    'passkeys_register': keepass.passkeysRegister,",
        "    'lock_database': kpxcEvent.lockDatabase,",
    ):
        replace(background / 'event.js', line + '\n', '')
    for line in (
        "    { title: tr('contextMenuRequestGlobalAutoType'), action: 'request_autotype' }",
        "    { title: tr('contextMenuShowPasswordGenerator'), action: 'show_password_generator' },",
    ):
        replace(background / 'init.js', line + '\n', '')
    replace(background / 'page.js', 'page.settings.autoReconnect = false;',
            'page.settings.autoReconnect = false;\n        page.settings.usePasswordGeneratorIcons = false;')
    replace_block(out / 'options/getting_started.html', '<!-- Enable Passkeys -->', '<!-- Autofill HTTP')
    replace_block(out / 'options/options.html', '<!-- Activate password icons -->', '<!-- Activate TOTP')
    replace(out / 'options/options.html', '<span data-i18n="contextMenuShowPasswordGenerator"></span>: '
            '<span id="show_password_generator-shortcut">error</span>', '')
    with (out / 'popups/popup.css').open('a', encoding='utf-8') as css:
        css.write('\n/* Lock the vault in the desktop app. */\n#lock-database-button {display:none!important}\n')

    for name in ('privacy.html', 'help.html'):
        shutil.copyfile(assets / name, out / name)
    for path in out.rglob('*.html'):
        text = path.read_text(encoding='utf-8')
        for suffix, target in [('/blob/master/docs/BROWSER.md#chromium', 'help.html'),
                               ('/issues/new', 'help.html#support'), ('/issues', 'help.html#support'),
                               ('#readme', 'privacy.html'), ('', 'help.html')]:
            text = text.replace('https://github.com/iruizr7/RW-Pass' + suffix + '"', '../' + target + '"')
        path.write_text(text, encoding='utf-8')
    for path in (out / '_locales').glob('*/messages.json'):
        texts = json.loads(path.read_text(encoding='utf-8'))
        spanish = path.parent.name == 'es'
        for key, en, es in [
            ('optionsAboutGitHub', 'Setup and privacy', 'Configuración y privacidad'),
            ('optionsAboutCreateNewIssue', 'Contact support', 'Contactar con soporte'),
            ('popupTroubleshootingLinkText', 'Troubleshooting', 'Solución de problemas'),
            ('documentationGettingStarted', 'Connect to RW Pass', 'Conectar a RW Pass'),
            ('documentationUserGuide', 'Privacy policy', 'Política de privacidad'),
            ('documentationTroubleshootingGuide', 'Get help', 'Obtener ayuda'),
        ]:
            if path.parent.name in ('en', 'es'):
                texts[key] = {'message': es if spanish else en}
            else:
                texts.pop(key, None)  # Fall back to the bundled English help labels.
        if path.parent.name in ('en', 'en_GB', 'es'):
            texts['extensionDescription'] = {'message': (
                'Rellena y guarda credenciales en Chrome con RW Pass. Requiere la aplicación de escritorio y el puente local.'
                if spanish else
                'Fill and save logins in Chrome with your RW Pass vault. Requires the desktop app and local browser bridge.'
            )}
        path.write_text(json.dumps(texts, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')


def release(destination, stage):
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination) as tmp:
        folder = Path(tmp) / 'extension'
        version = stage(folder, store=True)
        archive = destination / f'rw-pass-browser-{version}.zip'
        # Fixed timestamps, file modes and order for reproducible uploads.
        with ZipFile(Path(tmp) / 'upload.zip', 'w') as package:
            for path in sorted(folder.rglob('*')):
                if path.is_file():
                    entry = ZipInfo(path.relative_to(folder).as_posix())
                    entry.create_system = 3
                    entry.external_attr = 0o100644 << 16
                    package.writestr(entry, path.read_bytes(), compress_type=ZIP_DEFLATED)
        (Path(tmp) / 'upload.zip').replace(archive)
        for name in ('privacy.html', 'help.html', 'icons/store-128.png'):
            shutil.copyfile(folder / name, destination / Path(name).name)
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        archive.with_suffix('.zip.sha256').write_text(f'{digest}  {archive.name}\n', encoding='ascii')
        print(f'{archive}\nSHA-256 {digest}')
