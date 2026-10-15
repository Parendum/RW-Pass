#!/usr/bin/env python3
"""Run installed Chrome for Testing -> native host -> real Flutter/Rust on macOS.

Usage from the repository root:
  python3 integration/browser_macos_installed.py

Prerequisites: macOS with an unlocked Aqua desktop session, Python 3.9+,
Swift/Xcode, CocoaPods, Flutter and Rust available on PATH. The source should
be in an isolated checkout to avoid concurrent Flutter build cache changes.

The wrapper downloads official stable Chrome for Testing into a temporary
folder, or uses the executable supplied by RW_PASS_E2E_CHROME. It creates a
short disposable /tmp HOME/profile, temporary Python environment and Swift
activation helper. A fresh product-specific Chrome for Testing native-host
registration is removed afterward; an existing registration is never changed.
Chrome's own keychain use is disabled to avoid modifying the user's keychain;
RW Pass still uses its real Rust vault and real native-messaging transport.

The same browser_flow_test.dart checks approval, denial and a locked vault.
CDP invokes the genuine extension action (grants activeTab), clicks its real
Fill button, and destroys the popup before app approval. NSRunningApplication
activates the actual Flutter window without Accessibility automation. This
validates Mac transport; the Linux test additionally uses real pointer/key
input to exercise normal popup dismissal. No credentials or approval are stubbed.
"""

import argparse
import base64
import json
import os
import pathlib
import platform
import pwd
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from browser_installed import CDP, wait_for

ROOT = pathlib.Path(__file__).resolve().parents[1]
CHROME = pathlib.Path(os.environ.get("RW_PASS_E2E_CHROME", "."))
ACTIVATE = pathlib.Path(os.environ.get("RW_PASS_E2E_ACTIVATE", "."))


def registration_path():
    actual_home = pathlib.Path(
        os.environ.get("RW_PASS_E2E_REAL_HOME", pwd.getpwuid(os.getuid()).pw_dir)
    )
    return (
        actual_home
        / "Library/Application Support/Google/Chrome for Testing/NativeMessagingHosts/wang.ruiz.rw_pass.json"
    )


def emit(**event):
    print(json.dumps(event), flush=True)
    print("MAC E2E " + json.dumps(event), file=sys.stderr, flush=True)


def activate(pid):
    output = subprocess.check_output([str(ACTIVATE), str(pid)], text=True).strip()
    if output != "true":
        raise RuntimeError("NSRunningApplication activation failed: " + output)


def driver():
    home = pathlib.Path(os.environ["HOME"])
    if not home.name.startswith("rw-pass-browser-e2e-"):
        raise RuntimeError("Non-disposable HOME")
    profile = home / "profile"
    logfile = (home / "chrome.log").open("w")
    browserproc = subprocess.Popen(
        [
            str(CHROME),
            "--no-first-run",
            "--no-default-browser-check",
            "--disable-background-networking",
            "--disable-sync",
            "--use-mock-keychain",
            "--disable-gpu",
            "--enable-unsafe-extension-debugging",
            "--remote-debugging-port=0",
            "--remote-allow-origins=*",
            "--window-size=1280,900",
            f"--user-data-dir={profile}",
            "about:blank",
        ],
        stdout=logfile,
        stderr=logfile,
    )
    conns = []
    server = None
    registration = None
    registration_owned = False
    created = []
    try:
        portfile = profile / "DevToolsActivePort"
        wait_for(portfile.exists)
        base = "http://127.0.0.1:" + portfile.read_text().splitlines()[0]
        targets = lambda: json.load(
            urllib.request.urlopen(base + "/json/list", timeout=5)
        )
        browser = CDP(
            json.load(urllib.request.urlopen(base + "/json/version"))[
                "webSocketDebuggerUrl"
            ]
        )
        conns.append(browser)
        extension = browser.call(
            "Extensions.loadUnpacked", path=str(ROOT / "browser/extension")
        )["id"]
        native = home / ".rw-pass/bin/rw-pass-browser-host"
        native.parent.mkdir(parents=True, mode=0o700)
        shutil.copy2(ROOT / "browser/host/target/release/rw-pass-browser-host", native)
        native.chmod(0o700)
        registration = registration_path()
        if registration.exists():
            raise RuntimeError(
                "Refusing to overwrite an existing native host registration"
            )
        cursor = registration.parent
        while not cursor.exists():
            created.append(cursor)
            cursor = cursor.parent
        registration.parent.mkdir(parents=True)
        manifest = dict(
            name="wang.ruiz.rw_pass",
            description="RW Pass disposable Mac E2E",
            path=str(native),
            type="stdio",
            allowed_origins=[f"chrome-extension://{extension}/"],
        )
        with registration.open("x") as output:
            registration_owned = True
            json.dump(manifest, output)
        registration.chmod(0o600)
        for directory in [
            home
            / "Library/Application Support/Google/Chrome for Testing/NativeMessagingHosts",
            profile / "NativeMessagingHosts",
        ]:
            directory.mkdir(parents=True, exist_ok=True)
            (directory / registration.name).write_text(json.dumps(manifest))

        class Handler(BaseHTTPRequestHandler):

            def log_message(self, *args):
                pass

            def do_GET(self):
                body = b'<!doctype html><title>RW Pass disposable Mac login</title><h1>Disposable Mac login form</h1><form><input id="username" autocomplete="username"><input id="password" type="password"><button>Sign in</button></form><script>window.submitted=false;document.querySelector(\'form\').addEventListener(\'submit\',e=>{e.preventDefault();window.submitted=true})</script>'
                self.send_response(200)
                self.send_header("Content-Type", "text/html")
                self.end_headers()
                self.wfile.write(body)

        server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        origin = f"http://127.0.0.1:{server.server_port}"
        target = browser.call("Target.createTarget", url=origin + "/login")["targetId"]
        info = wait_for(lambda: next((t for t in targets() if t["id"] == target), None))
        page = CDP(info["webSocketDebuggerUrl"])
        conns.append(page)
        wait_for(
            lambda: page.value(
                'document.readyState === "complete" && location.origin === '
                + json.dumps(origin)
            )
        )
        # Mac engines may pause vsync while Chrome is foreground.
        # Restore the real app before the first Flutter pump.
        activate(os.getppid())
        emit(
            event="ready",
            origin=origin,
            extension_id=extension,
            chromium=subprocess.check_output(
                [str(CHROME), "--version"], text=True
            ).strip(),
        )
        for line in sys.stdin:
            mode = json.loads(line)["command"]
            if mode == "quit":
                break
            if mode not in ("approve", "deny", "locked"):
                raise RuntimeError("Invalid mode")
            page.call("Page.bringToFront")
            activate(browserproc.pid)
            page.value('document.querySelector("form").reset();window.submitted=false')
            tabs = browser.call(
                "Target.getTargets", filter=[{"type": "tab", "exclude": False}]
            )["targetInfos"]
            action = next((t["targetId"] for t in tabs if t["url"].startswith(origin)))
            browser.call("Extensions.triggerAction", id=extension, targetId=action)
            info = wait_for(
                lambda: next(
                    (
                        t
                        for t in targets()
                        if t["url"] == f"chrome-extension://{extension}/popup.html"
                    ),
                    None,
                )
            )
            popup = CDP(info["webSocketDebuggerUrl"])
            conns.append(popup)
            wait_for(
                lambda: popup.value(
                    'document.querySelector("#fill") && !document.querySelector("#fill").disabled'
                )
            )
            bounds = popup.value(
                '(()=>{const r=document.querySelector("#fill").getBoundingClientRect();return {x:r.x+r.width/2,y:r.y+r.height/2}})()'
            )
            popup.call(
                "Input.dispatchMouseEvent",
                type="mousePressed",
                button="left",
                clickCount=1,
                **bounds,
            )
            popup.call(
                "Input.dispatchMouseEvent",
                type="mouseReleased",
                button="left",
                clickCount=1,
                **bounds,
            )
            wait_for(
                lambda: popup.value(
                    'document.querySelector("#status").textContent !== "Unlock your vault, then approve the request in RW Pass."'
                )
            )
            # Destroy the actual popup; the background native port must survive.
            browser.call("Target.closeTarget", targetId=info["id"])
            popup.close()
            conns.remove(popup)
            wait_for(lambda: not any((t["id"] == info["id"] for t in targets())))
            activate(os.getppid())
            emit(
                event="requested",
                mode=mode,
                origin=origin,
                popup_closed=True,
                app_focused=True,
            )
            if mode != "locked":
                assert json.loads(sys.stdin.readline())["command"] == "responded"
            if mode == "approve":
                wait_for(
                    lambda: page.value(
                        'document.querySelector("#password").value !== ""'
                    ),
                    timeout=65,
                )
            page.call("Page.bringToFront")
            activate(browserproc.pid)
            browser.call("Extensions.triggerAction", id=extension, targetId=action)
            info = wait_for(
                lambda: next(
                    (
                        t
                        for t in targets()
                        if t["url"] == f"chrome-extension://{extension}/popup.html"
                    ),
                    None,
                )
            )
            popup = CDP(info["webSocketDebuggerUrl"])
            conns.append(popup)
            status = wait_for(
                lambda: (
                    lambda s: (
                        s
                        if s
                        and "Approve this login" not in s
                        and ("Unlock your vault, then" not in s)
                        else None
                    )
                )(popup.value('document.querySelector("#status").textContent')),
                timeout=65,
            )
            state = page.value(
                '({username:document.querySelector("#username").value,password:document.querySelector("#password").value,submitted:window.submitted})'
            )
            if mode == "approve":
                assert state == dict(
                    username="e2e-user@example.test",
                    password="disposable-E2E-secret-43!",
                    submitted=False,
                )
                assert status == "Login filled. Review it and sign in.", status
                screenshots = ROOT / "artifacts/screenshots"
                screenshots.mkdir(parents=True, exist_ok=True)
                (screenshots / "browser-installed-macos-filled.png").write_bytes(
                    base64.b64decode(
                        page.call("Page.captureScreenshot", format="png")["data"]
                    )
                )
            else:
                assert state == dict(username="", password="", submitted=False)
                assert (
                    "declined" in status.lower()
                    if mode == "deny"
                    else "unlock" in status.lower()
                ), status
            # The next Flutter phase also needs the real app active.
            activate(os.getppid())
            emit(
                event="result",
                mode=mode,
                passed=True,
                status=status,
                submitted=state["submitted"],
            )
            browser.call("Target.closeTarget", targetId=info["id"])
            popup.close()
            conns.remove(popup)
    except Exception as error:
        emit(event="error", message=str(error))
        raise
    finally:
        for c in conns:
            try:
                c.close()
            except Exception:
                pass
        if server:
            server.shutdown()
        browserproc.terminate()
        try:
            browserproc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            browserproc.kill()
        if registration_owned:
            registration.unlink(missing_ok=True)
        for directory in created:
            try:
                directory.rmdir()
            except OSError:
                pass
        logfile.close()


def run():
    if sys.platform != "darwin":
        raise RuntimeError("This installed-browser test requires a macOS Aqua session.")
    actual_home = pathlib.Path(pwd.getpwuid(os.getuid()).pw_dir)
    with tempfile.TemporaryDirectory(
        prefix="rw-pass-browser-tools-", dir="/tmp"
    ) as tool_directory, tempfile.TemporaryDirectory(
        prefix="rw-pass-browser-e2e-", dir="/tmp"
    ) as temporary:
        tools = pathlib.Path(tool_directory)
        home = pathlib.Path(temporary)
        (home / ".config").mkdir()
        chrome = os.environ.get("RW_PASS_E2E_CHROME")
        if not chrome:
            metadata = json.load(
                urllib.request.urlopen(
                    "https://googlechromelabs.github.io/chrome-for-testing/last-known-good-versions-with-downloads.json",
                    timeout=30,
                )
            )
            architecture = "mac-arm64" if platform.machine() == "arm64" else "mac-x64"
            download = next(
                (
                    item["url"]
                    for item in metadata["channels"]["Stable"]["downloads"]["chrome"]
                    if item["platform"] == architecture
                )
            )
            archive = tools / "chrome.zip"
            urllib.request.urlretrieve(download, archive)
            subprocess.run(["ditto", "-x", "-k", str(archive), str(tools)], check=True)
            chrome = str(
                tools
                / ("chrome-" + architecture)
                / "Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"
            )
        browser_binary = pathlib.Path(chrome).resolve()
        if not browser_binary.is_file():
            raise RuntimeError(
                "RW_PASS_E2E_CHROME must name the Chrome for Testing executable."
            )
        bundle = browser_binary.parent.parent
        identifier = subprocess.check_output(
            [
                "plutil",
                "-extract",
                "CFBundleIdentifier",
                "raw",
                str(bundle / "Info.plist"),
            ],
            text=True,
        ).strip()
        if identifier != "com.google.chrome.for.testing":
            raise RuntimeError(
                "Only Chrome for Testing is accepted; ordinary browser profiles/registration are not used."
            )
        swift = tools / "activate.swift"
        swift.write_text(
            "import AppKit\nimport Foundation\nlet pid = Int32(CommandLine.arguments[1])!\nif let app = NSRunningApplication(processIdentifier: pid) {\n    let requested = app.activate(options: [])\n    Thread.sleep(forTimeInterval: 0.4)\n    print(requested && app.isActive)\n} else { print(false) }\n"
        )
        activate_binary = tools / "activate"
        subprocess.run(["swiftc", str(swift), "-o", str(activate_binary)], check=True)
        venv = tools / "venv"
        subprocess.run([sys.executable, "-m", "venv", str(venv)], check=True)
        python = str(venv / "bin/python")
        subprocess.run(
            [python, "-m", "pip", "install", "-q", "websocket-client==1.9.0"],
            check=True,
        )
        subprocess.run(
            [
                "cargo",
                "build",
                "--release",
                "--locked",
                "--manifest-path",
                str(ROOT / "browser/host/Cargo.toml"),
            ],
            check=True,
        )
        env = dict(
            os.environ,
            HOME=str(home),
            XDG_CONFIG_HOME=str(home / ".config"),
            PUB_CACHE=os.environ.get("PUB_CACHE", str(actual_home / ".pub-cache")),
            CARGO_HOME=os.environ.get("CARGO_HOME", str(actual_home / ".cargo")),
            RUSTUP_HOME=os.environ.get("RUSTUP_HOME", str(actual_home / ".rustup")),
            COCOAPODS_DISABLE_STATS="true",
            RW_PASS_E2E_PYTHON=python,
            RW_PASS_E2E_DRIVER=str(pathlib.Path(__file__).resolve()),
            RW_PASS_E2E_CHROME=str(browser_binary),
            RW_PASS_E2E_ACTIVATE=str(activate_binary),
            RW_PASS_E2E_REAL_HOME=str(actual_home),
            PATH=str(actual_home / ".cargo/bin") + ":" + os.environ["PATH"],
        )
        env.pop("RW_PASS_CORE_LIBRARY", None)
        registration = registration_path()
        support_directory = registration.parent.parent
        support_existed = support_directory.exists()
        if registration.exists():
            raise RuntimeError(
                "Refusing to use an existing Chrome for Testing RW Pass native-host registration."
            )
        created = []
        cursor = registration.parent
        while not cursor.exists():
            created.append(cursor)
            cursor = cursor.parent
        process = subprocess.Popen(
            [
                "flutter",
                "test",
                "integration_test/browser_flow_test.dart",
                "-d",
                "macos",
            ],
            cwd=ROOT / "app",
            env=env,
            start_new_session=True,
        )
        try:
            return process.wait(timeout=600)
        finally:
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            if registration.exists():
                try:
                    if str(home) in registration.read_text():
                        registration.unlink()
                except OSError:
                    pass
            # CFT writes Crashpad files to its product support folder even
            # with a private profile. Remove that folder only if this test
            # created it; preserve every pre-existing support folder.
            if not support_existed and support_directory.exists():
                shutil.rmtree(support_directory)
            for directory in created:
                try:
                    directory.rmdir()
                except OSError:
                    pass


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--driver", action="store_true")
    if parser.parse_args().driver:
        signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
        driver()
    else:
        sys.exit(run())
