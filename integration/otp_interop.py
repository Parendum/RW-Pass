#!/usr/bin/env python3
"""Disposable TOTP interoperability: real Rust ABI, independent HMAC, KeePassXC.

Usage: otp_interop.py [CORE_LIBRARY]
Only public RFC test seeds and temporary encrypted vaults are used. No existing
vault or keyring is accessed. Fixture plaintext/XML exists only in a mode-0700
temporary directory and is removed on completion. Seeds/codes are never logged.
"""
import base64
import ctypes
import hashlib
import hmac
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
LIBRARY = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / 'core/target/release/librw_pass_core.so'
MASTER = 'disposable-otp-interop-master'
STEAM_ALPHABET = '23456789BCDFGHJKMNPQRTVWXY'
SEED = base64.b32encode(b'12345678901234567890').decode().rstrip('=')


def check(condition, message):
    if not condition:
        raise AssertionError(message)


lib = ctypes.CDLL(str(LIBRARY.resolve()))
lib.rw_call.argtypes = [ctypes.c_char_p]
lib.rw_call.restype = ctypes.c_void_p
lib.rw_free.argtypes = [ctypes.c_void_p]
lib.rw_free.restype = None


def invoke(operation, **arguments):
    pointer = lib.rw_call(json.dumps({'op': operation, **arguments}).encode())
    check(pointer, f'Null ABI response for {operation}')
    try:
        response = json.loads(ctypes.string_at(pointer))
    finally:
        lib.rw_free(pointer)
    check(response.get('ok'), f'Core {operation} failed: {response.get("code")}')
    return response['data']


def xc(*arguments, confirm=False, success=True):
    result = subprocess.run(
        ['keepassxc-cli', *map(str, arguments)], input=(MASTER + '\n') * (2 if confirm else 1),
        text=True, capture_output=True, timeout=30,
    )
    if success:
        check(result.returncode == 0, f'KeePassXC {arguments[0]} failed (status {result.returncode})')
    return result


def reference(config, timestamp):
    seed = config['secret']
    key = base64.b32decode(seed + '=' * (-len(seed) % 8), casefold=True)
    counter = struct.pack('>Q', timestamp // config['period'])
    algorithm = config['algorithm'].lower().replace('-', '')
    digest = hmac.new(key, counter, getattr(hashlib, algorithm)).digest()
    offset = digest[-1] & 15
    number = struct.unpack('>I', digest[offset:offset + 4])[0] & 0x7fffffff
    if config.get('steam'):
        value = ''
        for _ in range(5):
            value += STEAM_ALPHABET[number % len(STEAM_ALPHABET)]
            number //= len(STEAM_ALPHABET)
        return value
    return str(number % (10 ** config['digits'])).zfill(config['digits'])


def compare(path, entry, config, entry_path='OTP fixture'):
    begin = int(time.time())
    result = invoke('otp_code', id=entry)
    cli = xc('show', '-q', '--totp', path, entry_path).stdout.strip().splitlines()[-1].replace(' ', '')
    end = int(time.time())
    boundary = result['valid_until']
    check(boundary % config['period'] == 0, 'Code expiry is not a UTC time-step boundary')
    check(1 <= result['remaining'] <= config['period'], 'Remaining lifetime is outside one time step')
    check(result['code'] == reference(config, boundary - 1), 'Core code differs from independent HMAC calculation')
    possible = {reference(config, timestamp) for timestamp in range(begin, end + 1)}
    check(cli in possible, 'KeePassXC current code differs from independent HMAC calculation')
    check(result['code'] in possible, 'Core code is outside the observed wall-clock interval')
    check('config' not in result and 'secret' not in result, 'Code response exposed configuration')


def current_strings(xml):
    entry = xml.find('Root/Group/Entry')
    check(entry is not None, 'Fixture entry not found in independent XML export')
    return entry, {item.findtext('Key'): item.findtext('Value') for item in entry.findall('String')}


print('Core SHA-256:', hashlib.sha256(LIBRARY.read_bytes()).hexdigest(), flush=True)
with tempfile.TemporaryDirectory(prefix='rw-pass-otp-interop-') as temporary:
    folder = Path(temporary)
    path = folder / 'otp.kdbx'
    vault = invoke('create', path=str(path), password=MASTER, name='OTP interoperability')
    group = next(group['id'] for group in vault['groups'] if group['parent_id'] is None)
    vault = invoke('upsert_entry', entry={'group_id': group, 'title': 'OTP fixture', 'username': 'test-only@example.test'})
    entry = next(entry['id'] for entry in vault['entries'] if entry['title'] == 'OTP fixture')
    invoke('save')
    check(invoke('otp_get', id=entry) is None, 'Unset OTP should return no configuration')
    configs = [
        {'secret': SEED, 'digits': 6, 'period': 30, 'algorithm': 'SHA1', 'steam': False},
        {'secret': base64.b32encode(b'12345678901234567890123456789012').decode().rstrip('='), 'digits': 8, 'period': 30, 'algorithm': 'SHA256', 'steam': False},
        {'secret': base64.b32encode(b'1234567890123456789012345678901234567890123456789012345678901234').decode().rstrip('='), 'digits': 8, 'period': 60, 'algorithm': 'SHA512', 'steam': False},
        {'secret': SEED, 'digits': 5, 'period': 30, 'algorithm': 'SHA1', 'steam': True},
    ]
    for config in configs:
        invoke('otp_set', id=entry, config=config)
        vault = invoke('save')
        normalized = invoke('otp_get', id=entry)
        check(normalized == config, 'Normalized explicit configuration changed unexpectedly')
        text = json.dumps(vault)
        check(config['secret'] not in text and 'otpauth://' not in text, 'Regular snapshot exposed OTP seed or URI')
        check(config['secret'].encode() not in path.read_bytes(), 'Seed found in encrypted vault bytes')
        check(path.stat().st_mode & 0o077 == 0, 'Vault permissions are not private')
        compare(path, entry, config)
        summary = xc('show', '-q', '--all', path, 'OTP fixture').stdout
        check('otp: PROTECTED' in summary, 'Canonical OTP is not protected according to independent KeePassXC reader')
        invoke('lock')
        reopened = invoke('open', path=str(path), password=MASTER)
        check(next(item for item in reopened['entries'] if item['id'] == entry)['otp']['valid'], 'Reopened OTP status is invalid')
        compare(path, entry, config)
        print(f'PASS: {config["algorithm"]} {"Steam" if config["steam"] else str(config["digits"]) + "-digit"} survives save/reopen and matches independent HMAC + KeePassXC')

    # A numeric token whose entry title is Steam must remain numeric in both
    # clients, which otherwise recognize a magic Steam issuer/label.
    invoke('upsert_entry', entry={'id': entry, 'title': 'Steam'})
    invoke('otp_set', id=entry, config=configs[0])
    invoke('save')
    compare(path, entry, configs[0], entry_path='Steam')
    invoke('lock')
    invoke('open', path=str(path), password=MASTER)
    compare(path, entry, configs[0], entry_path='Steam')
    invoke('upsert_entry', entry={'id': entry, 'title': 'OTP fixture'})
    invoke('otp_set', id=entry, config=configs[-1])
    invoke('save')
    print('PASS: Steam-named standard entry remains numeric in Rust and KeePassXC after save/reopen')

    # Ordinary entry edits retain the protected custom OTP field.
    invoke('upsert_entry', entry={'id': entry, 'notes': 'Unrelated edit'})
    invoke('save')
    compare(path, entry, configs[-1])
    invoke('otp_remove', id=entry)
    removed = invoke('save')
    check(not next(item for item in removed['entries'] if item['id'] == entry)['otp']['configured'], 'Removed OTP remains configured')
    check(invoke('otp_get', id=entry) is None, 'Removed OTP still returns configuration')
    check(xc('show', '-q', '--totp', path, 'OTP fixture', success=False).returncode != 0, 'KeePassXC still generates removed OTP')
    print('PASS: unrelated entry edit preserves OTP; explicit remove is persistent and recognized independently')

    # Import a legacy fixture with a distinct HOTP configuration. Migrating or
    # removing TOTP must never erase unrelated counter-based HOTP metadata.
    xml = ET.fromstring(xc('export', '-q', path).stdout)
    xml_entry, _ = current_strings(xml)
    for name, value in [('TOTP Seed', SEED), ('TOTP Settings', '30;6'), ('HmacOtp-Secret-Base32', SEED), ('HmacOtp-Counter', '7')]:
        item = ET.SubElement(xml_entry, 'String')
        ET.SubElement(item, 'Key').text = name
        ET.SubElement(item, 'Value', {'ProtectInMemory': 'True'}).text = value
    fixture_path, imported = folder / 'legacy.xml', folder / 'legacy.kdbx'
    with os.fdopen(os.open(fixture_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'w') as fixture_file:
        fixture_file.write(ET.tostring(xml, encoding='unicode'))
    xc('import', '-q', '-p', fixture_path, imported, confirm=True)
    fixture_path.unlink()
    invoke('lock')
    imported_vault = invoke('open', path=str(imported), password=MASTER)
    imported_entry = next(item['id'] for item in imported_vault['entries'] if item['title'] == 'OTP fixture')
    legacy = invoke('otp_get', id=imported_entry)
    check(legacy == configs[0], 'Imported legacy TOTP differs from expected configuration')
    compare(imported, imported_entry, legacy)
    invoke('otp_set', id=imported_entry, config=configs[0])
    invoke('save')
    _, values = current_strings(ET.fromstring(xc('export', '-q', imported).stdout))
    check('otp' in values and 'TOTP Seed' not in values and 'TOTP Settings' not in values, 'Canonical migration left stale legacy seed fields')
    check(values.get('HmacOtp-Secret-Base32') == SEED and values.get('HmacOtp-Counter') == '7', 'TOTP migration changed independent HOTP metadata')
    invoke('otp_remove', id=imported_entry)
    invoke('save')
    _, values = current_strings(ET.fromstring(xc('export', '-q', imported).stdout))
    check('otp' not in values and 'TOTP Seed' not in values, 'TOTP removal left a current seed field')
    check(values.get('HmacOtp-Secret-Base32') == SEED and values.get('HmacOtp-Counter') == '7', 'TOTP removal erased independent HOTP metadata')
    invoke('lock')
    print('PASS: KeePassXC legacy import, protected canonical migration and remove preserve separate HOTP metadata')
print('PASS: disposable OTP interoperability complete; temporary vaults and plaintext fixtures removed')
