#!/usr/bin/env python3
"""Drive the real enrolled-emulator prompts and separate receiving app.

Use only a disposable AVD. Enroll fingerprint 1 first; start Flutter's
android_biometric_autofill_test.dart concurrently and pass its log file here.
No production authentication shortcuts or private credential access.
"""
import argparse
import pathlib
import re
import subprocess
import time
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser()
parser.add_argument('--serial', required=True)
parser.add_argument('--log', type=pathlib.Path, required=True)
parser.add_argument('--adb', default='adb')
args = parser.parse_args()
if not args.serial.startswith('emulator-'):
    parser.error('Use only a disposable Android emulator')

def adb(*command):
    return subprocess.check_output([args.adb, '-s', args.serial, *command], text=True)

def wait_phase(phase):
    deadline = time.monotonic() + 240
    while time.monotonic() < deadline:
        if args.log.exists() and f'RW_QA_PHASE {phase}' in args.log.read_text():
            print(f'Observed {phase}', flush=True)
            return
        time.sleep(.5)
    raise AssertionError(f'Timed out waiting for {phase}')

def nodes():
    adb('shell', 'uiautomator', 'dump', '/sdcard/rw-qa-driver.xml')
    try:
        return list(ET.fromstring(adb('exec-out', 'cat', '/sdcard/rw-qa-driver.xml')).iter('node'))
    except ET.ParseError:
        return []

def find(text, timeout=30):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        for node in nodes():
            if text.lower() in node.get('text', '').lower() or text.lower() in node.get('content-desc', '').lower():
                return node
        time.sleep(.4)
    raise AssertionError(f'UI text missing: {text}')

def tap(node):
    x1,y1,x2,y2 = map(int, re.findall(r'\d+', node.get('bounds')))
    adb('shell', 'input', 'tap', str((x1+x2)//2), str((y1+y2)//2))

def fingerprint():
    time.sleep(1)  # Let a prior system prompt finish dismissing.
    find('Touch the fingerprint sensor')
    adb('emu', 'finger', 'remove')
    adb('emu', 'finger', 'touch', '1')

verify_button = None

def launch_receiver():
    global verify_button
    adb('shell', 'am', 'force-stop', 'wang.ruiz.rwpass.fixture')
    adb('shell', 'am', 'start', '-W', '-n', 'wang.ruiz.rwpass.fixture/.LoginActivity')
    verify_button = find('Verify delivery')
    tap(find('QA username'))
    tap(find('Unlock RW Pass for'))

def marker(stage):
    # Only the test entrypoint watches this marker; not a production API.
    paths = re.findall(r'RW_QA_MARKER (/[^\s]*rw-qa-' + stage + r')', args.log.read_text())
    assert paths and re.fullmatch(r'/data/user/0/wang\.ruiz\.rw_pass/(?:code_)?cache/rw-qa-' + stage, paths[-1]), 'Missing test marker path'
    adb('shell', f"run-as wang.ruiz.rw_pass sh -c 'printf PASS > {paths[-1]}'")
    adb('shell', 'am', 'start', '-W', '-n', 'wang.ruiz.rw_pass/.MainActivity')

for phase in ['STORE', 'READ_1', 'READ_2']:
    wait_phase(phase)
    fingerprint()
wait_phase('CANCEL')
time.sleep(1)
find('Touch the fingerprint sensor')
adb('shell', 'input', 'keyevent', '4')
wait_phase('PUBLISH')
fingerprint()
wait_phase('DELIVERY')
prefs=adb('shell','run-as','wang.ruiz.rw_pass','cat','shared_prefs/rw.encrypted.xml')
assert 'unlock.disposable-enrolled-qa' in prefs and 'autofill' in prefs
for secret in ['rw-qa-user','rw-qa-password-2026','rw-qa-unlock-secret-2026','androidapp://']:
    assert secret not in prefs, 'Plaintext persisted in protected preferences'
print('PASS: preferences contain ciphertext, no disposable plaintext', flush=True)
windows=adb('shell','dumpsys','window','windows')
assert 'FLAG_SECURE' in windows or ' SECURE' in windows, 'Main window missing SECURE flag'
print('PASS: secure main window', flush=True)
# Cancellation must leave the external receiver empty.
launch_receiver()
find('Touch the fingerprint sensor'); adb('shell', 'input', 'keyevent', '4')
time.sleep(1)
tap(verify_button)
find('EMPTY: no credentials received')
print('PASS: cancelled Autofill did not deliver', flush=True)
# A second request must prompt again. After decryption select exact package only.
launch_receiver()
fingerprint()
find('Share with wang.ruiz.rwpass.fixture')
assert not any('MUST NOT APPEAR' in n.get('text','') for n in nodes()), 'Wrong-package entry offered'
tap(find('QA exact app'))
find('Confirm credential sharing')
find('androidapp://wang.ruiz.rwpass.fixture')
tap(find('Fill'))
# Auth returns a FillResponse: Android then offers the authenticated Dataset.
try:
    tap(find('QA exact app', timeout=8))
except AssertionError:
    pass
# The receiver itself compares both exact strings, including masked password.
time.sleep(1)
tap(verify_button)
find('PASS: exact username and password received')
print('PASS: real AutofillService delivered exact credentials after biometric and consent', flush=True)
marker('DELIVERY')
wait_phase('CLEARED')
launch_receiver()
# With snapshot removed the auth activity exits without a dataset or biometric.
time.sleep(1)
tap(verify_button)
find('EMPTY: no credentials received')
print('PASS: cleared encrypted snapshot cannot deliver', flush=True)
marker('CLEARED')
wait_phase('COMPLETE')
print('PASS: enrolled biometric/autofill E2E complete', flush=True)
