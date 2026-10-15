#!/usr/bin/env python3
"""Independent managed SSH identity test against a disposable OpenSSH server.

Usage: sftp_managed_key.py [PATH_TO_LIBRW_PASS_CORE]
Creates only temporary keys/vaults/configuration and binds 127.0.0.1. Does not
read SSH user configuration, known_hosts, existing keys, or personal vaults.
Requires OpenSSH sshd/ssh-keygen; password compatibility is covered separately
by core's real SSH password_and_private_key_authentication_and_pinning test.
"""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import pwd
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time
import uuid

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_LIBRARY = ROOT / 'artifacts/core-groups-target/release/librw_pass_core.so'


def load_library(path):
    library = ctypes.CDLL(str(path.resolve()))
    library.rw_call.argtypes = [ctypes.c_char_p]
    library.rw_call.restype = ctypes.c_void_p
    library.rw_free.argtypes = [ctypes.c_void_p]
    return library


def request(library, operation, expected_error=None, **arguments):
    pointer = library.rw_call(json.dumps({'op': operation, **arguments}).encode())
    assert pointer, 'Core returned a null ABI response'
    try:
        response = json.loads(ctypes.string_at(pointer))
    finally:
        library.rw_free(pointer)
    if expected_error:
        assert not response['ok'] and response['code'] == expected_error, response
        return response
    assert response['ok'], response
    return response['data']


def generate_key(path, passphrase=''):
    subprocess.run(['ssh-keygen', '-q', '-t', 'ed25519', '-N', passphrase, '-f', str(path)],
                   check=True, capture_output=True)


def fingerprint(public_key, directory):
    public_file = directory / 'fingerprint-oracle.pub'
    public_file.write_text(public_key.rstrip() + '\n')
    result = subprocess.run(['ssh-keygen', '-lf', str(public_file), '-E', 'sha256'],
                            check=True, capture_output=True, text=True)
    return result.stdout.split()[1]


def main():
    library_path = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_LIBRARY
    if len(sys.argv) > 2 and sys.argv[2] == '--ensure-only':
        result = request(load_library(library_path), 'sftp_key_ensure', directory=sys.argv[3])
        print(json.dumps(result))  # Public metadata only, for process-restart oracle.
        return
    assert os.name == 'posix', 'This OpenSSH integration harness requires Unix'
    sshd = shutil.which('sshd')
    assert sshd and shutil.which('ssh-keygen'), 'OpenSSH tools required'
    library = load_library(library_path)
    print('Core SHA256:', hashlib.sha256(library_path.read_bytes()).hexdigest())
    with tempfile.TemporaryDirectory(prefix='rw-pass-managed-sftp-') as temporary:
        directory = Path(temporary)
        managed = directory / 'app-support-identity'
        identity = request(library, 'sftp_key_ensure', directory=str(managed))
        assert set(identity) == {'public_key', 'fingerprint'}, 'Private metadata leaked'
        assert identity['public_key'].startswith('ssh-ed25519 ')
        assert identity['fingerprint'] == fingerprint(identity['public_key'], directory)
        private = managed / 'identity_ed25519'
        before = private.stat()
        assert stat.S_IMODE(managed.stat().st_mode) == 0o700
        assert stat.S_IMODE(before.st_mode) == 0o600
        assert before.st_uid == os.getuid() and before.st_nlink == 1
        assert request(library, 'sftp_key_ensure', directory=str(managed)) == identity
        after = private.stat()
        assert (before.st_ino, before.st_mtime_ns, before.st_size) == (
            after.st_ino, after.st_mtime_ns, after.st_size), 'Ensure rewrote existing identity'
        restarted = subprocess.run(
            [sys.executable, str(Path(__file__).resolve()), str(library_path.resolve()),
             '--ensure-only', str(managed)], check=True, capture_output=True, text=True)
        assert json.loads(restarted.stdout) == identity
        private.chmod(0o644)
        try:
            request(library, 'sftp_key_ensure', expected_error='managed_key_unsafe',
                    directory=str(managed))
        finally:
            private.chmod(0o600)
        alias = directory / 'identity-directory-alias'
        alias.symlink_to(managed, target_is_directory=True)
        request(library, 'sftp_key_ensure', expected_error='managed_key_unsafe',
                directory=str(alias))
        assert request(library, 'sftp_key_ensure', directory=str(managed)) == identity
        print('PASS: unsafe permissions and final-directory symlink rejected without rotating identity')
        print('PASS: Ed25519 generation, public-only metadata, ssh-keygen fingerprint oracle, '
              '0700/0600 permissions and stable reuse across process restart')

        generate_key(directory / 'server-host')
        generate_key(directory / 'external-client')
        generate_key(directory / 'external-encrypted', 'disposable-test-passphrase')
        authorized = directory / 'authorized_keys'
        authorized.write_text('')
        with socket.socket() as reservation:
            reservation.bind(('127.0.0.1', 0))
            port = reservation.getsockname()[1]
        config_file = directory / 'sshd_config'
        config_file.write_text('\n'.join([
            'ListenAddress 127.0.0.1', f'Port {port}',
            f'HostKey {directory / "server-host"}',
            f'PidFile {directory / "sshd.pid"}', f'AuthorizedKeysFile {authorized}',
            'StrictModes no', 'PasswordAuthentication no',
            'KbdInteractiveAuthentication no', 'UsePAM no',
            'Subsystem sftp internal-sftp', 'LogLevel VERBOSE', '',
        ]))
        with (directory / 'sshd.log').open('w+') as log:
            server = subprocess.Popen([sshd, '-D', '-e', '-f', str(config_file)], stderr=log)
            try:
                for _ in range(100):
                    assert server.poll() is None, 'Disposable sshd failed to start'
                    try:
                        with socket.create_connection(('127.0.0.1', port), timeout=.1):
                            break
                    except OSError:
                        time.sleep(.02)
                else:
                    raise AssertionError('Disposable sshd did not listen')
                remote = directory / 'server-vault.kdbx'
                local = directory / 'cache.kdbx'
                config = dict(host='127.0.0.1', port=port,
                              username=pwd.getpwuid(os.getuid()).pw_name,
                              remote_path=str(remote), auth_method='managed_key',
                              managed_key_directory=str(managed))
                host_pin = request(library, 'sftp_probe', config=config)['fingerprint']
                assert host_pin == fingerprint((directory / 'server-host.pub').read_text(), directory)
                request(library, 'create', path=str(local), password='disposable-managed-sftp',
                        name='Disposable managed SFTP')
                request(library, 'sync', expected_error='pin_required', config=config,
                        cache_path=str(local))
                config['host_key_sha256'] = host_pin
                missing = directory / 'never-prepared-identity'
                request(library, 'sync', expected_error='managed_key_missing',
                        config={**config, 'managed_key_directory': str(missing)},
                        cache_path=str(local))
                assert not missing.exists(), 'Connecting must never silently generate a new identity'
                print('PASS: missing managed identity fails without generating a directory or key')
                request(library, 'sync', expected_error='authentication_failed', config=config,
                        cache_path=str(local))
                assert not remote.exists(), 'Unauthorized key must not create remote data'
                authorized.write_text(identity['public_key'].rstrip() + '\n')
                assert request(library, 'sync', config=config, cache_path=str(local))['state'] == 'uploaded'
                assert local.read_bytes() == remote.read_bytes()
                assert request(library, 'sync', config=config, cache_path=str(local))['state'] == 'unchanged'
                assert request(library, 'sftp_key_ensure', directory=str(managed)) == identity
                print('PASS: unauthorized generated key rejected; registering its public key '
                      'enables real OpenSSH SFTP upload and unchanged/reused identity')

                log.flush()
                accepted_before = (directory / 'sshd.log').read_text().count('Accepted publickey')
                config['host_key_sha256'] = 'SHA256:' + 'A' * 43
                request(library, 'sftp_download', expected_error='host_key_changed',
                        config=config, cache_path=str(directory / 'wrong-pin.kdbx'))
                time.sleep(.05)
                log.flush()
                assert (directory / 'sshd.log').read_text().count('Accepted publickey') == accepted_before
                config['host_key_sha256'] = host_pin
                print('PASS: wrong host pin fails before public-key authentication')

                previous = remote.read_bytes()
                old_backups = []
                for index in range(1, 13):
                    backup = directory / f'{remote.name}.rwpass-backup-{uuid.UUID(int=index)}.kdbx'
                    backup.write_bytes(previous)
                    os.utime(backup, (index, index))
                    old_backups.append(backup)

                request(library, 'upsert_entry', entry=dict(title='Managed-key account',
                        username='test-only', password='disposable-entry-secret', url='https://example.test'))
                request(library, 'save')
                uploaded = request(library, 'sync', config=config, cache_path=str(local))
                assert uploaded['state'] == 'uploaded' and not uploaded.get('backup_warning')
                backups = list(directory.glob(f'{remote.name}.rwpass-backup-*.kdbx'))
                assert len(backups) == 10
                assert all(not p.exists() for p in old_backups[:3])
                assert all(p.exists() for p in old_backups[3:])
                assert any(p.read_bytes() == previous for p in backups)
                assert remote.read_bytes() == local.read_bytes()
                for limit, expected in [(2, 2), (0, 3)]:
                    previous = remote.read_bytes()
                    config['backup_count'] = limit
                    request(library, 'upsert_entry', entry=dict(title=f'Rotation {limit}', password='test-only'))
                    uploaded = request(library, 'sync', config=config, cache_path=str(local))
                    assert uploaded['state'] == 'uploaded' and not uploaded.get('backup_warning')
                    backups = list(directory.glob(f'{remote.name}.rwpass-backup-*.kdbx'))
                    assert len(backups) == expected
                    assert any(p.read_bytes() == previous for p in backups)
                    unchanged = request(library, 'sync', config=config, cache_path=str(local))
                    assert unchanged['state'] == 'unchanged'
                    assert set(backups) == set(directory.glob(f'{remote.name}.rwpass-backup-*.kdbx'))
                print('PASS: verified OpenSSH upload keeps default ten backups, custom two, zero unlimited; unchanged checks do not rotate')
                request(library, 'lock')
                imported = directory / 'downloaded.kdbx'
                assert request(library, 'sftp_download', config=config,
                               cache_path=str(imported))['state'] == 'downloaded'
                assert imported.read_bytes() == remote.read_bytes()
                opened = request(library, 'open', path=str(imported), password='disposable-managed-sftp')
                assert any(entry['title'] == 'Managed-key account' for entry in opened['entries'])
                assert b'disposable-entry-secret' not in remote.read_bytes()
                request(library, 'lock')
                print('PASS: managed-key encrypted edit/upload and fresh locked download/open')

                authorized.write_text(identity['public_key'].rstrip() + '\n' +
                                      (directory / 'external-client.pub').read_text() +
                                      (directory / 'external-encrypted.pub').read_text())
                external = {key: value for key, value in config.items()
                            if key not in ('auth_method', 'managed_key_directory')}
                external['private_key_path'] = str(directory / 'external-client')
                external_copy = directory / 'external-legacy.kdbx'
                assert request(library, 'sftp_download', config=external,
                               cache_path=str(external_copy))['state'] == 'downloaded'
                external['auth_method'] = 'private_key'
                assert request(library, 'sftp_download', config=external,
                               cache_path=str(directory / 'external-explicit.kdbx'))['state'] == 'downloaded'
                assert private.stat().st_ino == before.st_ino
                print('PASS: legacy and explicit external-private-key authentication remain compatible')
                encrypted = {**external,
                             'private_key_path': str(directory / 'external-encrypted'),
                             'private_key_passphrase': 'disposable-test-passphrase'}
                assert request(library, 'sftp_download', config=encrypted,
                               cache_path=str(directory / 'external-encrypted.kdbx'))['state'] == 'downloaded'
                encrypted['private_key_passphrase'] = 'incorrect-disposable-passphrase'
                request(library, 'sftp_download', expected_error='key_failed', config=encrypted,
                        cache_path=str(directory / 'external-wrong-passphrase.kdbx'))
                print('PASS: encrypted external private-key correct passphrase authenticates; '
                      'wrong passphrase fails closed')
            finally:
                server.terminate()
                server.wait(timeout=5)
    print('PASS: disposable OpenSSH server stopped; all generated credentials, vaults and configuration removed')


if __name__ == '__main__':
    main()
