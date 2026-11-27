#!/usr/bin/env python3
"""Compile and smoke-check CodexPock hook state and installer in temporary homes."""

import json
import os
import subprocess
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


SOURCE_DIR = Path(__file__).resolve().parents[1]
HOOK_SOURCE = SOURCE_DIR / "CodexPockHook.m"
INSTALLER = SOURCE_DIR / "install_hooks.py"
THREAD = "a1b2c3d4-e5f6-47a8-9abc-def012345678"
TURN = "turn-one"


class HookSmoke(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory(prefix="codexpock-build-")
        cls.build_dir = Path(cls.tmp.name)
        cls.hook = cls.build_dir / "CodexPockHook"
        subprocess.run(
            [
                "/usr/bin/xcrun", "clang", "-arch", "arm64", "-arch", "x86_64",
                "-mmacosx-version-min=10.15", "-fobjc-arc", str(HOOK_SOURCE),
                "-framework", "Foundation", "-o", str(cls.hook),
            ],
            check=True,
        )
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", "--timestamp=none", str(cls.hook)], check=True)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def setUp(self):
        self.home_tmp = tempfile.TemporaryDirectory(prefix="codexpock-home-")
        self.home = Path(self.home_tmp.name)
        self.state_dir = self.home / "Library" / "Application Support" / "CodexPock" / "requests"

    def tearDown(self):
        self.home_tmp.cleanup()

    def event(self, name, **fields):
        payload = {"hook_event_name": name, "session_id": THREAD, "turn_id": TURN, **fields}
        result = subprocess.run(
            [str(self.hook)], input=json.dumps(payload), text=True, capture_output=True,
            env={**os.environ, "HOME": str(self.home)}, check=True,
        )
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "")

    def state(self):
        return json.loads((self.state_dir / f"{THREAD}.json").read_text())

    def test_permission_fallback_is_private_and_cleared_only_when_unambiguous(self):
        self.event("UserPromptSubmit", prompt="private prompt marker")
        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "private command marker"})
        first = self.state()
        self.assertEqual(first["turn"], TURN)
        self.assertEqual(len(first["permissions"]), 1)
        stored = (self.state_dir / f"{THREAD}.json").read_text()
        self.assertNotIn("private prompt marker", stored)
        self.assertNotIn("private command marker", stored)

        self.event("PostToolUse", tool_name="Bash", tool_use_id="call-one")
        self.assertEqual(self.state()["permissions"], [])
        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "first private command"})

        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "another private command"})
        self.event("PostToolUse", tool_name="Bash", tool_use_id="call-one")
        self.assertEqual(len(self.state()["permissions"]), 2)
        self.event("Stop")
        self.assertEqual(self.state()["permissions"], [])

    def test_question_ids_clear_and_old_turn_events_do_not_touch_new_turn(self):
        self.event("UserPromptSubmit")
        self.event("PreToolUse", tool_name="request_user_input", tool_use_id="question-call", tool_input={"questions": ["private question"]})
        self.assertEqual(self.state()["questions"], ["id:question-call"])
        self.event("UserPromptSubmit", turn_id="turn-two")
        before = (self.state_dir / f"{THREAD}.json").read_bytes()
        stale = {"hook_event_name": "PostToolUse", "session_id": THREAD, "turn_id": TURN,
                 "tool_name": "request_user_input", "tool_use_id": "question-call"}
        result = subprocess.run([str(self.hook)], input=json.dumps(stale), text=True, capture_output=True,
                                env={**os.environ, "HOME": str(self.home)}, check=True)
        self.assertEqual(result.stdout, "")
        self.assertEqual((self.state_dir / f"{THREAD}.json").read_bytes(), before)
        self.event("PreToolUse", turn_id="turn-two", tool_name="request_user_input", tool_use_id="question-two")
        self.event("PostToolUse", turn_id="turn-two", tool_name="request_user_input", tool_use_id="question-two")
        self.assertEqual(self.state()["questions"], [])

    def test_post_tool_without_marker_does_not_create_status_file(self):
        self.event("PostToolUse", tool_name="Bash", tool_use_id="untracked")
        self.assertFalse(self.state_dir.exists())

    def test_concurrent_permission_events_keep_all_markers(self):
        self.event("UserPromptSubmit")

        def write(index):
            self.event("PermissionRequest", tool_name=f"tool-{index}", tool_input={"arg": "not persisted"})

        with ThreadPoolExecutor(max_workers=8) as pool:
            list(pool.map(write, range(8)))
        state = self.state()
        self.assertEqual(len(state["permissions"]), 8)
        self.assertNotIn("not persisted", json.dumps(state))

    def test_installer_preserves_unrelated_config_and_is_idempotent(self):
        config_path = self.home / ".codex" / "hooks.json"
        config_path.parent.mkdir()
        initial = {"other": {"value": 17}, "hooks": {
            "Stop": [{"hooks": [{"type": "command", "command": "/usr/bin/true"}]}],
            "UserPromptSubmit": [{"matcher": "x", "hooks": [{"type": "command", "command": "/usr/bin/false"}]}],
        }}
        config_path.write_text(json.dumps(initial))
        support = self.home / "Library" / "Application Support" / "CodexPock"
        command = ["/usr/bin/python3", str(INSTALLER), str(self.hook), "--config", str(config_path), "--support-dir", str(support)]
        subprocess.run(command, check=True, capture_output=True, text=True)
        after_first = json.loads(config_path.read_text())
        subprocess.run(command, check=True, capture_output=True, text=True)
        after_second = json.loads(config_path.read_text())
        self.assertEqual(after_first["other"], initial["other"])
        self.assertEqual(after_second["other"], initial["other"])
        self.assertEqual(after_first["hooks"]["Stop"][0]["hooks"][0]["command"], "/usr/bin/true")
        self.assertEqual(after_second["hooks"]["Stop"][0]["hooks"][0]["command"], "/usr/bin/true")
        owned = "CodexPockHook'"  # shlex quotes paths with spaces.
        for event in ("SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "PreToolUse", "Stop", "Interrupt", "SessionEnd"):
            commands = [h.get("command", "") for entry in after_second["hooks"][event] for h in entry["hooks"]]
            self.assertEqual(sum(owned in command for command in commands), 1, event)


if __name__ == "__main__":
    unittest.main(verbosity=2)
