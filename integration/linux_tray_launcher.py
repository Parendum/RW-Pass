#!/usr/bin/env python3
"""Real release launcher/Flutter-view tray regression, no personal session/vault.

Run after `flutter build linux --release` in app/:
  python3 integration/linux_tray_launcher.py --bundle path/to/release/bundle
Requires system PyGObject (Gio/GLib), Xvnc, xauth, twm, xdotool and libX11.
Copies the exact launch-linux.sh beside a disposable installation of the bundle,
then uses an authenticated private X server and private session D-Bus. No Flutter
engine, native channel, window close handler, or application exit is mocked.
"""
from __future__ import annotations
import argparse
import ctypes as C
import hashlib
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
WATCHER = 'org.kde.StatusNotifierWatcher'


def inside(state: Path, layout: str) -> None:
    if not state.name.startswith('rw-pass-tray-launcher-') or Path.home() != state:
        raise RuntimeError('Refusing non-disposable HOME')
    import gi
    gi.require_version('Gio', '2.0')
    from gi.repository import Gio, GLib
    context = GLib.MainContext.default()

    def pump():
        for _ in range(100):
            if not context.iteration(False): break

    def wait(condition, message, process=None, timeout=10):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            pump()
            if process is not None and process.poll() is not None:
                raise AssertionError(f'{message}: application exited with {process.returncode}')
            value = condition()
            if value: return value
            time.sleep(.02)
        raise AssertionError(message)

    def settle(seconds=.4):
        deadline = time.monotonic() + seconds
        while time.monotonic() < deadline:
            pump(); time.sleep(.01)

    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    latest = {'sender': None, 'path': None}
    launcher = state/'installation/launch-linux.sh' if layout == 'packaged' else state/'repo/scripts/launch-linux.sh'
    print('Launcher layout: '+layout, flush=True)
    info = Gio.DBusNodeInfo.new_for_xml("""<node><interface name='org.kde.StatusNotifierWatcher'>
    <method name='RegisterStatusNotifierItem'><arg type='s' direction='in'/></method>
    <property name='IsStatusNotifierHostRegistered' type='b' access='read'/>
    </interface></node>""")

    def registered(connection, sender, path, interface, method, args, invocation):
        assert method == 'RegisterStatusNotifierItem'
        latest.update(sender=sender, path=args.unpack()[0])
        invocation.return_value(GLib.Variant('()', ()))

    def prop(*args):
        assert args[4] == 'IsStatusNotifierHostRegistered'
        return GLib.Variant('b', True)

    object_id = bus.register_object('/StatusNotifierWatcher', info.interfaces[0], registered, prop, None)

    def own_name(method):
        bus.call_sync('org.freedesktop.DBus', '/org/freedesktop/DBus', 'org.freedesktop.DBus', method,
                      GLib.Variant('(su)', (WATCHER, 0)) if method == 'RequestName' else GLib.Variant('(s)', (WATCHER,)),
                      None, Gio.DBusCallFlags.NONE, 2000, None)
    own_name('RequestName')

    # Direct X11 client messages target only the PID launched in this fixture.
    x = C.CDLL('libX11.so.6')
    x.XOpenDisplay.argtypes = [C.c_char_p]; x.XOpenDisplay.restype = C.c_void_p
    display = x.XOpenDisplay(None)
    if not display: raise RuntimeError('Cannot open disposable X display')
    x.XInternAtom.argtypes = [C.c_void_p, C.c_char_p, C.c_int]; x.XInternAtom.restype = C.c_ulong
    x.XFlush.argtypes = [C.c_void_p]
    x.XCloseDisplay.argtypes = [C.c_void_p]

    class Data(C.Union):
        _fields_ = [('b', C.c_char*20), ('s', C.c_short*10), ('l', C.c_long*5)]
    class Message(C.Structure):
        _fields_ = [('type', C.c_int), ('serial', C.c_ulong), ('send_event', C.c_int), ('display', C.c_void_p),
                    ('window', C.c_ulong), ('message_type', C.c_ulong), ('format', C.c_int), ('data', Data)]
    class Event(C.Union):
        _fields_ = [('message', Message), ('pad', C.c_long*24)]
    class Attributes(C.Structure):
        _fields_ = [('x', C.c_int), ('y', C.c_int), ('width', C.c_int), ('height', C.c_int), ('border_width', C.c_int),
                    ('depth', C.c_int), ('visual', C.c_void_p), ('root', C.c_ulong), ('window_class', C.c_int),
                    ('bit_gravity', C.c_int), ('win_gravity', C.c_int), ('backing_store', C.c_int),
                    ('backing_planes', C.c_ulong), ('backing_pixel', C.c_ulong), ('save_under', C.c_int),
                    ('colormap', C.c_ulong), ('map_installed', C.c_int), ('map_state', C.c_int),
                    ('all_event_masks', C.c_long), ('your_event_mask', C.c_long), ('do_not_propagate_mask', C.c_long),
                    ('override_redirect', C.c_int), ('screen', C.c_void_p)]
    x.XSendEvent.argtypes = [C.c_void_p, C.c_ulong, C.c_int, C.c_long, C.POINTER(Event)]
    x.XGetWindowAttributes.argtypes = [C.c_void_p, C.c_ulong, C.POINTER(Attributes)]

    def mapped(window):
        attr = Attributes()
        return bool(x.XGetWindowAttributes(display, window, C.byref(attr))) and attr.map_state == 2

    def close(window):
        event = Event()
        event.message.type = 33
        event.message.send_event = 1
        event.message.display = display
        event.message.window = window
        event.message.message_type = x.XInternAtom(display, b'WM_PROTOCOLS', 0)
        event.message.format = 32
        event.message.data.l[0] = x.XInternAtom(display, b'WM_DELETE_WINDOW', 0)
        assert x.XSendEvent(display, window, 0, 0, C.byref(event))
        x.XFlush(display)

    def window_for(process):
        result = subprocess.run(['xdotool', 'search', '--pid', str(process.pid), '--name', '^RW Pass$'],
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        if result.returncode == 0:
            for value in result.stdout.splitlines():
                window = int(value)
                attr = Attributes()
                if x.XGetWindowAttributes(display, window, C.byref(attr)) and attr.width >= 400 and attr.height >= 200:
                    return window
        return None

    def call(interface, path, method, args):
        return bus.call_sync(latest['sender'], path, interface, method, args, None, Gio.DBusCallFlags.NONE, 3000, None)

    owned = []

    def launch(enabled):
        for app_id in ('wang.ruiz.rw_pass', 'rw_pass'):
            directory = state/'data'/app_id
            directory.mkdir(parents=True, exist_ok=True)
            (directory/'shared_preferences.json').write_text(json.dumps({'flutter.closeToTray': enabled, 'flutter.browserEnabled': False}))
        latest.update(sender=None, path=None)
        log = (state/f'app-{layout}-{enabled}.log').open('w')
        process = subprocess.Popen([str(launcher)], stdout=log, stderr=log)
        owned.append(process)
        window = wait(lambda: window_for(process), 'No real RW Pass window appeared', process)
        wait(lambda: mapped(window), 'Real window did not map', process)
        wait(lambda: latest['sender'], 'Native tray item did not register', process)
        settle(2)  # Allow real Dart initialization to apply persisted preferences.
        assert process.poll() is None
        return process, window, log

    def stop(process):
        if process.poll() is None:
            process.terminate()
            try: process.wait(timeout=3)
            except subprocess.TimeoutExpired: process.kill(); process.wait()

    process = None
    log = None
    try:
        process, window, log = launch(True)
        close(window)
        wait(lambda: not mapped(window), 'Close did not hide the released Flutter window', process)
        settle(.5)
        assert process.poll() is None, 'Released app exited after close despite usable tray'
        print('PASS actual launcher: WM_DELETE_WINDOW hides and process/Flutter engine survive', flush=True)
        call('org.kde.StatusNotifierItem', latest['path'], 'Activate', GLib.Variant('(ii)', (0, 0)))
        wait(lambda: mapped(window), 'Tray Activate did not restore released app', process)
        print('PASS actual launcher: tray Activate restores mapped window', flush=True)
        call('com.canonical.dbusmenu', '/RWPassMenu', 'Event', GLib.Variant('(isvu)', (3, 'clicked', GLib.Variant('i', 0), 0)))
        wait(lambda: process.poll() is not None, 'Tray Quit did not exit real Flutter app')
        assert process.returncode == 0
        print('PASS actual launcher: tray Quit reaches Dart graceful quit and exits', flush=True)
        log.close(); log = None; process = None
        process, window, log = launch(False)
        close(window)
        wait(lambda: process.poll() is not None, 'Persisted disabled close-to-tray did not exit')
        assert process.returncode == 0
        print('PASS actual launcher: persisted closeToTray=false closes/exits through real app', flush=True)
    finally:
        for process in owned: stop(process)
        if log is not None: log.close()
        own_name('ReleaseName')
        bus.unregister_object(object_id)
        x.XCloseDisplay(display)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle', type=Path, default=ROOT/'app/build/linux/x64/release/bundle')
    parser.add_argument('--inside', type=Path, help=argparse.SUPPRESS)
    parser.add_argument('--layout', choices=['repo', 'packaged', 'both'], default='both', help='Exercise source scripts-folder fallback, packaged sibling, or both (default).')
    args = parser.parse_args()
    if args.inside:
        inside(args.inside, args.layout)
        return
    bundle = args.bundle.resolve()
    if not (bundle/'rw_pass').is_file(): parser.error('Missing released bundle/rw_pass')
    print('Bundle SHA256 '+hashlib.sha256((bundle/'rw_pass').read_bytes()).hexdigest(), flush=True)
    with tempfile.TemporaryDirectory(prefix='rw-pass-tray-launcher-') as directory:
        state = Path(directory)
        installation = state/'installation'
        shutil.copytree(bundle, installation)
        shutil.copy2(ROOT/'scripts/launch-linux.sh', installation/'launch-linux.sh')
        repo_script = state/'repo/scripts/launch-linux.sh'
        repo_script.parent.mkdir(parents=True)
        shutil.copy2(ROOT/'scripts/launch-linux.sh', repo_script)
        repo_bundle = state/'repo/app/build/linux/x64/release/bundle'
        repo_bundle.parent.mkdir(parents=True)
        repo_bundle.symlink_to(installation, target_is_directory=True)
        display = next(n for n in range(94, 120) if not Path(f'/tmp/.X11-unix/X{n}').exists() and not Path(f'/tmp/.X{n}-lock').exists())
        auth = state/'Xauthority'; auth.touch(mode=0o600)
        subprocess.run(['xauth', '-f', str(auth), 'add', f':{display}', '.', secrets.token_hex(16)], check=True)
        runtime = state/'runtime'; runtime.mkdir(mode=0o700)
        env = {**os.environ, 'DISPLAY': f':{display}', 'XAUTHORITY': str(auth), 'GDK_BACKEND': 'x11', 'RW_PASS_GDK_BACKEND': 'x11',
               'GTK_USE_PORTAL': '0', 'GIO_USE_VFS': 'local', 'GSETTINGS_BACKEND': 'memory', 'NO_AT_BRIDGE': '1',
               'XDG_CURRENT_DESKTOP': 'RWPassQA', 'XDG_SESSION_TYPE': 'x11', 'HOME': str(state),
               'XDG_DATA_HOME': str(state/'data'), 'XDG_CONFIG_HOME': str(state/'config'),
               'XDG_CACHE_HOME': str(state/'cache'), 'XDG_RUNTIME_DIR': str(runtime)}
        env.pop('WAYLAND_DISPLAY', None)
        with (state/'display.log').open('w') as log:
            xvnc = subprocess.Popen(['Xvnc', f':{display}', '-auth', str(auth), '-geometry', '1280x800', '-depth', '24', '-nolisten', 'tcp',
                '-localhost', '-rfbport', '-1', '-rfbunixpath', str(state/'vnc.sock'), '-rfbunixmode', '0600'], stdout=log, stderr=log)
            wm = None
            try:
                for _ in range(100):
                    if Path(f'/tmp/.X11-unix/X{display}').exists(): break
                    if xvnc.poll() is not None: raise RuntimeError((state/'display.log').read_text())
                    time.sleep(.05)
                (state/'twmrc').write_text('RandomPlacement\n')
                wm = subprocess.Popen(['twm', '-f', str(state/'twmrc')], env=env, stdout=log, stderr=log)
                time.sleep(.25)
                for layout in (('repo', 'packaged') if args.layout == 'both' else (args.layout,)):
                    result = subprocess.run(['dbus-run-session', '--', sys.executable, str(Path(__file__).resolve()), '--inside', str(state), '--layout', layout], env=env)
                    if result.returncode:
                        for app_log in state.glob('app-*.log'):
                            print(app_log.name+':\n'+app_log.read_text(errors='replace')[-4000:], file=sys.stderr)
                        raise SystemExit(result.returncode)
            finally:
                for process in (wm, xvnc):
                    if process:
                        process.terminate()
                        try: process.wait(timeout=3)
                        except subprocess.TimeoutExpired: process.kill(); process.wait()


if __name__ == '__main__': main()
