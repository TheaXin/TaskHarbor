"""Installer checks with a temporary home and a simulated launchd."""
from contextlib import ExitStack
from pathlib import Path
import json
import sqlite3
import subprocess
import tempfile
import time
import unittest
from unittest.mock import patch

import install


class InstallerTests(unittest.TestCase):
    def setUp(self):
        scope = ExitStack()
        self.addCleanup(scope.close)
        home = Path(scope.enter_context(tempfile.TemporaryDirectory()))
        data = home / "data"
        self.monitor = data / "monitor"
        self.agent = home / "launch" / "example.plist"
        scope.enter_context(patch.multiple(
            install, HOME=home, DATA=data, MONITOR=self.monitor, AGENT=self.agent
        ))
        scope.enter_context(patch.object(Path, "home", return_value=home))
        self.running = False
        self.calls = []
        self.behavior = "healthy"
        scope.enter_context(patch.object(subprocess, "run", self.simulate))
        self.output = scope.enter_context(patch("builtins.print"))
        db_path = home / ".codex/sqlite/codex.db"
        db_path.parent.mkdir(parents=True)
        self.db = sqlite3.connect(db_path)
        scope.callback(self.db.close)
        self.db.executescript("""
            CREATE TABLE automations(
                id, name, kind, target_thread_id, rrule, last_run_at, created_at, status
            );
            CREATE TABLE automation_runs(automation_id, created_at, status, thread_id);
            INSERT INTO automations VALUES(
                'fixture','private-title','cron','thread','FREQ=DAILY;BYHOUR=8;BYMINUTE=0',NULL,1,'ACTIVE'
            );
        """)

    def simulate(self, cmd, **kwargs):
        self.assertEqual(cmd[0], "/bin/launchctl")
        self.calls.append(cmd[1])
        if cmd[1] == "print":
            return subprocess.CompletedProcess(cmd, int(not self.running), "last exit code = 0")
        if cmd[1] == "bootstrap":
            if self.behavior == "bootstrap_error":
                raise subprocess.CalledProcessError(1, cmd)
            self.running = True
            if self.behavior != "stale":
                stamp = int(time.time())
                errors = {"Codex": "error"} if self.behavior == "errors" else {}
                (self.monitor / "status.json").write_text(json.dumps({
                    "last": stamp, "errors": errors
                }))
                (self.monitor / "feed.json").write_text(json.dumps({
                    "version": 1, "updatedAt": stamp, "issues": []
                }))
        elif cmd[1] == "bootout":
            self.running = False
        else:
            self.fail("unexpected operation")
        return subprocess.CompletedProcess(cmd, 0)

    def test_success_requires_fresh_receipts(self):
        install.enable()
        self.assertEqual(self.calls, ["print", "bootstrap", "print"])
        self.assertTrue(self.running)
        self.output.assert_called_once()
        self.assertNotIn("private-title", str(self.output.call_args))

    def test_weekly_preflight_needs_receipt_schema_before_bootstrap(self):
        self.db.execute("DROP TABLE automation_runs")
        self.db.commit()
        with self.assertRaises(SystemExit):
            install.enable()
        self.assertFalse(self.agent.exists())
        self.assertFalse((self.monitor / "feed.json").exists())
        self.assertNotIn("bootstrap", self.calls)
        self.output.assert_not_called()

    def test_stale_status_rolls_back_without_deleting_user_data(self):
        self.behavior = "stale"
        self.monitor.mkdir(parents=True)
        state = self.monitor / "status.json"
        state.write_text('{"existing":true}')
        with self.assertRaises(SystemExit):
            install.enable()
        self.assertFalse(self.running)
        self.assertFalse(self.agent.exists())
        self.assertTrue(list(self.monitor.glob("*.disabled")))
        self.assertEqual(state.read_text(), '{"existing":true}')
        self.output.assert_not_called()

    def test_failed_bootstrap_retires_only_new_plist(self):
        self.behavior = "bootstrap_error"
        with self.assertRaises(subprocess.CalledProcessError):
            install.enable()
        self.assertFalse(self.agent.exists())
        self.assertNotIn("bootout", self.calls)
        self.output.assert_not_called()

    def test_tick_read_errors_roll_back(self):
        self.behavior = "errors"
        with self.assertRaises(SystemExit):
            install.enable()
        self.assertIn("bootout", self.calls)
        self.assertFalse(self.agent.exists())
        self.output.assert_not_called()

    def test_existing_agent_never_overwritten(self):
        self.agent.parent.mkdir()
        self.agent.write_text("existing")
        with self.assertRaises(SystemExit):
            install.enable()
        self.assertEqual(self.agent.read_text(), "existing")
        self.assertNotIn("bootstrap", self.calls)
        self.assertNotIn("bootout", self.calls)


if __name__ == "__main__":
    unittest.main()
