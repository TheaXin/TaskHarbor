"""All tests run against fixtures. No live tasks or macOS notifications are used."""

import datetime as dt
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import Mock, patch

import watch


def read(path):
    return json.loads(path.read_text())


class MonitorTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        codex = self.root / "codex"
        (codex / "sqlite").mkdir(parents=True)
        for key, value in (("BASE", self.root), ("C", codex)):
            changed = patch.object(watch, key, value)
            changed.start()
            self.addCleanup(changed.stop)
        self.db = sqlite3.connect(codex / "sqlite/codex.db")
        self.addCleanup(self.db.close)
        self.db.executescript("""
            CREATE TABLE automations(
                id, name, kind, target_thread_id, rrule, last_run_at, created_at, status
            );
            CREATE TABLE automation_runs(automation_id, created_at, status, thread_id);
            INSERT INTO automations VALUES(
                'demo','例行检查','cron','thread','FREQ=DAILY;BYHOUR=8;BYMINUTE=0',NULL,1,'ACTIVE'
            );
        """)
        self.at = int(dt.datetime.combine(dt.date.today(), dt.time(8)).timestamp())
        self.send = Mock()
        self.status = self.root / "status.json"
        self.feed = self.root / "feed.json"
        self.options = self.root / "settings.json"
        self.tick(-600)

    def tick(self, offset):
        return watch.check(self.at + offset, self.send)

    def insert(self, status, run="private-id", offset=1):
        self.db.execute(
            "INSERT INTO automation_runs VALUES ('demo',?,?,?)",
            ((self.at + offset) * 1000, status, run)
        )
        self.db.commit()

    def test_refresh_is_read_only_except_feed(self):
        initial = self.status.read_bytes()
        self.insert("FAILED")
        result = watch.check(self.at + 600)
        self.assertEqual(self.status.read_bytes(), initial)
        self.assertEqual(self.feed.stat().st_mode & 0o777, 0o600)
        self.assertEqual(read(self.feed), result)
        self.assertEqual(len(result["events"]), 1)
        self.assertEqual(self.tick(600)["events"], result["events"])
        self.send.assert_called_once()

    def test_old_status_and_repeat_alert(self):
        state = watch.fresh(self.at - 1200)
        state["probe"] = {"identified": 2}
        state["seen"]["codex/demo/private-id@" + str(self.at)] = "failure"
        self.status.write_text(json.dumps(state))
        self.insert("FAILED")
        self.assertEqual(self.tick(0)["events"][0]["severity"], "failure")
        self.assertEqual(read(self.status)["probe"], state["probe"])
        self.send.assert_not_called()

    def test_start_after_due_never_backfills(self):
        self.status.unlink()
        self.insert("FAILED")
        self.assertFalse(self.tick(100)["events"])
        self.send.assert_not_called()

    def test_pending_then_failure(self):
        for t in range(0, 3600, 600):
            self.assertFalse(self.tick(t)["events"])
        event = self.tick(3600)["events"][0]
        self.assertEqual(event["severity"], "pending")
        self.assertEqual(self.tick(4200)["events"], [event])
        self.insert("FAILED", offset=4200)
        confirmed = self.tick(4800)["events"]
        self.assertEqual(len(confirmed), 1)
        self.assertEqual(confirmed[0]["severity"], "failure")
        self.assertNotEqual(confirmed[0]["id"], event["id"])
        self.assertNotIn("private-id", self.feed.read_text())
        self.assertNotIn(str(self.root), self.feed.read_text())
        self.assertEqual(self.send.call_count, 2)

    def test_pending_cleared_on_success(self):
        for t in range(0, 3600, 600):
            self.tick(t)
        self.assertEqual(len(self.tick(3600)["events"]), 1)
        self.insert("NO_UPDATE", offset=3700)
        self.assertFalse(self.tick(4200)["events"])
        self.send.assert_called_once()

    def test_sleep_and_running(self):
        self.assertFalse(self.tick(8000)["events"])
        self.assertFalse(self.tick(8900)["events"])
        self.insert("RUNNING", offset=9000)
        current = self.tick(9800)
        self.assertFalse(current["events"])
        self.assertEqual([i["source"] for i in current["running"]], ["Codex"])
        self.send.assert_not_called()

    def test_retry_pause_and_expiration(self):
        self.insert("FAILED")
        events = self.tick(10)["events"]
        self.insert("SUCCESS", "second", 20)
        self.assertEqual(events, self.tick(30)["events"])
        self.db.execute("UPDATE automations SET status='PAUSED'")
        self.db.commit()
        after = self.tick(600)
        self.assertEqual(after["monitored"], 0)
        self.assertEqual(after["events"], events)
        self.assertFalse(self.tick(32 * watch.DAY)["events"])
        self.send.assert_called_once()

    def test_notification_unavailable(self):
        self.insert("FAILED")
        self.send.side_effect = OSError("simulation")
        with self.assertRaises(OSError):
            self.tick(200)
        events = read(self.feed)["events"]
        self.assertEqual(events[0]["severity"], "failure")
        self.assertFalse(read(self.status)["seen"])
        self.send.side_effect = None
        self.assertEqual(self.tick(600)["events"], events)
        self.tick(1200)
        self.assertEqual(self.send.call_count, 2)

    def test_submitted_daily_still_visible(self):
        self.options.write_text(json.dumps({
            "daily_dir": str(self.root), "daily_since": str(dt.date.today())
        }))
        for job in ("desktop", "disk"):
            (self.root / (job + ".json")).write_text(json.dumps({
                "last": str(dt.date.today()), "status": "error" if job == "desktop" else "cutover",
                "notice": "submitted", "error": "private-text"
            }))
        feed = self.tick(7 * 3600)
        self.assertEqual(feed["monitored"], 3)
        self.assertEqual(len(feed["events"]), 1)
        self.assertEqual(feed["events"][0]["source"], "Mac")
        self.assertNotIn("private-text", self.feed.read_text())
        self.send.assert_not_called()

    def test_invalid_settings(self):
        self.options.write_text("not JSON")
        self.assertTrue(self.tick(600)["issues"])
        self.assertTrue(self.tick(1200)["issues"])
        self.send.assert_called_once()

    def test_partial_outage_only_keeps_affected_pending(self):
        self.options.write_text(json.dumps({"daily_dir": str(self.root)}))
        for job in ("desktop", "disk"):
            (self.root / (job + ".json")).write_text(json.dumps({"last": "unused"}))
        for t in range(0, 3600, 600):
            self.tick(t)
        self.assertEqual(len(self.tick(3600)["events"]), 2)
        self.insert("FAILED", offset=3700)
        (self.root / "desktop.json").write_text("incomplete")
        feed = self.tick(4200)
        self.assertTrue(feed["issues"])
        self.assertEqual(
            {(x["source"], x["severity"]) for x in feed["events"]},
            {("Mac", "pending"), ("Codex", "failure")}
        )

    def test_heartbeat_and_status_only(self):
        self.db.execute("UPDATE automations SET kind='heartbeat'")
        self.db.commit()
        with sqlite3.connect(watch.C / "thread_history_1.sqlite") as history:
            history.executescript("""
                CREATE TABLE thread_turns(thread_id, turn_id, status, started_at, rollout_byte_offset,
                    rollout_end_byte_offset, final_agent_item_id, first_user_item_id);
                CREATE TABLE thread_items(thread_id, turn_id, item_id, item_type, item_json);
            """)
            history.execute(
                "INSERT INTO thread_turns VALUES ('thread','example','completed',?,0,NULL,'final',NULL)",
                (self.at + 1,)
            )
            history.execute(
                "INSERT INTO thread_items VALUES ('thread','example','final','agentMessage',?)",
                (json.dumps({"text": "锁屏无法完成 private message"}),)
            )
        history.close()
        path = watch.C / "fixture.jsonl"
        attribution = {"turn_trigger": "automation_heartbeat_scheduled"}
        payloads = [
            dict(turn_id="example", turn_attribution=attribution),
            dict(type="function_call_output", output="<heartbeat><automation_id>demo</automation_id>"),
        ]
        path.write_text("".join(json.dumps(dict(payload=p)) + "\n" for p in payloads))
        with sqlite3.connect(watch.C / "state_5.sqlite") as db:
            db.execute("CREATE TABLE threads(id, rollout_path)")
            db.execute("INSERT INTO threads VALUES ('thread', ?)", (str(path),))
        db.close()
        self.options.write_text(json.dumps({"status_only": ["demo"]}))
        self.assertFalse(self.tick(5)["events"])
        self.options.write_text(json.dumps({"hints": {"例行": "打开本机记录核对"}}))
        event = self.tick(600)["events"][0]
        self.assertEqual(event["reason"], "因锁屏未完成")
        self.assertEqual(event["action"], "解锁后打开本机记录核对")
        self.assertNotIn("private message", self.feed.read_text())

    def test_required_settings_fail_closed(self):
        (self.root / "settings.required").touch()
        valid = {
            "daily_dir": str(self.root),
            "daily_since": dt.date.today().isoformat(),
            "status_only": ["demo"],
            "failure_phrases": ["未读到报告"]
        }
        with patch.object(watch, "collect") as collect:
            self.assertTrue(self.tick(0)["issues"])
            for missing in valid:
                bad = dict(valid)
                del bad[missing]
                self.options.write_text(json.dumps(bad))
                self.assertTrue(self.tick(1)["issues"])
            for key, value in (
                ("status_only", [" "]), ("failure_phrases", []), ("status_only", ""),
                ("daily_dir", "relative"), ("daily_since", "invalid")
            ):
                self.options.write_text(json.dumps(dict(valid, **{key: value})))
                self.assertTrue(self.tick(2)["issues"])
            collect.assert_not_called()
        self.options.write_text(json.dumps(valid))
        self.assertEqual(watch.settings(), valid)

    def test_optional_phrase(self):
        text = "无法读取测试日志"
        self.assertEqual(watch.result("completed", text), "ok")
        self.assertEqual(watch.result("completed", text, [text]), "回执报告未完成")
        for prefix in ["上一轮", "没有出现", "如果"]:
            self.assertEqual(watch.result("completed", prefix + text, [text]), "ok")

    def test_old_pending_survives_schedule_disappearance_without_banner(self):
        for t in range(0, 3600, 600):
            self.tick(t)
        first = self.tick(3600)["events"][0]
        for sql in (
            "UPDATE automations SET rrule='FREQ=DAILY;BYHOUR=9;BYMINUTE=0'",
            "UPDATE automations SET status='PAUSED'",
            "DELETE FROM automations"
        ):
            self.db.execute(sql)
            self.db.commit()
            event = self.tick(4200)["events"][0]
            self.assertEqual(event["id"], first["id"])
            self.assertEqual(event["reason"], "原排程已变更，待核对")
        self.assertFalse(self.tick(32 * watch.DAY)["events"])
        self.send.assert_called_once()

    def future(self, days, hour):
        date = dt.date.today() + dt.timedelta(days=days)
        return int(dt.datetime.combine(date, dt.time(hour)).timestamp())

    def test_upcoming_fallback_no_extra_columns_and_early_dispatch(self):
        self.assertEqual(read(self.feed)["upcoming"], [
            dict(source="Codex", title="例行检查", scheduledAt=self.at)
        ])
        self.insert("RUNNING", offset=-300)
        self.assertEqual(self.tick(-240)["upcoming"][0]["scheduledAt"], self.future(1, 8))
        self.assertEqual(self.tick(0)["upcoming"][0]["scheduledAt"], self.future(1, 8))
        self.send.assert_not_called()

    def test_upcoming_prefers_nominal_and_skips_dispatched(self):
        self.db.execute("ALTER TABLE automations ADD COLUMN next_run_at")
        self.db.execute("ALTER TABLE automations ADD COLUMN next_run_nominal_at")
        self.db.execute(
            "UPDATE automations SET next_run_at=?, next_run_nominal_at=?",
            ((self.at + 45) * 1000, self.at * 1000)
        )
        self.db.commit()
        self.assertEqual(self.tick(-550)["upcoming"][0]["scheduledAt"], self.at)
        self.db.execute("UPDATE automations SET next_run_nominal_at=NULL")
        self.db.commit()
        self.assertEqual(self.tick(-500)["upcoming"][0]["scheduledAt"], self.at + 45)
        self.db.execute("UPDATE automations SET last_run_at=?", ((self.at - 450) * 1000,))
        self.db.commit()
        self.assertEqual(self.tick(-400)["upcoming"][0]["scheduledAt"], self.future(1, 8))
        self.send.assert_not_called()

    def test_upcoming_duplicates_sorting_and_limit(self):
        self.db.execute("ALTER TABLE automations ADD COLUMN next_run_nominal_at")
        self.db.execute("UPDATE automations SET status='PAUSED'")
        for i in range(15):
            self.db.execute(
                """INSERT INTO automations
                   SELECT ?, name, kind, target_thread_id, rrule, last_run_at, created_at,
                          'ACTIVE', ? FROM automations WHERE id='demo'""",
                (str(i), (self.at + 3600 * (1 + i // 2)) * 1000)
            )
        self.db.commit()
        upcoming = self.tick(-300)["upcoming"]
        self.assertEqual(len(upcoming), 12)
        self.assertEqual([item["scheduledAt"] for item in upcoming],
                         [self.at + 3600 * (1 + i // 2) for i in range(12)])
        self.assertEqual(upcoming[0], upcoming[1])
        self.assertEqual(set(upcoming[0]), {"source", "title", "scheduledAt"})

    def test_intermediate_preview_is_not_a_receipt(self):
        at = int(dt.datetime.combine(dt.date.today(), dt.time(8)).timestamp())
        log = self.root/"desktop.jsonl"
        preview = dict(at=dt.datetime.fromtimestamp(at).isoformat(), preview={"desktop":1})
        marker = dict(last=str(dt.date.today()),status="started")
        log.write_text(json.dumps(preview)+"\n")
        for status, expected in [("started","running"),("ok","ok"),("error","执行中断或失败")]:
            marker["status"] = status
            (self.root/"desktop.json").write_text(json.dumps(marker))
            rows = list(watch.daily({"daily_dir":str(self.root)}, "desktop", 8, "桌面整理", at-60, at+5))
            self.assertEqual(rows[0][3],expected)
        log.write_text(json.dumps(dict(malformed=True))+"\n")
        with self.assertRaises(KeyError):
            list(watch.daily({"daily_dir":str(self.root)}, "desktop", 8, "桌面整理", at-60, at+5))

    def test_daily_schedule_not_required_to_read_failures(self):
        import plistlib
        from unittest.mock import patch
        label = "local.fixture"
        config = {"daily_dir":str(self.root),"daily_labels":{"desktop":label}}
        today = dt.date.today()
        at = int(dt.datetime.combine(today, dt.time(hour=8)).timestamp())
        (self.root / "desktop.json").write_text(json.dumps({"last":str(today),"status":"error"}))
        with patch.object(Path,"home",return_value=self.root):
            folder = self.root / "Library/LaunchAgents"
            folder.mkdir(parents=True,exist_ok=True)
            file = folder / (label + ".plist")
            for enabled in (False,True):
                file.write_bytes(plistlib.dumps(dict(Label=label, Disabled=not enabled,
                                                     StartCalendarInterval={"Hour":8})))
                upcoming = []
                rows = list(watch.daily(config, "desktop", 8, "桌面整理", at-1, at+60, upcoming))
                self.assertEqual(len(upcoming), int(enabled))
                self.assertEqual(rows[0][3],"执行中断或失败")

    def test_upcoming_daily_cutover_and_receipts(self):
        self.options.write_text(json.dumps({
            "daily_dir": str(self.root), "daily_since": str(dt.date.today())
        }))
        for job in ("desktop", "disk"):
            (self.root / (job + ".json")).write_text(json.dumps({
                "last": str(dt.date.today()), "status": "cutover" if job == "disk" else "started"
            }))
        daily = [r for r in self.tick(-400)["upcoming"] if r["source"] == "Mac"]
        self.assertEqual([r["scheduledAt"] for r in daily], [self.future(1, 8), self.future(1, 14)])
        self.options.write_text(json.dumps({
            "daily_dir": str(self.root),
            "daily_since": str(dt.date.today() + dt.timedelta(days=10))
        }))
        daily = [r for r in self.tick(-300)["upcoming"] if r["source"] == "Mac"]
        self.assertEqual([r["scheduledAt"] for r in daily], [self.future(10, 8), self.future(10, 14)])
        self.send.assert_not_called()

    def test_message_classification(self):
        for msg in ["未发现加载失败", "检查失败0项", "上次失败，本轮没有变化", "锁屏后解锁后已完成"]:
            self.assertEqual(watch.result("completed", msg), "ok")
        self.assertEqual(watch.result("completed", "因锁屏无法访问"), "因锁屏未完成")
        self.assertEqual(watch.result("completed", "加载失败"), "加载失败")


if __name__ == "__main__":
    unittest.main()
