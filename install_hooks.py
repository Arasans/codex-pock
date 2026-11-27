#!/usr/bin/env python3
"""Install the signed CodexPock hook and merge its official lifecycle hooks."""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import shlex
import shutil
import subprocess
import tempfile
from pathlib import Path


EVENTS = {
    "SessionStart": None,
    "UserPromptSubmit": None,
    "PermissionRequest": None,
    "PostToolUse": None,
    "PreToolUse": ("^request_user_input$", "^request_permissions$"),
    "Stop": None,
    "Interrupt": None,
    "SessionEnd": None,
}


def verify_signed_binary(path: Path) -> None:
    if not path.is_file():
        raise ValueError(f"Hook executable not found: {path}")
    result = subprocess.run(
        ["/usr/bin/codesign", "--verify", "--strict", str(path)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
        check=False,
    )
    if result.returncode:
        raise ValueError(f"Hook must be signed and pass codesign verification: {result.stderr.strip()}")


def read_config(path: Path) -> dict:
    if not path.exists():
        return {}
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise ValueError(f"Cannot read valid hooks JSON at {path}: {exc}") from exc
    if not isinstance(value, dict):
        raise ValueError("hooks.json root must be a JSON object")
    return value


def remove_widget_hooks(hooks: dict, command: str) -> None:
    for event, entries in list(hooks.items()):
        if not isinstance(entries, list):
            continue
        changed = False
        retained_entries = []
        for entry in entries:
            if not isinstance(entry, dict) or not isinstance(entry.get("hooks"), list):
                retained_entries.append(entry)
                continue
            handlers = entry["hooks"]
            retained_handlers = [
                handler
                for handler in handlers
                if not (isinstance(handler, dict) and handler.get("type") == "command" and handler.get("command") == command)
            ]
            if len(retained_handlers) != len(handlers):
                changed = True
                if retained_handlers:
                    updated = dict(entry)
                    updated["hooks"] = retained_handlers
                    retained_entries.append(updated)
            else:
                retained_entries.append(entry)
        if changed:
            hooks[event] = retained_entries


def atomic_json_write(path: Path, value: dict) -> None:
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    data = (json.dumps(value, indent=2, ensure_ascii=False) + "\n").encode("utf-8")
    fd, temp_name = tempfile.mkstemp(prefix=f".{path.name}.", suffix=".tmp", dir=path.parent)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temp_name, path)
        directory_fd = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)
    finally:
        try:
            os.unlink(temp_name)
        except FileNotFoundError:
            pass


def install(args: argparse.Namespace) -> None:
    hook = args.hook.expanduser().resolve()
    verify_signed_binary(hook)
    support_dir = args.support_dir.expanduser().resolve()
    config_path = args.config.expanduser().resolve()
    installed_hook = support_dir / "CodexPockHook"
    command = shlex.quote(str(installed_hook))

    support_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    lock_path = support_dir / ".hooks-install.lock"
    with lock_path.open("a+b") as lock:
        os.chmod(lock_path, 0o600)
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)

        config = read_config(config_path)
        hooks = config.get("hooks", {})
        if not isinstance(hooks, dict):
            raise ValueError("hooks.json 'hooks' field must be an object")
        for event in EVENTS:
            if event in hooks and not isinstance(hooks[event], list):
                raise ValueError(f"hooks.json '{event}' value must be a list")
        hooks = dict(hooks)
        config = dict(config)
        config["hooks"] = hooks
        remove_widget_hooks(hooks, command)
        for event, matchers in EVENTS.items():
            handler = {"type": "command", "command": command, "timeout": 2}
            for matcher in matchers or (None,):
                entry = {"hooks": [handler]}
                if matcher is not None:
                    entry["matcher"] = matcher
                hooks.setdefault(event, []).append(entry)

        fd, temp_name = tempfile.mkstemp(prefix=".CodexPockHook.", dir=support_dir)
        try:
            with hook.open("rb") as source, os.fdopen(fd, "wb") as target:
                shutil.copyfileobj(source, target)
                target.flush()
                os.fsync(target.fileno())
                os.fchmod(target.fileno(), 0o755)
            os.replace(temp_name, installed_hook)
        finally:
            try:
                os.unlink(temp_name)
            except FileNotFoundError:
                pass

        verify_signed_binary(installed_hook)
        atomic_json_write(config_path, config)
        fcntl.flock(lock.fileno(), fcntl.LOCK_UN)

    print(f"Installed hook: {installed_hook}")
    print(f"Merged hooks into: {config_path}")
    print("Review and trust CodexPockHook in Codex Settings > Hooks before events run.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("hook", type=Path, help="Path to prebuilt signed CodexPockHook")
    parser.add_argument("--config", type=Path, default=Path.home() / ".codex" / "hooks.json")
    parser.add_argument(
        "--support-dir",
        type=Path,
        default=Path.home() / "Library" / "Application Support" / "CodexPock",
    )
    args = parser.parse_args()
    try:
        install(args)
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        parser.error(str(exc))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
