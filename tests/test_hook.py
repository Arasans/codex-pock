#!/usr/bin/env python3
"""Compile and smoke-check CodexPock hook state and installer in temporary homes."""

import json
import os
import sqlite3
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
                "-framework", "Foundation", "-lsqlite3", "-o", str(cls.hook),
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

    def reviewer_fixture(self, reviewer="auto_review", transcript_turn=TURN, offset=0):
        codex_home = self.home / ".codex"
        codex_home.mkdir(parents=True, exist_ok=True)
        transcript = self.home / "transcript.jsonl"
        previous = [
            {"type": "session_meta", "padding": "x" * 900},
            {"type": "event_msg", "payload": {"turn_id": "previous-turn"}},
        ]
        prefix = "".join(json.dumps(record) + "\n" for record in previous).encode()
        current = {"type": "turn_context", "payload": {"turn_id": transcript_turn,
                   "approvals_reviewer": reviewer}}
        transcript.write_bytes(prefix + (json.dumps(current) + "\n").encode())
        with sqlite3.connect(codex_home / "thread_history_1.sqlite") as db:
            db.execute("CREATE TABLE thread_turns (thread_id TEXT, turn_id TEXT, rollout_byte_offset INTEGER)")
            db.execute("INSERT INTO thread_turns VALUES (?, ?, ?)", (THREAD, TURN, offset))
        with sqlite3.connect(codex_home / "state_5.sqlite") as db:
            db.execute("CREATE TABLE threads (id TEXT, rollout_path TEXT)")
            db.execute("INSERT INTO threads VALUES (?, ?)", (THREAD, str(transcript)))
        return transcript

    def reviewer_event(self, name, transcript, tool_name="Bash", **fields):
        self.event(name, tool_name=tool_name, transcript_path=str(transcript), **fields)

    def test_bash_permission_hash_is_private_and_matches_tool_result(self):
        self.event("UserPromptSubmit", prompt="private prompt marker")
        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "private command marker"})
        first = self.state()
        self.assertEqual(first["turn"], TURN)
        self.assertEqual(first["schemaVersion"], 2)
        self.assertEqual(len(first["permissions"]), 1)
        self.assertTrue(first["permissions"][0].startswith("sha256:"))
        stored = (self.state_dir / f"{THREAD}.json").read_text()
        self.assertNotIn("private prompt marker", stored)
        self.assertNotIn("private command marker", stored)

        self.event("PostToolUse", tool_name="Bash", tool_input={"command": "private command marker"})
        self.assertEqual(self.state()["permissions"], [])
        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "first private command"})

        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "another private command"})
        self.event("PostToolUse", tool_name="Bash", tool_input={"command": "unrelated command"})
        self.assertEqual(len(self.state()["permissions"]), 2)
        self.event("Stop")
        self.assertEqual(self.state()["permissions"], [])

    def test_distinct_and_identical_idless_calls_clear_as_a_multiset(self):
        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "first"})
        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "second"})
        self.event("PostToolUse", tool_name="Bash", tool_input={"command": "second"})
        self.assertEqual(len(self.state()["permissions"]), 1)
        self.event("PostToolUse", tool_name="Bash", tool_input={"command": "first"})
        self.assertEqual(self.state()["permissions"], [])

        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "same"})
        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "same"})
        self.assertEqual(len(self.state()["permissions"]), 2)
        self.event("PostToolUse", tool_name="Bash", tool_input={"command": "same"})
        self.assertEqual(len(self.state()["permissions"]), 1)
        self.event("PostToolUse", tool_name="Bash", tool_input={"command": "same"})
        self.assertEqual(self.state()["permissions"], [])

    def test_post_with_id_matches_idless_permission_by_input_hash(self):
        self.event("PermissionRequest", tool_name="Bash", tool_input={"command": "id paired command"})
        self.event("PostToolUse", tool_name="Bash", tool_use_id="call-id", tool_input={"command": "id paired command"})
        self.assertEqual(self.state()["permissions"], [])

    def test_apply_patch_ignores_changing_description(self):
        self.event("PermissionRequest", tool_name="apply_patch", tool_input={
            "command": "*** Begin Patch\n*** End Patch", "description": "waiting for approval",
        })
        self.event("PostToolUse", tool_name="apply_patch", tool_input={
            "command": "*** Begin Patch\n*** End Patch", "description": "patch applied",
        })
        self.assertEqual(self.state()["permissions"], [])

    def test_requests_without_id_or_stable_input_are_not_marked(self):
        self.event("PermissionRequest", tool_name="Bash", tool_input={"description": "no command"})
        self.event("PermissionRequest", tool_name="Other", tool_input={})
        self.assertEqual(self.state()["permissions"], [])

    def test_confirmed_auto_review_suppresses_only_handled_permission_markers(self):
        transcript = self.reviewer_fixture()
        self.event("PreToolUse", tool_name="request_user_input", tool_use_id="question-id",
                   tool_input={"questions": ["question"]})
        self.reviewer_event("PermissionRequest", transcript, tool_name="OtherTool",
                            tool_input={"arg": "pending human marker"})
        self.reviewer_event("PermissionRequest", transcript, tool_name="Bash",
                            tool_input={"command": "auto reviewed command"})
        state = self.state()
        self.assertEqual(len(state["permissions"]), 1)
        self.assertTrue(state["permissions"][0].startswith("manual:sha256:"))
        self.assertEqual(state["questions"], ["id:question-id"])
        stored = json.dumps(state)
        self.assertNotIn("pending human marker", stored)
        self.assertNotIn("auto reviewed command", stored)
        self.reviewer_event("PostToolUse", transcript, tool_name="OtherTool",
                            tool_input={"arg": "pending human marker"})
        self.assertEqual(self.state()["permissions"], [])

    def test_state_database_rollout_path_fallback_handles_missing_transcript_path(self):
        self.reviewer_fixture()
        self.event("PermissionRequest", tool_name="Bash", transcript_path=None,
                   tool_input={"command": "auto reviewed command"})
        self.assertEqual(self.state()["permissions"], [])

    def test_user_review_keeps_permission_visible(self):
        transcript = self.reviewer_fixture(reviewer="user")
        self.reviewer_event("PermissionRequest", transcript, tool_name="Bash",
                            tool_input={"command": "human approval"})
        self.assertEqual(len(self.state()["permissions"]), 1)

    def test_human_routing_survives_private_hook_transcript_path(self):
        transcript = self.reviewer_fixture(reviewer="user")
        with sqlite3.connect(self.home / ".codex" / "state_5.sqlite") as state:
            state.execute("DELETE FROM threads")
        event = {"tool_use_id": "a-call", "tool_input": {"command": "test"}}
        self.reviewer_event("PermissionRequest", transcript, **event)
        self.reviewer_event("PermissionRequest", transcript, **event)
        self.assertEqual(self.state()["permissions"], ["manual:id:a-call"])
        self.reviewer_event("PostToolUse", transcript, **event)
        self.assertEqual(self.state()["permissions"], [])

    def test_permission_arrives_before_turn_index(self):
        transcript = self.reviewer_fixture(reviewer="user")
        with sqlite3.connect(self.home / ".codex" / "thread_history_1.sqlite") as history:
            history.execute("DELETE FROM thread_turns")
        event = {"tool_use_id": "pending", "tool_input": {"command": "test"}}
        self.reviewer_event("PermissionRequest", transcript, **event)
        self.assertEqual(self.state()["permissions"], ["manual:id:pending"])
        self.reviewer_event("PostToolUse", transcript, **event)
        self.assertEqual(self.state()["permissions"], [])

    def test_request_permissions_pretool_tracks_human_prompt_until_tool_returns(self):
        transcript = self.reviewer_fixture(reviewer="user")
        self.reviewer_event("PreToolUse", transcript, tool_name="request_permissions",
                            tool_use_id="permission-call", tool_input={"permissions": {"network": True}})
        self.assertEqual(self.state()["permissions"], ["manual:id:permission-call"])
        self.reviewer_event("PostToolUse", transcript, tool_name="request_permissions",
                            tool_use_id="permission-call", tool_input={"permissions": {"network": True}})
        self.assertEqual(self.state()["permissions"], [])

    def test_large_turn_preamble_still_routes_automatic_approval(self):
        transcript = self.reviewer_fixture()
        padding = json.dumps({"type": "response_item", "padding": "x" * 220000}) + "\n"
        transcript.write_bytes(padding.encode() + transcript.read_bytes())
        self.reviewer_event("PermissionRequest", transcript, tool_name="Bash",
                            tool_input={"command": "test"})
        self.assertEqual(self.state()["permissions"], [])

    def test_request_permissions_pretool_does_not_mark_auto_review(self):
        transcript = self.reviewer_fixture(reviewer="auto_review")
        self.reviewer_event("PreToolUse", transcript, tool_name="request_permissions",
                            tool_use_id="auto-permission-call", tool_input={"permissions": {"network": True}})
        self.assertEqual(self.state()["permissions"], [])

    def test_wrong_turn_and_missing_review_data_keep_compatibility_marker(self):
        transcript = self.reviewer_fixture(transcript_turn="different-turn")
        self.reviewer_event("PermissionRequest", transcript, tool_name="Bash",
                            tool_input={"command": "wrong turn"})
        self.assertEqual(len(self.state()["permissions"]), 1)

        self.home_tmp.cleanup()
        self.home_tmp = tempfile.TemporaryDirectory(prefix="codexpock-home-")
        self.home = Path(self.home_tmp.name)
        self.state_dir = self.home / "Library" / "Application Support" / "CodexPock" / "requests"
        self.event("PermissionRequest", tool_name="Bash", transcript_path=str(self.home / "missing.jsonl"),
                   tool_input={"command": "unknown reviewer"})
        self.assertEqual(len(self.state()["permissions"]), 1)

    def test_post_clears_permission_and_question_for_same_call(self):
        tool_input = {"questions": ["private question"]}
        self.event("PermissionRequest", tool_name="request_user_input", tool_input=tool_input)
        self.event("PreToolUse", tool_name="request_user_input", tool_input=tool_input)
        self.assertEqual(len(self.state()["permissions"]), 1)
        self.assertEqual(len(self.state()["questions"]), 1)
        self.event("PostToolUse", tool_name="request_user_input", tool_input=tool_input)
        self.assertEqual(self.state()["permissions"], [])
        self.assertEqual(self.state()["questions"], [])

    def test_old_random_fallback_state_is_discarded_on_migration(self):
        self.state_dir.mkdir(parents=True)
        (self.state_dir / f"{THREAD}.json").write_text(json.dumps({
            "turn": TURN,
            "permissions": ["fallback:Bash:old-random-marker"],
            "questions": [],
            "updatedAt": 1,
        }))
        self.event("PostToolUse", tool_name="Bash", tool_input={"command": "not the old call"})
        state = self.state()
        self.assertEqual(state["schemaVersion"], 2)
        self.assertEqual(state["permissions"], [])

    def test_migration_keeps_correlated_ids_and_clears_them_in_same_turn(self):
        self.state_dir.mkdir(parents=True)
        (self.state_dir / f"{THREAD}.json").write_text(json.dumps({
            "turn": TURN,
            "permissions": ["id:known-call", "fallback:Bash:random-marker"],
            "questions": ["id:known-call", "fallback:request_user_input:random-marker"],
            "updatedAt": 1,
        }))
        self.event("PostToolUse", tool_name="Bash", tool_use_id="unrelated-call")
        state = self.state()
        self.assertEqual(state["turn"], TURN)
        self.assertEqual(state["permissions"], ["id:known-call"])
        self.assertEqual(state["questions"], ["id:known-call"])
        self.event("PostToolUse", tool_name="request_user_input", tool_use_id="known-call")
        self.assertEqual(self.state()["permissions"], [])
        self.assertEqual(self.state()["questions"], [])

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
        pre_tool = [entry for entry in after_second["hooks"]["PreToolUse"]
                    if any(owned in hook.get("command", "") for hook in entry["hooks"])]
        self.assertEqual({entry.get("matcher") for entry in pre_tool},
                         {"^request_user_input$", "^request_permissions$"})
        for event in ("SessionStart", "UserPromptSubmit", "PermissionRequest", "PostToolUse", "PreToolUse", "Stop", "Interrupt", "SessionEnd"):
            commands = [h.get("command", "") for entry in after_second["hooks"][event] for h in entry["hooks"]]
            self.assertEqual(sum(owned in command for command in commands), 2 if event == "PreToolUse" else 1, event)


if __name__ == "__main__":
    unittest.main(verbosity=2)
