"""Tests for the claude-share script. Run: /usr/bin/python3 -m unittest discover tests"""

import argparse
import fcntl
import importlib.machinery
import importlib.util
import json
import os
import sqlite3
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parent.parent / "claude-share"


def load_script():
    loader = importlib.machinery.SourceFileLoader("claude_share", str(SCRIPT))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader("claude_share", loader))
    loader.exec_module(module)
    return module


class SandboxTestCase(unittest.TestCase):
    """Points every path the script uses into a temporary directory."""

    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.cs = load_script()
        self.cs.DESKTOP_DIR = self.root / "Claude"
        self.cs.SESSIONS_ROOT = self.cs.DESKTOP_DIR / "claude-code-sessions"
        self.cs.DESKTOP_CONFIG = self.cs.DESKTOP_DIR / "config.json"
        self.cs.DESKTOP_COOKIES = self.cs.DESKTOP_DIR / "Cookies"
        self.cs.STATE_DIR = self.root / "state"
        self.cs.STATE_FILE = self.cs.STATE_DIR / "state.json"
        self.cs.PROFILES_DIR = self.cs.STATE_DIR / "profiles"
        self.cs.BACKUP_DIR = self.cs.STATE_DIR / "backups"
        self.cs.LOG_FILE = self.cs.STATE_DIR / "sync.log"
        self.cs.QUOTA_CACHE = self.cs.STATE_DIR / "quotas.json"
        self.cs.USAGE_FILE = self.cs.STATE_DIR / "usage.json"
        self.cs.CLAUDE_SETTINGS = self.root / "dot-claude" / "settings.json"
        self.cs.CLAUDE_CLI_CONFIG = self.root / "dot-claude.json"
        self.cs.LOCK_FILE = self.cs.STATE_DIR / "lock"
        self.cs.LEGACY_SWAP_DESKTOP_DIR = self.root / "no-legacy"
        self.cs.DESKTOP_DIR.mkdir(parents=True)

    def tearDown(self):
        if self.cs._held_lock_file is not None:
            self.cs._held_lock_file.close()
        self.temp.cleanup()

    # helpers
    def folder(self, account, org):
        path = self.cs.SESSIONS_ROOT / account / org
        path.mkdir(parents=True, exist_ok=True)
        return path

    def write_session(self, folder, name, title, mtime=None):
        path = folder / name
        path.write_text(json.dumps({"title": title}))
        if mtime is not None:
            os.utime(path, (mtime, mtime))
        return path

    def sync(self):
        with mock.patch("builtins.print"):
            self.cs.command_sync(argparse.Namespace(dry_run=False, quiet=True))

    def names(self, folder):
        return sorted(path.name for path in folder.glob("local_*.json"))


class SyncTests(SandboxTestCase):
    def test_copies_every_session_everywhere_and_is_idempotent(self):
        a, b = self.folder("A", "o1"), self.folder("B", "o2")
        self.write_session(a, "local_1.json", "one")
        self.write_session(b, "local_2.json", "two")
        self.sync()
        self.assertEqual(self.names(a), ["local_1.json", "local_2.json"])
        self.assertEqual(self.names(b), ["local_1.json", "local_2.json"])
        _, copies, removals, pending = self.cs.plan_sync(self.cs.org_folders(), self.cs.load_state())
        self.assertEqual((copies, removals, pending), ([], [], set()))

    def test_newest_copy_wins(self):
        a, b = self.folder("A", "o1"), self.folder("B", "o2")
        self.write_session(a, "local_1.json", "old", mtime=1000)
        self.write_session(b, "local_1.json", "new", mtime=2000)
        self.sync()
        self.assertEqual(json.loads((a / "local_1.json").read_text())["title"], "new")

    def test_deletion_needs_two_syncs_then_applies_everywhere(self):
        a, b = self.folder("A", "o1"), self.folder("B", "o2")
        self.write_session(a, "local_1.json", "one")
        self.sync()
        (a / "local_1.json").unlink()
        self.sync()  # first sight of the deletion: nothing removed, nothing resurrected
        self.assertEqual(self.names(a), [])
        self.assertEqual(self.names(b), ["local_1.json"])
        self.sync()  # confirmed
        self.assertEqual(self.names(b), [])
        self.sync()  # stays deleted, state is clean
        self.assertEqual(self.cs.load_state()["pendingDeletes"], [])

    def test_briefly_missing_file_is_not_deleted(self):
        a, b = self.folder("A", "o1"), self.folder("B", "o2")
        self.write_session(a, "local_1.json", "one")
        self.sync()
        (a / "local_1.json").unlink()
        self.sync()
        self.write_session(a, "local_1.json", "one again")  # the app finished rewriting it
        self.sync()
        self.assertEqual(self.names(a), ["local_1.json"])
        self.assertEqual(self.names(b), ["local_1.json"])

    def test_new_account_folder_never_deletes(self):
        a = self.folder("A", "o1")
        self.write_session(a, "local_1.json", "one")
        self.sync()
        c = self.folder("C", "o3")
        self.sync()
        self.sync()
        self.assertEqual(self.names(a), ["local_1.json"])
        self.assertEqual(self.names(c), ["local_1.json"])

    def test_half_written_session_is_not_copied(self):
        a, b = self.folder("A", "o1"), self.folder("B", "o2")
        (a / "local_1.json").write_text('{"title": "trunc')
        self.sync()
        self.assertEqual(self.names(b), [])

    def test_no_sessions_folder_is_a_quiet_no_op(self):
        self.assertEqual(self.cs.org_folders(), [])
        self.sync()  # must not raise or exit
        self.cs.sync_quietly()

    def test_first_sync_backs_up_once(self):
        a, _ = self.folder("A", "o1"), self.folder("B", "o2")
        self.write_session(a, "local_1.json", "one")
        self.sync()
        self.write_session(a, "local_2.json", "two")
        self.sync()
        self.assertEqual(len(list(self.cs.BACKUP_DIR.glob("*.tar.gz"))), 1)


class ProfileTests(SandboxTestCase):
    def write_login(self, account, token, cookie_value):
        config = json.loads(self.cs.DESKTOP_CONFIG.read_text()) if self.cs.DESKTOP_CONFIG.exists() else {}
        config.update({"userThemeMode": "dark", "lastKnownAccountUuid": account, "oauth:tokenCacheV2": token})
        self.cs.DESKTOP_CONFIG.write_text(json.dumps(config))
        self.cs.DESKTOP_COOKIES.unlink(missing_ok=True)
        connection = sqlite3.connect(self.cs.DESKTOP_COOKIES)
        connection.execute("CREATE TABLE cookies (value TEXT)")
        connection.execute("INSERT INTO cookies VALUES (?)", (cookie_value,))
        connection.commit()
        connection.close()

    def cookie(self):
        connection = sqlite3.connect(self.cs.DESKTOP_COOKIES)
        try:
            return connection.execute("SELECT value FROM cookies").fetchone()[0]
        finally:
            connection.close()

    def test_save_restore_round_trip_keeps_preferences(self):
        self.write_login("aaaa", "token-a", "cookie-a")
        self.cs.save_current_profile()
        self.write_login("bbbb", "token-b", "cookie-b")
        self.cs.save_current_profile()

        self.cs.restore_profile("aaaa")
        config = json.loads(self.cs.DESKTOP_CONFIG.read_text())
        self.assertEqual((config["lastKnownAccountUuid"], config["oauth:tokenCacheV2"]), ("aaaa", "token-a"))
        self.assertEqual(config["userThemeMode"], "dark")
        self.assertEqual(self.cookie(), "cookie-a")
        self.assertEqual(self.cs.saved_profiles(), ["aaaa", "bbbb"])

    def test_clear_login_removes_only_auth(self):
        self.write_login("aaaa", "token-a", "cookie-a")
        self.cs.clear_desktop_login()
        self.assertEqual(json.loads(self.cs.DESKTOP_CONFIG.read_text()), {"userThemeMode": "dark"})
        self.assertFalse(self.cs.DESKTOP_COOKIES.exists())

    def test_signed_out_app_saves_nothing(self):
        self.cs.DESKTOP_CONFIG.write_text(json.dumps({"userThemeMode": "dark"}))
        self.assertIsNone(self.cs.save_current_profile())

    def test_use_relaunches_claude_even_when_restore_fails(self):
        self.write_login("aaaa", "token-a", "cookie-a")
        self.cs.save_current_profile()
        self.write_login("bbbb", "token-b", "cookie-b")
        self.cs.save_current_profile()
        with mock.patch.object(self.cs, "quit_claude"), \
                mock.patch.object(self.cs, "launch_claude") as launch, \
                mock.patch.object(self.cs, "restore_profile", side_effect=OSError("disk full")):
            with self.assertRaises(OSError):
                self.cs.command_use(argparse.Namespace(account="aaaa"))
        launch.assert_called_once()

    def test_use_refuses_incomplete_profile_before_quitting(self):
        self.write_login("aaaa", "token-a", "cookie-a")
        self.cs.save_current_profile()
        (self.cs.PROFILES_DIR / "cccc").mkdir()
        (self.cs.PROFILES_DIR / "cccc" / "meta.json").write_text(json.dumps({"label": "broken"}))
        with mock.patch.object(self.cs, "quit_claude") as quit_app:
            with self.assertRaises(SystemExit):
                self.cs.command_use(argparse.Namespace(account="cccc"))
        quit_app.assert_not_called()

    def test_resolve_profile_by_label_and_prefix(self):
        self.write_login("aaaa1111", "token-a", "cookie-a")
        self.cs.save_current_profile(label="Work")
        self.assertEqual(self.cs.resolve_profile("work"), "aaaa1111")
        self.assertEqual(self.cs.resolve_profile("aaaa"), "aaaa1111")
        with self.assertRaises(SystemExit):
            self.cs.resolve_profile("zzzz")


class QuotaTests(SandboxTestCase):
    def test_parse_iso_timestamp_formats(self):
        expected = 1796737480.0
        for value in ["2026-12-08T13:44:40Z", "2026-12-08T13:44:40.000Z",
                      "2026-12-08T13:44:40.0000000Z", "2026-12-08T15:44:40+02:00"]:
            self.assertAlmostEqual(self.cs.parse_iso_timestamp(value), expected, places=3, msg=value)
        self.assertAlmostEqual(self.cs.parse_iso_timestamp("2026-12-08T13:44:40.5Z"), expected + 0.5, places=3)
        self.assertIsNone(self.cs.parse_iso_timestamp(None))

    def test_usage_window(self):
        self.assertIsNone(self.cs.usage_window(None))
        self.assertIsNone(self.cs.usage_window({"pct": None}))
        window = self.cs.usage_window({"pct": 70.0, "resetsAt": "2026-12-08T10:00:00Z"})
        self.assertEqual(window, {"usedPct": 70.0, "resetsAt": self.cs.parse_iso_timestamp("2026-12-08T10:00:00Z")})

    def test_window_left_clamps_and_treats_passed_reset_as_full(self):
        now = 1000.0
        self.assertIsNone(self.cs.window_left(None, now))
        self.assertEqual(self.cs.window_left({"usedPct": 120, "resetsAt": 2000}, now)["leftPct"], 0.0)
        self.assertEqual(self.cs.window_left({"usedPct": 90, "resetsAt": 500}, now),
                         {"leftPct": 100.0, "resetsAt": None, "hasReset": True})

    def swap_run(self, stdout):
        return mock.patch.object(self.cs.subprocess, "run", return_value=mock.Mock(returncode=0, stdout=stdout, stderr=""))

    def test_swap_output_is_read_per_organization(self):
        output = "update available\n" + json.dumps({"accounts": [
            {"organizationUuid": "org-1", "organizationName": "Team", "plan": {"label": "Team"},
             "usage": {"fiveHour": {"pct": 10}, "sevenDay": {"pct": 50}}},
            {"usage": None},
        ]})
        with mock.patch.object(self.cs.shutil, "which", return_value="/bin/claude-swap"), self.swap_run(output):
            fetched = self.cs.fetch_swap_quotas()
        self.assertIsNone(fetched["error"])
        self.assertEqual(list(fetched["organizations"]), ["org-1"])
        self.assertEqual(fetched["organizations"]["org-1"]["sevenDay"]["usedPct"], 50.0)

    def test_swap_garbage_and_timeouts_are_errors(self):
        with mock.patch.object(self.cs.shutil, "which", return_value="/bin/claude-swap"):
            with self.swap_run("nope"):
                self.assertTrue(self.cs.fetch_swap_quotas()["error"])
            with mock.patch.object(self.cs.subprocess, "run", side_effect=self.cs.subprocess.TimeoutExpired("x", 1)):
                self.assertTrue(self.cs.fetch_swap_quotas()["error"])
        with mock.patch.object(self.cs.shutil, "which", return_value=None):
            self.assertIsNone(self.cs.fetch_swap_quotas())

    def test_failed_swap_refresh_keeps_last_good_numbers(self):
        good = {"error": None, "organizations": {"org-1": {"fiveHour": {"usedPct": 10.0}}}, "fetchedAt": 5.0}
        with mock.patch.object(self.cs, "fetch_swap_quotas", return_value=good):
            self.cs.refresh_swap_cache()
        with mock.patch.object(self.cs, "fetch_swap_quotas", return_value={"error": "boom"}):
            self.cs.refresh_swap_cache()
        cache = json.loads(self.cs.QUOTA_CACHE.read_text())
        self.assertEqual((cache["organizations"], cache["fetchedAt"], cache["error"]), (good["organizations"], 5.0, "boom"))

    def test_recorded_usage_is_per_account_and_org(self):
        limits = {"five_hour": {"used_percentage": 25, "resets_at": 4102444800},
                  "seven_day": {"used_percentage": 60, "resets_at": "2100-01-01T00:00:00Z"}}
        self.cs.record_usage(limits, "acct-1", "org-1")
        self.cs.record_usage({}, "acct-2", "org-2")  # no limits: nothing recorded
        self.cs.record_usage(limits, None, "org-3")  # unknown account: nothing recorded
        usage = self.cs.load_usage()
        self.assertEqual(list(usage), ["acct-1"])
        self.assertEqual(usage["acct-1"]["org-1"]["sevenDay"], {"usedPct": 60.0, "resetsAt": 4102444800.0})

    def test_session_identity_prefers_desktop_environment(self):
        self.cs.CLAUDE_CLI_CONFIG.write_text(json.dumps({"oauthAccount": {"accountUuid": "cli", "organizationUuid": "cli-org"}}))
        with mock.patch.dict(os.environ, {"CLAUDE_CODE_ACCOUNT_UUID": "desk", "CLAUDE_CODE_ORGANIZATION_UUID": "desk-org"}):
            self.assertEqual(self.cs.session_identity(), ("desk", "desk-org"))
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertEqual(self.cs.session_identity(), ("cli", "cli-org"))

    def test_combined_quotas_prefers_the_newest_reading(self):
        self.folder("acct-1", "org-1")
        self.folder("acct-1", "org-2")
        self.cs.USAGE_FILE.parent.mkdir(parents=True, exist_ok=True)
        self.cs.USAGE_FILE.write_text(json.dumps({"acct-1": {"org-1": {
            "fiveHour": {"usedPct": 40.0, "resetsAt": None}, "sevenDay": None, "recordedAt": 100.0}}}))
        self.cs.QUOTA_CACHE.write_text(json.dumps({"fetchedAt": 50.0, "organizations": {
            "org-1": {"name": "Team", "fiveHour": {"usedPct": 90.0, "resetsAt": None}},
            "org-2": {"name": "Other", "fiveHour": None, "sevenDay": None},  # no data: hidden
        }}))
        entries = self.cs.combined_quotas()["accounts"]["acct-1"]
        self.assertEqual([(e["organization"], e["source"], e["fiveHour"]["leftPct"]) for e in entries],
                         [("Team", "claude-code", 60.0)])

    def test_track_usage_keeps_and_restores_an_existing_status_line(self):
        own = {"type": "command", "command": "my-status-line"}
        self.cs.CLAUDE_SETTINGS.parent.mkdir(parents=True)
        self.cs.CLAUDE_SETTINGS.write_text(json.dumps({"statusLine": own, "theme": "dark"}))
        with mock.patch("builtins.print"):
            self.cs.command_track_usage(argparse.Namespace(off=False))
            self.assertTrue(self.cs.usage_tracking_enabled())
            self.cs.command_track_usage(argparse.Namespace(off=False))  # twice must not lose the original
            self.assertEqual(self.cs.load_state()["originalStatusLine"], own)
            self.cs.command_track_usage(argparse.Namespace(off=True))
        self.assertEqual(json.loads(self.cs.CLAUDE_SETTINGS.read_text()), {"statusLine": own, "theme": "dark"})

    def test_track_usage_off_removes_status_line_it_added(self):
        with mock.patch("builtins.print"):
            self.cs.command_track_usage(argparse.Namespace(off=False))
            self.cs.command_track_usage(argparse.Namespace(off=True))
        self.assertEqual(json.loads(self.cs.CLAUDE_SETTINGS.read_text()), {})


class LockTests(SandboxTestCase):
    def test_lock_times_out_while_another_holder_exists(self):
        self.cs.STATE_DIR.mkdir(parents=True)
        other = open(self.cs.LOCK_FILE, "w")
        fcntl.flock(other, fcntl.LOCK_EX)
        try:
            started = time.time()
            self.assertFalse(self.cs.acquire_state_lock(timeout_seconds=0.5))
            self.assertLess(time.time() - started, 2)
        finally:
            other.close()
        self.assertTrue(self.cs.acquire_state_lock(timeout_seconds=0))


if __name__ == "__main__":
    unittest.main()
