"""Local schedule monitor for TaskHarbor. Python 3.9+, standard library only."""

import contextlib
import datetime as dt
import fcntl
import hashlib
import json
import os
import plistlib
from pathlib import Path
import re
import runpy
import sqlite3
import subprocess
import sys
import tempfile
import time

BASE = Path(__file__).resolve().parent
C = Path.home() / ".codex"
DAY = 86400
WEEK = "MO TU WE TH FR SA SU".split()


def settings():
    path = BASE / "settings.json"
    required = (BASE / "settings.required").exists()
    options = json.loads(path.read_text()) if required or path.exists() else {}
    if not isinstance(options, dict):
        raise ValueError("settings")
    for name in ("status_only", "failure_phrases"):
        values = options.get(name, [])
        if not isinstance(values, list) or (required and not values) or any(
            not isinstance(x, str) or not x or x.strip() != x for x in values
        ):
            raise ValueError(name)
    if required and not all(k in options for k in ("daily_dir", "daily_since")):
        raise ValueError("daily settings")
    hints = options.get("hints", {})
    if not isinstance(hints, dict) or any(
        not k.strip() or not isinstance(v, str) or not v.strip() for k, v in hints.items()
    ):
        raise ValueError("hints")
    if "daily_dir" in options:
        folder = Path(options["daily_dir"])
        if not folder.is_absolute() or (required and not folder.is_dir()):
            raise ValueError("daily_dir")
        if "daily_since" in options:
            dt.date.fromisoformat(options["daily_since"])
    return options


def ro(path):
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=3)
    db.row_factory = sqlite3.Row
    db.execute("pragma query_only=on")
    return contextlib.closing(db)


def slots(rule, start, now):
    """Daily and weekly wall-clock schedules, including early dispatch jitter."""
    fields = dict(x.split("=", 1) for x in rule.removeprefix("RRULE:").split(";"))
    if (
        set(fields) - set("FREQ BYDAY BYHOUR BYMINUTE BYSECOND INTERVAL".split())
        or fields.get("INTERVAL", "1") != "1"
        or fields["FREQ"] not in ("DAILY", "WEEKLY")
        or (fields["FREQ"] == "WEEKLY" and "BYDAY" not in fields)
    ):
        raise ValueError("unsupported schedule")
    days = [WEEK.index(x) for x in fields.get("BYDAY", ",".join(WEEK)).split(",")]
    clock = dt.time(
        int(fields["BYHOUR"]), int(fields["BYMINUTE"]), int(fields.get("BYSECOND", 0))
    )
    day = dt.date.fromtimestamp(max(start, now - 31 * DAY))
    while day <= dt.date.fromtimestamp(now + 900):
        at = int(dt.datetime.combine(day, clock).timestamp())
        if day.weekday() in days and start <= at <= now + 900:
            yield at
        day += dt.timedelta(days=1)


def result(status, msg="", failure_phrases=()):
    """Return a fixed classification, never receipt text."""
    if status in ("started", "inProgress", "RUNNING", "IN_PROGRESS"):
        return "running"
    if status in ("failed", "FAILED", "error", "ERROR", "interrupted", "CANCELLED", "CANCELED"):
        return "执行中断或失败"
    if status == "partial":
        return "部分未完成"
    if status not in ("completed", "ok", "COMPLETED", "SUCCESS", "SUCCEEDED", "NO_UPDATE"):
        return "unknown"
    if re.search(r"(?:解锁后|重试后|随后|现已|最终).{0,10}(?:成功|已完成|恢复正常|已补齐)", msg):
        return "ok"
    msg = re.sub(
        r"(?:上次|此前|历史|之前|昨日|昨天|上周|上一轮|上轮|如果|假如|若|一旦|未出现|没有出现|"
        r"没有发生|没有遇到|未发生|未遇到|没有发现|未发现)[^。！？；\n]*?"
        r"(?=本次|本轮|这次|今天|[。！？；\n]|$)", "", msg
    )
    msg = re.sub(r"(?:没有|未|无)(?:任何)?加载失败", "", msg)
    if re.search(r"锁屏|屏幕.{0,3}锁定|screen (?:is )?locked", msg, re.I) and re.search(
        r"无法|未能|未完成|没能|被阻|中断|阻塞|未执行|blocked|unable", msg, re.I
    ):
        return "因锁屏未完成"
    if re.search(r"加载失败|failed to load|could not load", msg, re.I):
        return "加载失败"
    if any(phrase in msg for phrase in failure_phrases):
        return "回执报告未完成"
    if re.search(
        r"(?:本轮|本次|任务|归档|执行|检查|同步|操作|作业|写入|备份|上传)(?:仍然|仍)?"
        r"(?:未完成|未执行|无法完成|失败(?![：: ]*0)|被阻塞|中断)|"
        r"(?:未能|无法)(?:完成|执行|启动|读取所需|访问所需)|(?:run|task) (?:failed|blocked)",
        msg, re.I
    ):
        return "回执报告未完成"
    return "ok"


def identity(path, row):
    """Distinguish scheduled invocations from messages in the same chat."""
    if row["rollout_byte_offset"] is None:
        return None
    with path.open("rb") as f:
        f.seek(row["rollout_byte_offset"])
        first = f.readline(16384)
        if not first.endswith(b"\n"):
            return None
        event = json.loads(first)["payload"]
        trigger = (event.get("turn_attribution") or {}).get("turn_trigger")
        if event.get("turn_id") != row["turn_id"] or trigger != "automation_heartbeat_scheduled":
            return None
        limit = min(f.tell() + 524288, row["rollout_end_byte_offset"] or f.tell() + 524288)
        while f.tell() < limit:
            line = f.readline(limit - f.tell())
            if not line.endswith(b"\n") or b'"task_started"' in line:
                break
            if b"<automation_id>" in line:
                payload = json.loads(line)["payload"]
                if payload.get("type") == "function_call_output":
                    match = re.match(
                        r"\s*<heartbeat>\s*<automation_id>([^<]+)</automation_id>",
                        payload.get("output", "")
                    )
                    if match:
                        return match[1]
    return ""


def receipts(job, history, index, start, shared, status_only, failure_phrases):
    thread, aid = job["target_thread_id"], job["id"]
    turns = history.execute(
        """SELECT turn_id, status, started_at, rollout_byte_offset,
                  rollout_end_byte_offset, final_agent_item_id
           FROM thread_turns
           WHERE thread_id=? AND started_at>=? AND first_user_item_id IS NULL
           ORDER BY started_at""", (thread, start)
    )
    for row in turns:
        rec = index.execute("SELECT rollout_path FROM threads WHERE id=?", (thread,)).fetchone()
        path = Path(rec[0]).resolve()
        if not path.is_relative_to(C.resolve()) or path.suffix != ".jsonl":
            raise ValueError("unknown path")
        who = identity(path, row)
        # Only accept a missing injected ID for one unambiguous scheduled dispatch.
        if who != aid and not (
            who == "" and not shared and job["last_run_at"]
            and abs(job["last_run_at"] / 1000 - row["started_at"]) <= 90
        ):
            continue
        status, message = row["status"], ""
        if status == "completed":
            if not row["final_agent_item_id"]:
                status = "unknown"
            elif aid not in status_only:
                out = history.execute(
                    """SELECT item_json FROM thread_items WHERE thread_id=?
                       AND turn_id=? AND item_id=? AND item_type='agentMessage'""",
                    (thread, row["turn_id"], row["final_agent_item_id"])
                ).fetchone()
                message = json.loads(out[0]).get("text", "") if out else ""
                if not message.strip():
                    status = "unknown"
        yield row["started_at"], result(status, message, failure_phrases), row["turn_id"]


def match(due, data):
    """Retain every failed run even when a subsequent attempt succeeded."""
    found = {}
    for at, value, run in data:
        possible = [t for t in due if t <= at + 900]
        if possible:
            found.setdefault(possible[-1], []).append((value, run))
    for t in due:
        rows = found.get(t, [])
        failures = [x for x in rows if x[0] not in ("running", "ok", "unknown")]
        if failures:
            for value, run in failures:
                yield t, value, run
        else:
            yield t, (rows[-1][0] if rows else "unknown"), ""


def schedule_time(raw):
    """Codex stores milliseconds; also accept seconds from older exports."""
    try:
        value = int(raw)
    except (ValueError, TypeError, OverflowError):
        return 0
    return value // 1000 if value >= 10**11 else value


def next_codex(job, start, now, dispatched):
    # Some scheduled runs begin before the nominal time. Never show that
    # occurrence a second time, even if the database still holds its old slot.
    earliest = max(now + 1, start, dispatched + 901)
    for field in ("next_run_nominal_at", "next_run_at"):
        if field in job.keys():
            candidate = schedule_time(job[field])
            if earliest <= candidate < 253402300800:
                return candidate
    try:
        return next(slots(job["rrule"], earliest, earliest + 8 * DAY), None)
    except (KeyError, ValueError, TypeError, OverflowError, OSError, AttributeError):
        return None


def codex(state, now, errors, status_only=(), failure_phrases=(), upcoming=None):
    with contextlib.ExitStack() as stack:
        db = stack.enter_context(ro(C / "sqlite/codex.db"))
        columns = {r["name"] for r in db.execute("PRAGMA table_info(automations)")}
        fields = ["id", "name", "kind", "target_thread_id", "rrule", "last_run_at", "created_at"]
        fields.extend(k for k in ("next_run_nominal_at", "next_run_at") if k in columns)
        jobs = db.execute(
            "SELECT " + ", ".join(fields) + " FROM automations WHERE status='ACTIVE' ORDER BY id"
        ).fetchall()
        active = {}
        history = index = None
        for job in jobs:
            aid, thread = job["id"], job["target_thread_id"]
            key = "codex/" + aid
            sig = [job["rrule"], thread, job["created_at"]]
            old = state["jobs"].get(key)
            start = (old["start"] if old and old["sig"] == sig
                     else max(state["last"], int(job["created_at"] / 1000)))
            active[key] = dict(sig=sig, start=start)
            name = " ".join((job["name"] or "").split())[:52] or "未命名定时任务"
            dispatched = schedule_time(job["last_run_at"])
            try:
                due = list(slots(job["rrule"], start, now))
                if not due:
                    continue
                if job["kind"] == "heartbeat":
                    if history is None:
                        history = stack.enter_context(ro(C / "thread_history_1.sqlite"))
                    if index is None:
                        index = stack.enter_context(ro(C / "state_5.sqlite"))
                    shared = sum(x["target_thread_id"] == thread for x in jobs) > 1
                    data = receipts(
                        job, history, index, due[0] - 900, shared, status_only, failure_phrases
                    )
                elif job["kind"] == "cron":
                    data = (
                        (r[0] // 1000, result(r[1]), r[2])
                        for r in db.execute(
                            """SELECT created_at, status, thread_id FROM automation_runs
                               WHERE automation_id=? AND created_at>=? ORDER BY created_at""",
                            (aid, (due[0] - 900) * 1000)
                        )
                    )
                else:
                    raise ValueError("unknown kind")
                if upcoming is not None and due[-1] > now:
                    data = list(data)
                    if data:
                        dispatched = max(dispatched, data[-1][0])
                for at, value, run in match(due, data):
                    yield key + ("/" + run if run else ""), name, at, value, False
            except Exception as exc:
                errors[key] = type(exc).__name__
            finally:
                if upcoming is not None:
                    at = next_codex(job, start, now, dispatched)
                    if at is not None:
                        upcoming.append(dict(source="Codex", title=name, scheduledAt=at))
        state.update(jobs=active, count=len(jobs))


def daily(options, job, hour, name, start, now, upcoming=None):
    # Calendar metadata is independent of the receipt. A busy launchd or a
    # missing schedule must not make existing failure evidence unreadable.
    expected = True
    estimated = False
    label = options.get("daily_labels", {}).get(job)
    if label:
        estimated = True
        if not re.fullmatch(r"[A-Za-z0-9._-]+", label):
            raise ValueError("invalid daily label")
        file = Path.home() / "Library/LaunchAgents" / (label + ".plist")
        try:
            config = plistlib.loads(file.read_bytes())
            clock = config.get("StartCalendarInterval")
            expected = (not config.get("Disabled") and config.get("Label") == label
                        and isinstance(clock, dict) and clock.get("Hour") == hour
                        and clock.get("Minute", 0) == 0)
        except (OSError, plistlib.InvalidFileException, ValueError, AttributeError):
            expected = False
    directory = Path(options["daily_dir"])
    if "daily_since" in options:
        first = dt.date.fromisoformat(options["daily_since"])
        start = max(start, int(dt.datetime.combine(first, dt.time()).timestamp()))
    marker = json.loads((directory / (job + ".json")).read_text())
    records = {}
    log = directory / (job + ".jsonl")
    if log.exists():
        with log.open() as f:
            for line in f:
                if line.strip():
                    record = json.loads(line)
                    # A desktop preview is not a receipt. The final line carries last + status.
                    if "last" not in record and record.get("at") and (isinstance(record.get("preview"), dict) or "cache_preview" in record or "action" in record):
                        continue
                    records[record["last"]] = record
    records[marker["last"]] = marker
    rule = f"FREQ=DAILY;BYHOUR={hour};BYMINUTE=0"
    if upcoming is not None and expected:
        earliest = max(start, now + 1)
        for at in slots(rule, earliest, earliest + 8 * DAY):
            if str(dt.date.fromtimestamp(at)) not in records:
                planned = dict(source="Mac", title=name, scheduledAt=at)
                if estimated:
                    planned["approximate"] = True
                upcoming.append(planned)
                break
    for at in slots(rule, start, now):
        record = records.get(str(dt.date.fromtimestamp(at)), {})
        if at > now or record.get("status") == "cutover" or (not expected and not record):
            continue
        value = result(record.get("status"))
        submitted = record.get("notice") == "submitted"
        if record.get("notice") and not submitted and value == "ok":
            value = "原通知提交失败"
        yield "mac/" + job, name, at, value, submitted


def notify(title, body):
    code = "on run argv\n display notification (item 2 of argv) with title (item 1 of argv)\nend run"
    subprocess.run(
        ["/usr/bin/osascript", "-e", code, title, body],
        check=True, capture_output=True, timeout=45
    )


def write_json(path, value):
    """Publish a complete file or leave the last good snapshot alone."""
    with tempfile.NamedTemporaryFile(
        mode="w", dir=path.parent, encoding="utf-8", delete=False
    ) as f:
        try:
            os.fchmod(f.fileno(), 0o600)
            json.dump(value, f, ensure_ascii=False, indent=2)
            f.flush()
            os.fsync(f.fileno())
            f.close()
            os.replace(f.name, path)
        finally:
            Path(f.name).unlink(missing_ok=True)


def fresh(now):
    return dict(since=now, last=now, grace=0, seen={}, jobs={})


def collect(state, now, options, errors, upcoming=None):
    tasks = codex(
        state, now, errors, options.get("status_only", []), options.get("failure_phrases", []),
        upcoming
    )
    sources = [("Codex", tasks)]
    if options.get("daily_dir"):
        for job, hour, name in (("desktop", 8, "桌面整理"), ("disk", 14, "磁盘检查")):
            sources.append((name, daily(options, job, hour, name, state["since"], now, upcoming)))
    items = []
    for label, source in sources:
        try:
            items.extend(source)
        except Exception as exc:
            errors[label] = type(exc).__name__
    return items


def describe(key, name, at, value, now, grace, hints):
    """Only allow known labels and explicit local hints into the public feed."""
    if value == "ok":
        return None
    pending = value in ("unknown", "running")
    if pending:
        if now < grace or now - at < (21600 if value == "running" else 3600):
            return None
        value = "仍显示运行中，待核对" if value == "running" else "未见回执，待核对"
    level = "pending" if pending else "failure"
    source = "Codex" if key.startswith("codex/") else "Mac"
    action = "打开 Codex 定时任务核对" if source == "Codex" else "查看本机日检日志"
    for fragment, hint in hints.items():
        if fragment in name:
            action = hint[:120]
            break
    if value == "因锁屏未完成":
        action = "解锁后" + action
    token = key + "@" + str(at)
    event_id = hashlib.sha256((token + ":" + level).encode()).hexdigest()
    event = dict(
        id=event_id, source=source, title=name, scheduledAt=at,
        severity=level, reason=value, action=action
    )
    return token, event


def build_feed(state, now, options, errors, items):
    # Keep confirmed failures independently of the lifetime of the underlying job.
    # Pending records are reconstructed from the latest evidence on every check.
    cutoff = now - 31 * DAY
    failures = {
        key: event for key, event in state.get("failures", {}).items()
        if event["scheduledAt"] >= cutoff
    }
    failed_slots = {
        ("/".join(token.rsplit("@", 1)[0].split("/")[:2]), event["scheduledAt"])
        for token, event in failures.items()
    }
    # Do not mistake a transient source failure for a newly received receipt.
    # Other sources still clear their own pending entries when evidence arrives.
    pending = {}
    previous = state.get("pending", {})
    for token, event in previous.items():
        key = token.rsplit("@", 1)[0]
        label = "Codex" if key.startswith("codex/") else event["title"]
        if event["scheduledAt"] >= cutoff and (
            "settings" in errors or label in errors or key in errors
        ):
            pending[token] = event
    alerts = {}
    running = []
    observed = set()
    for key, name, at, value, submitted in items:
        if at < cutoff:
            continue
        slot_key = "/".join(key.split("/")[:2])
        slot_token = slot_key + "@" + str(at)
        observed.add(slot_token)
        if value == "running" and -900 <= now-at < 21600:
            running.append(dict(source="Mac" if key.startswith("mac/") else "Codex",
                                title=name, scheduledAt=at))
        # A wake-up grace period applies to new alerts only.
        grace = 0 if slot_token in previous else state["grace"]
        detail = describe(key, name, at, value, now, grace, options.get("hints", {}))
        if not detail:
            continue
        token, event = detail
        if event["severity"] == "failure":
            failures[token] = event
            pending.pop(slot_token, None)
        elif (key, at) not in failed_slots:
            pending[token] = event
        else:
            continue
        seen = state["seen"].get(token)
        if not submitted and seen not in (event["severity"], "failure"):
            alerts[token] = event

    # A disappearing schedule cannot prove that a prior pending run completed.
    # Preserve the same id for desktop acknowledgements and never alert again.
    for token, event in previous.items():
        if token not in observed and token not in pending and event["scheduledAt"] >= cutoff:
            pending[token] = dict(event, reason="原排程已变更，待核对")

    state["failures"] = failures
    state["pending"] = pending
    issues = []
    if "Codex" in errors:
        issues.append("无法读取 Codex 定时任务")
    if any(label.startswith("codex/") for label in errors):
        issues.append("部分 Codex 排程或回执无法读取")
    for name in ("桌面整理", "磁盘检查"):
        if name in errors:
            issues.append(name + "记录无法读取")
    if "settings" in errors:
        issues.append("监测配置无法读取")
    events = list(failures.values()) + list(pending.values())
    events.sort(key=lambda e: (-e["scheduledAt"], e["id"]))
    feed = dict(
        version=1, updatedAt=now,
        monitored=state.get("count", 0) + (2 if options.get("daily_dir") else 0),
        issues=issues, events=events, running=running
    )
    return feed, alerts


def deliver(state, alerts, send, save):
    """Keep notification deduplication separate from persistent event visibility."""
    failed = False
    for token, event in alerts.items():
        stamp = dt.datetime.fromtimestamp(event["scheduledAt"])
        when = stamp.strftime("%m/%d 周") + "一二三四五六日"[stamp.weekday()] + stamp.strftime(" %H:%M")
        try:
            send(event["title"], "｜".join([when, event["reason"], event["action"]]))
        except (OSError, subprocess.SubprocessError):
            failed = True
            continue
        state["seen"][token] = event["severity"]
        save(state)
    if state["errors"] and not state.get("warned"):
        try:
            send("定时任务提醒检查受阻", "部分记录无法读取，请在 TaskHarbor 核对。")
        except (OSError, subprocess.SubprocessError):
            failed = True
        else:
            state["warned"] = True
    if not state["errors"]:
        state["warned"] = False
    save(state)
    if failed:
        raise OSError("local notification failed")


def check(now, send=None):
    """A refresh only writes the desktop snapshot. A tick also checkpoints and alerts."""
    path = BASE / "status.json"
    state = json.loads(path.read_text()) if path.exists() else fresh(now)
    if now - state["last"] > 1200:
        state["grace"] = now + 1800
    state["seen"] = {
        k: v for k, v in state["seen"].items()
        if int(k.rsplit("@", 1)[1]) >= now - 32 * DAY
    }
    errors = {}
    upcoming = []
    try:
        options = settings()
    except (ValueError, OSError, TypeError, AttributeError) as exc:
        # Never silently drop a configured status-only restriction.
        options = {}
        errors["settings"] = type(exc).__name__
        items = []
    else:
        items = collect(state, now, options, errors, upcoming)
    feed, alerts = build_feed(state, now, options, errors, items)
    feed["upcoming"] = sorted(upcoming, key=lambda item: item["scheduledAt"])
    if options.get("chatgpt") is True:
        # A missing or unavailable bridge must never make the local inbox disappear.
        try:
            bridge = runpy.run_path(str(BASE / "chatgpt.py"))
            bridge["merge"](state, feed, alerts, now, True, BASE)
        except Exception:
            feed["chatgpt"] = dict(mode="offline", checkedAt=0, active=0)
    if len(feed["upcoming"]) > 12:
        boundary = feed["upcoming"][11]["scheduledAt"]
        feed["upcoming"] = [row for row in feed["upcoming"] if row["scheduledAt"] <= boundary]
    write_json(BASE / "feed.json", feed)
    if send is not None:
        state.update(last=now, errors=errors, observed=len(items))

        def save(data):
            write_json(path, data)

        save(state)
        deliver(state, alerts, send, save)
    return feed


def main():
    os.umask(0o077)
    now = int(time.time())
    if sys.argv[1:] == ["--audit"]:
        state = fresh(now - 7 * DAY)
        errors = {}
        rows = collect(state, now, settings(), errors)
        print([(name, value) for _, name, _, value, _ in rows])
        print("active", state.get("count"), "errors", sorted(set(errors.values())))
    elif sys.argv[1:] in (["--tick"], ["--refresh"]):
        with (BASE / "watch.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            check(now, notify if sys.argv[1] == "--tick" else None)
    else:
        raise SystemExit("usage: watch.py --audit | --refresh | --tick")


if __name__ == "__main__":
    main()
