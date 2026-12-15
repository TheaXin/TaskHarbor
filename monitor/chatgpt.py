"""Read-only scheduled-task bridge via the user's signed-in Codex CLI.

No model turns, background prompts, credentials, or web scraping. Never serialize
task instructions, links, chat IDs or result text. Private config is opt-in.
"""
from datetime import datetime
import hashlib
import json
from pathlib import Path
import signal
import socket


def timestamp(value):
    if not value:
        return 0
    dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if dt.tzinfo is None:
        raise ValueError("ambiguous time")
    return int(dt.timestamp())


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()[:32]


def read_tasks(peek, previous):
    listing = peek({})
    if listing.get("cursor") or not isinstance(listing.get("automations"), list):
        raise ValueError("incomplete inventory")
    rows = []
    for entry in listing["automations"]:
        key = digest(entry["id"])
        active = entry.get("schedule_status") == "active" and entry["is_enabled"]
        # A one-off task may become finished while we are asleep. Check its last result once.
        recent = timestamp(entry.get("last_run_time")) > previous.get("_after", 0)
        final = (key in previous or recent) and entry.get("schedule_status") == "finished"
        if not active and not final:
            continue
        future = timestamp(entry.get("next_run_time")) if active else 0
        mode = entry.get("timing_mode")
        title = " ".join(entry["title"].split())[:90] or "未命名任务"
        row = dict(key=key, title=title, active=active, next=future, mode=mode, runs=[])
        detail = peek(dict(jawbone_id=entry["id"], include_recent_runs=True))
        task = next(x for x in detail["automations"] if x["id"] == entry["id"])
        if task.get("schedule_status") == "paused":
            continue
        if task.get("schedule_status") == "finished":
            row.update(active=False, next=0)
        recorded = task.get("run_details") or {}
        history = (recorded.get("run_history") or {}).get("runs") or []
        if recorded.get("last_run"):
            history = history + [recorded["last_run"]]
        if entry.get("last_run_time") and not history:
            raise ValueError("missing run details")
        for item in history:
            at = timestamp(item["scheduled_for"])
            if at:
                row["runs"].append((at, item["recorded_status"]))
        rows.append(row)
    return rows


def query(_enabled, previous, directory):
    """Short-lived local App Server connection. No persisted thread, no agent turn."""
    import websocket  # optional websocket-client package; only used for the Unix socket
    path = Path.home() / ".codex/app-server-control/app-server-control.sock"
    stream = None
    thread = None
    seq = 0

    def write(message):
        stream.send(json.dumps(dict(jsonrpc="2.0", **message)))

    def call(method, params):
        nonlocal seq
        seq += 1
        write(dict(method=method, params=params, id=seq))
        while True:
            reply = json.loads(stream.recv())
            if "id" in reply and "method" in reply:
                raise RuntimeError("interaction required")
            if reply.get("id") == seq:
                if "error" in reply:
                    raise RuntimeError("read unavailable")
                return reply["result"]

    def peek(arguments):
        reply = call("mcpServer/tool/call", dict(threadId=thread, server="codex_apps",
                                                 tool="automations.peek", arguments=arguments))
        for _ in range(3):
            if not isinstance(reply, dict) or reply.get("isError") or reply.get("status") == "ERROR":
                raise RuntimeError("lookup unavailable")
            if "automations" in reply:
                return reply
            reply = reply.get("structuredContent")
        raise ValueError("no result")

    def timeout(*_):
        raise TimeoutError()

    old = signal.signal(signal.SIGALRM, timeout)
    signal.alarm(100)
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        sock.settimeout(15)
        sock.connect(str(path))
        # The already-connected socket is the transport, not a TCP listener.
        stream = websocket.create_connection("ws://localhost/", socket=sock, timeout=55,
                                             suppress_origin=True)
        call("initialize", dict(clientInfo=dict(name="taskharbor", title="TaskHarbor", version="1.1.0"),
                                capabilities=dict(experimentalApi=True)))
        write(dict(method="initialized"))
        session = call("thread/start", dict(ephemeral=True, cwd=str(directory),
                                            sandbox="read-only", approvalPolicy="never"))
        if session["thread"].get("ephemeral") is not True:
            raise RuntimeError("temporary context unavailable")
        thread = session["thread"]["id"]
        return read_tasks(peek, previous)
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, old)
        if stream is not None:
            try:
                stream.settimeout(2)
                if thread:
                    call("thread/unsubscribe", dict(threadId=thread))
            except Exception:
                pass
            finally:
                stream.shutdown()
        sock.close()


def merge(state, feed, alerts, now, cli, directory, fetch=query):
    """Keep confirmed failures between checks. A sync outage is not a task failure."""
    cloud = state.setdefault("chatgpt", {})
    prior = cloud.get("jobs", {})
    start = cloud.setdefault("since", now)
    cutoff = max(start, now - 31 * 86400)
    events = {key: event for key, event in cloud.get("events", {}).items()
              if event["scheduledAt"] >= cutoff}
    ending = cloud.get("ending", {})
    # A previously unsubmitted failure still needs a banner, even if we are offline.
    for key, event in events.items():
        if event["severity"] == "failure" and state["seen"].get(key) != "failure":
            alerts[key] = event
    # When no tasks are active, avoid opening a connection on each local poll.
    if not prior and not ending and 0 <= now - cloud.get("checkedAt", -3600) < 3600 and "checkedAt" in cloud:
        feed["chatgpt"] = dict(mode="live", checkedAt=cloud["checkedAt"], active=0)
        feed["events"].extend(events.values())
        feed["events"].sort(key=lambda item: -item["scheduledAt"])
        return
    try:
        lookup = {**prior, **ending, "_after": cloud.get("checkedAt", start)}
        rows = fetch(cli, lookup, directory)
    except Exception:
        feed["chatgpt"] = dict(mode="offline", checkedAt=cloud.get("checkedAt", 0),
                               active=len(prior))
        feed["events"].extend(events.values())
        feed["events"].sort(key=lambda item: -item["scheduledAt"])
        return
    jobs = {}
    awaiting = {}
    for row in rows:
        key, title = row["key"], row["title"]
        active, due = row["active"], row["next"]
        if active:
            jobs[key] = dict(next=due, exact=row["mode"] == "exact_schedule")
        if active and due > now and row["mode"] != "condition_watch":
            feed["upcoming"].append(dict(source="ChatGPT", title=title, scheduledAt=due,
                                          approximate=row["mode"] != "exact_schedule"))
        known = lookup.get(key, {})
        checks = dict(row["runs"])
        expected = known.get("next", 0)
        if not active:
            deadline = known.get("deadline", now + 7 * 86400)
            latest = max(checks, default=0)
            if now < deadline and (not checks or (expected and latest < expected)
                                   or checks[latest] not in ("completed", "failed", "no_update")):
                awaiting[key] = dict(next=expected, deadline=deadline, exact=False)
        # Keep an overdue, previously observed exact slot until a receipt arrives.
        waiting = set(known.get("waiting", []))
        if known.get("exact") and expected and expected <= now:
            waiting.add(expected)
        unanswered = sorted(t for t in waiting if t >= cutoff and t not in checks)
        if active:
            jobs[key]["waiting"] = unanswered
            for at in unanswered:
                checks[at] = "missing"
        for at, status in checks.items():
            if at < cutoff:
                continue
            token = "chatgpt/" + key + "@" + str(at)
            if events.get(token, {}).get("severity") == "failure":
                continue
            if active and status == "in_progress" and 0 <= now-at < 21600:
                feed.setdefault("running", []).append(dict(source="ChatGPT", title=title, scheduledAt=at))
            if status == "failed":
                severity, reason = "failure", "执行失败"
            elif status in ("completed", "no_update") or (status == "in_progress" and now-at < 21600):
                events.pop(token, None)
                continue
            elif active and status in ("missing", "in_progress") and now-at >= (
                    21600 if status == "in_progress" else 3600) and now >= state["grace"]:
                severity = "pending"
                reason = "仍显示运行中" if status == "in_progress" else "未见回执"
            else:
                continue
            event = dict(id=digest(token), source="ChatGPT", title=title, scheduledAt=at,
                         severity=severity, reason=reason, action="打开 ChatGPT 的定时任务查看运行记录")
            events[token] = event
            if state["seen"].get(token) not in (severity, "failure"):
                alerts[token] = event
    cloud.update(checkedAt=now, jobs=jobs, ending=awaiting, events=events)
    feed["chatgpt"] = dict(mode="live", checkedAt=now, active=len(jobs))
    feed["monitored"] += len(jobs)
    feed["upcoming"].sort(key=lambda item: item["scheduledAt"])
    feed["events"].extend(events.values())
    feed["events"].sort(key=lambda item: -item["scheduledAt"])
