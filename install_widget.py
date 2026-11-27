#!/usr/bin/python3
"""Install or safely upgrade the CodexPock widget in Pock's user directory."""

import shutil
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path
import plistlib


WIDGET_ID = "local.arasans.pock.CodexAgent"
POCK_DOMAIN = "com.pigigaldi.pock"
LAYOUT_KEY = "NSTouchBarConfig: PockTouchBarController"


def verify(path: Path) -> None:
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(path)], check=True)


def main() -> None:
    source = Path(sys.argv[1]).resolve()
    pock = Path(sys.argv[2]).resolve()
    verify(source)
    source_plist = plistlib.loads((source / "Contents/Info.plist").read_bytes())
    if source_plist.get("CFBundleIdentifier") != WIDGET_ID:
        raise SystemExit("The widget bundle identifier is not recognized; refusing to install it.")

    widgets = Path.home() / "Library/Application Support/Pock/Widgets"
    widgets.mkdir(mode=0o755, parents=True, exist_ok=True)
    destination = widgets / source.name
    with tempfile.TemporaryDirectory(dir=widgets) as temporary:
        staged = Path(temporary) / source.name
        shutil.copytree(source, staged, symlinks=True)
        verify(staged)
        if destination.exists():
            existing_plist = destination / "Contents/Info.plist"
            try:
                existing_id = plistlib.loads(existing_plist.read_bytes()).get("CFBundleIdentifier")
            except (OSError, plistlib.InvalidFileException):
                existing_id = None
            if existing_id != WIDGET_ID:
                raise SystemExit(f"A different bundle occupies {destination}; refusing to replace it.")
            backup = Path(temporary) / "previous.pock"
            destination.rename(backup)
            try:
                staged.rename(destination)
            except BaseException:
                backup.rename(destination)
                raise
        else:
            staged.rename(destination)
    print(f"Installed widget: {destination}")

    pid = int(subprocess.run(
        ["/usr/bin/osascript", "-l", "JavaScript", "-e", """
ObjC.import('AppKit');
const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier('com.pigigaldi.pock');
let pid = 0;
if (apps.count > 0) { const app = apps.firstObject; pid = app.processIdentifier; app.terminate; }
String(pid);
"""], check=True, capture_output=True, text=True).stdout)
    if pid:
        for _ in range(100):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                break
            time.sleep(0.1)
        else:
            raise SystemExit("Pock is still running. Quit Pock and run the installer again.")

    prefs = subprocess.run(["/usr/bin/defaults", "export", POCK_DOMAIN, "-"],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    config = plistlib.loads(prefs.stdout).get(LAYOUT_KEY) if prefs.returncode == 0 else None
    items = config.get("CurrentItems") if isinstance(config, dict) else None
    if isinstance(items, list) and WIDGET_ID not in items:
        status_id = "com.pigigaldi.pock.Status"
        items.insert(items.index(status_id) + 1 if status_id in items else 0, WIDGET_ID)
        subprocess.run(["/usr/bin/defaults", "write", POCK_DOMAIN, LAYOUT_KEY,
                        plistlib.dumps(config).decode()], check=True)
    subprocess.run(["/usr/bin/open", "-g", str(pock)], check=True)
    if not isinstance(items, list):
        print("In Pock > Customize Pock…, add Codex Status to the Touch Bar.")


if __name__ == "__main__":
    main()
