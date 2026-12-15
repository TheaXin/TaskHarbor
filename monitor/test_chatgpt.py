"""Offline fixtures for the optional ChatGPT scheduled-task bridge."""

from datetime import datetime, timezone
import json
import unittest
from unittest.mock import Mock, patch

import chatgpt


START = 1_700_000_000
DUE = START + 600
NEXT = DUE + 86400


def iso(at):
    return datetime.fromtimestamp(at, timezone.utc).isoformat() if at else None


def task(key="example", status="active", due=DUE, mode="exact_schedule", runs=()):
    history = [
        dict(scheduled_for=iso(at), recorded_status=value, id="private-run-id")
        for at, value in runs
    ]
    return dict(
        id=key, title="例行整理", is_enabled=status == "active",
        schedule_status=status, timing_mode=mode, next_run_time=iso(due),
        prompt="private-instructions", conversation_id="private-conversation",
        url="https://example.invalid/private-link",
        run_details=dict(
            run_history=dict(runs=history),
            last_run=history[0] if history else None,
            latest_result=dict(content_text="private-body")
        )
    )


class ChatGPTTests(unittest.TestCase):
    def setUp(self):
        self.state = dict(grace=0, seen={})
        self.lookups = []
        guard = patch.object(chatgpt.socket, "socket", side_effect=AssertionError("offline"))
        self.process = guard.start()
        self.addCleanup(guard.stop)
        self.addCleanup(self.process.assert_not_called)

    def scan(self, now, *tasks, fetch=None):
        def peek(args):
            if not args:
                return dict(automations=list(tasks))
            self.assertTrue(args["include_recent_runs"])
            key = args["jawbone_id"]
            self.lookups.append(key)
            return dict(automations=[t for t in tasks if t["id"] == key])

        def fixture(cli, prior, directory):
            return chatgpt.read_tasks(peek, prior)

        self.feed = dict(monitored=2, events=[], upcoming=[], issues=[])
        self.alerts = {}
        chatgpt.merge(self.state, self.feed, self.alerts, now, None, None, fetch=fetch or fixture)
        # The actual local sender records successful deliveries after merge.
        for token, event in self.alerts.items():
            self.state["seen"][token] = event["severity"]
        return self.feed["events"]

    def test_live_only(self):
        self.scan(START, task())
        self.scan(DUE+10, task(due=NEXT,runs=[(DUE,"in_progress")]))
        self.assertEqual(self.feed["running"][0]["source"],"ChatGPT")
        self.scan(DUE+20, task(due=NEXT,runs=[(DUE,"completed")]))
        self.assertFalse(self.feed.get("running"))

    def test_inventory_excludes_paused_finished_and_disabled(self):
        disabled = task("disabled")
        disabled["is_enabled"] = False
        self.scan(START, task("paused", "paused"), task("old", "finished"), disabled,
                  task("enabled"), task("watch", mode="condition_watch"),
                  task("flex", due=NEXT, mode="flexible_schedule"))
        self.assertEqual(self.lookups, ["enabled", "watch", "flex"])
        self.assertEqual(self.feed["chatgpt"]["active"], 3)
        self.assertEqual(self.feed["monitored"], 5)
        self.assertEqual(
            [(x["scheduledAt"], x["approximate"]) for x in self.feed["upcoming"]],
            [(DUE, False), (NEXT, True)]
        )

    def test_finished_once_checks_last_observed_run(self):
        self.scan(START, task())
        finished = task(status="finished", due=None, runs=[(DUE, "failed")])
        events = self.scan(DUE + 60, finished)
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0]["severity"], "failure")
        self.assertEqual(self.feed["chatgpt"]["active"], 0)
        self.assertEqual(self.feed["monitored"], 2)
        self.assertFalse(self.feed["upcoming"])
        self.assertEqual(self.lookups, ["example", "example"])

    def test_paused_task_has_no_late_missing_alert(self):
        self.scan(START, task())
        self.assertFalse(self.scan(DUE + 7200, task(status="paused")))
        self.assertEqual(self.feed["chatgpt"]["active"], 0)
        self.assertFalse(self.alerts)
        self.assertEqual(self.lookups, ["example"])

    def test_duplicate_failure_and_redaction(self):
        self.scan(START, task("private-job"))
        entry = task("private-job", due=NEXT, runs=[(DUE, "failed"), (START - 1, "failed")])
        first = self.scan(DUE + 1, entry)
        self.assertEqual(len(first), 1)
        self.assertEqual(len(self.alerts), 1)
        self.assertNotIn("private-", json.dumps([self.feed, self.state, self.alerts]))
        self.assertEqual(self.scan(DUE + 601, entry), first)
        self.assertFalse(self.alerts)

    def test_missing_waits_then_clears_with_no_update(self):
        self.scan(START, task())
        self.assertFalse(self.scan(DUE + 3599, task(due=NEXT)))
        waiting = self.scan(DUE + 3600, task(due=NEXT))
        self.assertEqual(waiting[0]["severity"], "pending")
        self.assertEqual(waiting[0]["scheduledAt"], DUE)
        self.assertFalse(self.scan(DUE + 4200, task(due=NEXT, runs=[(DUE, "no_update")])))
        self.assertFalse(self.alerts)

    def test_sleep_grace_then_confirmed_failure(self):
        self.scan(START, task())
        self.state["grace"] = DUE + 7200
        self.assertFalse(self.scan(DUE + 5400, task(due=NEXT)))
        self.assertEqual(self.scan(DUE + 7200, task(due=NEXT))[0]["severity"], "pending")
        confirmed = self.scan(DUE + 7800, task(due=NEXT, runs=[(DUE, "failed")]))
        self.assertEqual([x["severity"] for x in confirmed], ["failure"])
        self.assertEqual(len(self.alerts), 1)

    def test_late_start_clears_missing(self):
        self.scan(START, task())
        self.assertEqual(self.scan(DUE+3660, task(due=NEXT))[0]["severity"], "pending")
        running = task(due=NEXT, runs=[(DUE, "in_progress")])
        self.assertFalse(self.scan(DUE+3900, running))

    def test_idle_cache_and_discovery(self):
        self.scan(START)
        self.scan(START+600, fetch=Mock(side_effect=AssertionError("unexpected lookup")))
        self.assertEqual(self.feed["chatgpt"]["checkedAt"], START)
        self.assertEqual(self.feed["chatgpt"]["mode"], "live")
        self.scan(START+3601,task(due=NEXT))
        self.assertEqual(self.feed["chatgpt"]["active"], 1)

    def test_unsubmitted_failure_survives_timeout(self):
        self.scan(START,task())
        self.scan(DUE + 60,task(due=NEXT, runs=[(DUE,"failed")]))
        self.state["seen"].clear()
        self.scan(DUE + 660,fetch=Mock(side_effect=TimeoutError()))
        self.assertEqual(len(self.alerts), 1)
        self.scan(DUE + 1260,fetch=Mock(side_effect=TimeoutError()))
        self.assertFalse(self.alerts)

    def test_finished_can_have_late_receipt(self):
        self.scan(START,task())
        self.scan(DUE+60,task(status="finished",due=None,runs=[(DUE,"in_progress")]))
        self.assertFalse(self.feed["upcoming"])
        self.assertFalse(self.feed["chatgpt"]["active"])
        events = self.scan(DUE+660,task(status="finished",due=None,runs=[(DUE,"failed")]))
        self.assertEqual(events[0]["severity"], "failure")
        self.assertFalse(self.state["chatgpt"]["ending"])

    def test_running_then_completed(self):
        self.scan(START, task())
        running = task(due=NEXT, runs=[(DUE, "in_progress")])
        self.assertFalse(self.scan(DUE + 21599, running))
        self.assertEqual(self.scan(DUE + 21600, running)[0]["severity"], "pending")
        self.assertFalse(self.scan(DUE + 22200, task(due=NEXT, runs=[(DUE, "completed")])))

    def test_timeout_preserves_local_and_known_failures(self):
        self.scan(START, task())
        first = self.scan(DUE + 10, task(due=NEXT, runs=[(DUE, "failed")]))
        local = dict(source="Mac", scheduledAt=DUE - 100)
        feed = dict(monitored=2, events=[local], upcoming=[local], issues=["本地读取受阻"])
        alerts = {"local": local}
        chatgpt.merge(self.state, feed, alerts, DUE + 610, None, None,
                      fetch=Mock(side_effect=TimeoutError("private-error")))
        self.assertEqual(feed["chatgpt"]["mode"], "offline")
        self.assertEqual(feed["chatgpt"]["checkedAt"], DUE + 10)
        self.assertEqual(feed["issues"], ["本地读取受阻"])
        self.assertEqual(feed["events"], first + [local])
        self.assertEqual(feed["upcoming"], [local])
        self.assertEqual(alerts, {"local": local})
        self.assertNotIn("private-error", json.dumps(feed))

    def test_incomplete_inventory_or_receipts_raise(self):
        with self.assertRaises(ValueError):
            chatgpt.read_tasks(lambda _: dict(automations=[], cursor="more"), {})
        entry = task()
        entry["last_run_time"] = iso(DUE)
        with self.assertRaises(ValueError):
            chatgpt.read_tasks(lambda _: dict(automations=[entry]), {})


if __name__ == "__main__":
    unittest.main()
