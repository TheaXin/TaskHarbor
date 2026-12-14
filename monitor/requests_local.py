"""User-initiated handoff only. The collector never imports this module."""
import contextlib
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import socket
import sqlite3
import sys
import time
import uuid

ROOT = Path.home() / "Library/Application Support/TaskHarbor"
CODEX = Path.home() / ".codex"
LOCAL = {"desktop": ("桌面整理", 8), "disk": ("磁盘检查", 14)}
HEX = re.compile("[0-9a-f]{64}")


class Blocked(Exception):
    pass


class WriterBusy(Blocked):
    """Only a refused pre-submission resume can be attempted again."""



def require(ok, message="记录已变化，请刷新后核对"):
    if not ok:
        raise Blocked(message)


def read(path):
    return json.loads(path.read_text(encoding="utf8"))


def query(path, sql, args):
    with contextlib.closing(sqlite3.connect(path.as_uri()+"?mode=ro", uri=True, timeout=3)) as db:
        db.row_factory = sqlite3.Row
        db.execute("pragma query_only=on")
        return db.execute(sql, args).fetchone()


def digest(s):
    return hashlib.sha256(s.encode()).hexdigest()


def local_title(tid):
    # Only named targets, no chat summaries or text extracted from conversation history.
    require(str(uuid.UUID(tid)) == tid)
    row = query(CODEX/"state_5.sqlite", "select archived from threads where id=?", (tid,))
    require(row and row["archived"] == 0, "对话已归档或不可用")
    return tid


def receipt(root, key):
    p = root/"requests"/key
    if not p.exists():
        return ""
    try:
        data=read(p)
        if data.get("manual"): return "manual"
        return "sent" if data["accepted"] is True else "unknown"
    except Exception:
        return "unknown"


def route(event, token, state, config, now, root, settings):
    level, at = event["severity"], event["scheduledAt"]
    key, stamp = token.rsplit("@", 1)
    parts = key.split("/")
    require(str(at) == stamp and event["id"] == digest(token+":"+level))
    when = dt.datetime.fromtimestamp(at)
    same_day = when.date() == dt.date.fromtimestamp(now)
    current = 0 <= now - state["last"] < 1500
    blocked = not current or "settings" in state.get("errors", {}) or event["reason"] in (
        "仍显示运行中，待核对", "原排程已变更，待核对")
    retry = current and same_day and level == "failure" and event["reason"] not in (
        "部分未完成", "原通知提交失败")
    slot = "/".join(parts[:2]) + "@" + stamp
    name = event["title"]
    if parts[0] == "mac" and event["source"] == "Mac":
        job = parts[1]
        require(len(parts) == 2 and LOCAL[job] == (name, when.hour) and not when.minute)
        target = config["daily"][job]
        tid = local_title(target["id"])
        dest = target["label"]
        latest = read(Path(settings["daily_dir"])/(job+".json"))
        blocked = (blocked or name in state.get("errors", {}) or latest.get("status") == "started"
                   or (same_day and (latest.get("last") != str(when.date()) or
                       (latest.get("status") == "ok" and event["reason"] != "原通知提交失败"))))
        retry = (retry and latest.get("last") == str(when.date()) and latest.get("status") == "error"
                 and name not in state.get("errors", {}))
        detail = "这是 Mac 本地日检，不执行每周复核。"
    elif parts[0] == "codex" and event["source"] == "Codex":
        aid = parts[1]
        require(config.get("codex") is True and len(parts) in (2,3))
        require(re.fullmatch(r"[a-zA-Z0-9_.-]{1,128}", aid))
        j = query(CODEX/"sqlite/codex.db", "select * from automations where id=? and status='ACTIVE'", (aid,))
        require(j and j["kind"] == "heartbeat" and name == " ".join(j["name"].split())[:52])
        job = state["jobs"]["codex/"+aid]
        require(job["sig"] == [j["rrule"], j["target_thread_id"], j["created_at"]] and at >= job["start"])
        tid = local_title(j["target_thread_id"])
        dest = "原任务对话"
        blocked = blocked or any(k in state.get("errors",{}) for k in ("Codex", "codex/"+aid))
        if len(parts) == 3:
            turn = query(CODEX/"thread_history_1.sqlite",
                         """select t.status, exists(
                             select 1 from thread_turns n where n.thread_id=t.thread_id
                             and n.started_at>t.started_at) as newer
                            from thread_turns t where t.thread_id=? and t.turn_id=?""", (tid, parts[2]))
            require(turn is not None)
            blocked = blocked or bool(turn["newer"]) or turn["status"] not in ("failed","interrupted","completed")
        retry = (retry and len(parts)==3 and turn["status"] in ("failed","interrupted")
                 and not state.get("errors") and aid not in settings.get("status_only", []))
        detail = "本次只处理本对话中定时任务 " + aid + " 的这一轮。" if retry else "仅核对本对话中定时任务 " + aid + " 在这个时段的回执。"
        if aid in settings.get("status_only", []):
            detail += "仅核对执行状态，不读取额度。"
    else:
        raise Blocked()
    require(level in ("failure","pending") and len(name) <= 52 and not re.search(r'[\r\n<>「」]',name))
    # The task name comes from the verified job, never from free-form action, error or clipboard text.
    prefix = "任务港 · " + ("手动重试" if retry else "仅核对") + "｜" + when.astimezone().strftime("%Y-%m-%d %H:%M %z")
    prompt = prefix + "｜任务名「" + name + "」。" + detail
    if retry:
        prompt += ("请实际补做本次失败任务。先核对原授权、日志和实际结果。若仍在运行或已成功，不重复执行。"
                   "确认失败且能安全去重时，跳过已完成步骤，直接按原授权和原规则补做未完成部分一次，执行后核实结果。")
        if parts[0]=="mac":
            prompt += ("同日有启动记录不代表成功。若日检入口因日期跳过，请按原流程单独补做失败步骤，"
                       "保留原标记和互斥锁保护，不把跳过当成成功。")
        prompt += ("原已授权的文件整理和移动可直接执行，无需重复确认。保留原有预览、删除保护和必要审批。"
                   "仅在超出授权、出现新风险或无法安全去重时停下说明。")
    else:
        prompt += "只读检查原因和当前结果，不重跑，不修改。"
    prompt += "不重复已完成步骤，不改变排程、配置、权限或模型，不外发。无法确认就停下，向我说明原因和下一步。"
    # One reservation per scheduled slot, even if severity or event id changes later.
    if retry: prompt += RETRY_RESULT
    key = digest(slot)
    previous = receipt(root, key) or ("locked" if blocked else "")
    fingerprint = digest(tid+"\n"+event["id"]+"\n"+prompt)
    return dict(thread=tid, destination=dest, retry=retry, prompt=prompt, key=key,
                title=name, scheduled=at, ident=event["id"],
                fingerprint=fingerprint, receipt=previous)


def routes(root=ROOT):
    config = read(root/"routes.json")
    marker = root/"source.txt"
    source = Path(marker.read_text().strip()) if marker.exists() else root/"monitor"
    require(source.is_absolute() and str(source.resolve()) == config["source"])
    state = read(source/"status.json")
    settings = read(source/"settings.json") if (source/"settings.json").exists() else {}
    inbox = read(root/"inbox.json")
    now = int(time.time())
    result = {}
    handled = set(inbox["decisions"])
    for group in ("failures","pending"):
        for token, event in state.get(group, {}).items():
            try:
                ident = event["id"]
                require(HEX.fullmatch(ident) and inbox["records"].get(ident) == event)
                result[ident] = route(event, token, state, config, now, root, settings)
                pending_token = "/".join(token.rsplit("@",1)[0].split("/")[:2]) + "@" + str(event["scheduledAt"])
                result[ident]["handled"] = ident in handled
                if digest(pending_token+":pending") in handled and not result[ident]["receipt"]:
                    result[ident]["receipt"] = "locked"
            except (KeyError, TypeError, IndexError, ValueError, OSError, sqlite3.Error, Blocked):
                continue
    closed = {r["key"] for r in result.values() if r["handled"]}
    for r in result.values():
        if r["key"] in closed and not r["receipt"]:
            r["receipt"] = "locked"
    return result


@contextlib.contextmanager
def connection():
    import websocket
    path = CODEX/"app-server-control/app-server-control.sock"
    require(path.is_socket() and path.stat().st_uid == os.getuid(), "请先打开 Codex")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(10)
        sock.connect(str(path))
        ws = websocket.create_connection("ws://localhost/", socket=sock, timeout=20, suppress_origin=True)
        seq = 0

        def emit(**message):
            ws.send(json.dumps(dict(jsonrpc="2.0", **message)))

        def call(method, params):
            nonlocal seq
            seq += 1
            emit(method=method, params=params, id=seq)
            while True:
                msg = json.loads(ws.recv())
                require(not ("method" in msg and "id" in msg), "请在原对话处理需确认的操作")
                if msg.get("id") == seq:
                    error = msg.get("error") or {}
                    if method=="thread/resume" and "active writer" in str(error.get("message","")).lower():
                        raise WriterBusy("对话仍被占用，可复制并打开")
                    require("result" in msg and not error, "Codex 未接收，请查看原对话")
                    return msg["result"]
        try:
            call("initialize", dict(clientInfo=dict(name="taskharbor", title="TaskHarbor", version="1.2.3"),
                                    capabilities={}))
            emit(method="initialized")
            yield call
        finally:
            ws.shutdown()


def available(obj, tid, resume=False):
    require(obj["id"] == tid and obj["ephemeral"] is False and obj.get("canAcceptDirectInput") is not False,
            "此对话不能接收消息")
    require(obj["status"]["type"] in (("idle",) if resume else ("notLoaded","idle")),
            "对话忙碌或不可用，请打开查看")


def submit(ident, fingerprint, call, *, probe=False, root=ROOT):
    def validate():
        r = routes(root).get(ident)
        require(r and r["fingerprint"] == fingerprint and not r["handled"])
        require(not r["receipt"], "已请求或结果待确认，请打开对话")
        return r

    r = validate()
    tid = r["thread"]
    obj = call("thread/read", dict(threadId=tid, includeTurns=False))["thread"]
    available(obj, tid)
    if probe:
        return dict(state="checked", name=obj.get("name"), status=obj["status"]["type"])
    # Retry only attachment. Never loop over turn/start or reserve a future job.
    baseline = obj.get("updatedAt")
    require(baseline is not None, "无法核实对话版本，未发送")
    started = time.monotonic()
    wall = time.time()

    def deadline():
        require(time.monotonic()-started < 30 and 0 <= time.time()-wall < 30,
                "连接超时，未发送")

    for delay in (0, 2, 5, 10):
        if delay:
            deadline()
            time.sleep(delay)
            deadline()
            validate()
            obj = call("thread/read",dict(threadId=tid,includeTurns=False))["thread"]
            available(obj,tid)
            require(baseline is not None and obj.get("updatedAt")==baseline,
                    "对话有新进展，请先查看")
        deadline()
        if obj["status"]["type"] == "idle":
            # Already loaded by this daemon. No second writer needed.
            break
        try:
            loaded = call("thread/resume",dict(threadId=tid,excludeTurns=True))["thread"]
        except WriterBusy:
            if delay == 10 or baseline is None:
                raise
            continue
        available(loaded,tid,resume=True)
        break

    current = call("thread/read",dict(threadId=tid,includeTurns=False))["thread"]
    available(current,tid,resume=True)
    require(current.get("updatedAt")==baseline, "对话已更新，请核对")
    r = validate()
    deadline()
    folder = root/"requests"
    folder.mkdir(mode=0o700,exist_ok=True)
    record = folder/r["key"]
    metadata=dict(metadata_for(r),accepted=False)
    try:
        with record.open("x") as f:
            json.dump(metadata, f)
            f.flush()
            os.fsync(f.fileno())
    except FileExistsError:
        raise Blocked("已有发送记录，请打开原对话核对")
    try:
        result = call("turn/start", dict(threadId=tid, input=[dict(type="text", text=r["prompt"])]))
        turn = result["turn"]
        require(turn.get("id") and turn["status"] in ("inProgress", "completed", "failed", "interrupted"))
        temp = record.with_suffix(".tmp")
        with temp.open("x") as f:
            json.dump(dict(metadata,accepted=True,turn=turn["id"]), f)
            f.flush()
            os.fsync(f.fileno())
        temp.replace(record)
        return dict(state="sent")
    except Exception:
        return dict(state="unknown")


# Receipts for user-initiated requests are separate from the original schedule.
# A completed Codex turn alone is not evidence that a scheduled task succeeded.
RETRY_RESULT = ("\n请按实际执行结果只在回复的最后一行写一个标记。确实补做并核实成功才写【任务港·补做成功】，"
                "原本已经完成写【任务港·此前已完成】，需要我确认写【任务港·等待确认】，"
                "无法确认写【任务港·待核实】，明确未完成写【任务港·未完成】。")


def note(code, label, detail, at, waiting=False):
    return dict(code=code,label=label,detail=detail,at=int(at or 0),waiting=waiting)


def report_turn(status, retry, final, at, has_final=True):
    if status in ("failed","interrupted","cancelled","canceled"):
        return note("failed","重试中断" if retry else "核对中断","请打开对话查看原因",at)
    if status in ("inProgress","started","running"):
        return note("running","正在重试" if retry else "正在核对","等待原对话回复",at,True)
    if status!="completed" or not has_final:
        return note("unknown","结果待确认","暂未取得最终回复",at,True)
    if not retry:
        return note("review","核对已回复","只读核对，未请求重跑",at)
    table = {
        "【任务港·补做成功】":("success","重试成功","原对话报告已补做并核实"),
        "【任务港·此前已完成】":("already","此前已完成","原对话确认无需重跑"),
        "【任务港·等待确认】":("approval","等你确认","请到原对话查看并决定"),
        "【任务港·未完成】":("failed","重试未完成","请打开原对话查看原因"),
    }
    tail = final.rstrip().splitlines()[-1] if final.strip() else ""
    default=("uncertain","有回复，待核实","尚不能确认补做成功")
    return note(*table.get(tail,default),at)


def lookup_turn(db, record, tid, prompt):
    if record.get("thread",tid) != tid:
        return None
    sql = """SELECT turn_id,status,started_at,completed_at,final_agent_item_id
             FROM thread_turns WHERE thread_id=?"""
    turn = record.get("turn")
    if turn:
        return db.execute(sql+" AND turn_id=?",(tid,turn)).fetchone()
    # Version 1.2 did not persist turn IDs. Require an exact, unique match of
    # the outgoing message in this thread close to the actual click time.
    at = record.get("at")
    if not at:
        return None
    matches=[]
    start,end = ((at,at+1800) if record.get("manual") else (at-90,at+90))
    for row in db.execute(sql+" AND started_at BETWEEN ? AND ?",(tid,start,end)):
        data = db.execute("""SELECT item_json FROM thread_items WHERE thread_id=? AND turn_id=?
                              AND item_type='userMessage'""",(tid,row["turn_id"])).fetchall()
        if len(data)!=1: continue
        fields = json.loads(data[0][0]).get("content",[])
        if len(fields)!=1 or fields[0].get("type")!="text":continue
        text = fields[0].get("text","")
        if record.get("promptHash"):
            match = digest(text)==record["promptHash"]
        else:
            match = text==prompt.removesuffix(RETRY_RESULT)
        if match:
            matches.append(row)
    return matches[0] if len(matches)==1 else None


def lookup_report(record, tid, prompt, retry, history):
    at = record.get("at",0)
    if not record.get("accepted") and not record.get("promptHash"):
        return note("unknown","送达待确认","请先查看对话，避免重复发送",at)
    with contextlib.closing(sqlite3.connect(history.as_uri()+"?mode=ro",uri=True,timeout=2)) as db:
        db.row_factory=sqlite3.Row
        db.execute("pragma query_only=on")
        row=lookup_turn(db,record,tid,prompt)
        if not row:
            if record.get("manual") and time.time()-at < 1800:
                return note("manual","待你发送","请在原对话粘贴并发送",at,True)
            if record.get("accepted") and 0 <= time.time()-at < 120:
                return note("sent","已送达","等待原对话开始处理",at,True)
            return note("unknown","结果待确认","暂未匹配到这次请求的回执",at,time.time()-at < 3600)
        final=""
        retry=record.get("retry",retry)
        final_id=row["final_agent_item_id"]
        if retry and row["status"]=="completed" and final_id:
            # Read only the result suffix of the exact retry, never unrelated
            # chat messages or the final text of read-only/status-only checks.
            result=db.execute("""SELECT substr(json_extract(item_json,'$.text'),-128) FROM thread_items
                                 WHERE thread_id=? AND turn_id=? AND item_id=? AND item_type='agentMessage'""",
                              (tid,row["turn_id"],final_id)).fetchone()
            if result: final=result[0] or ""
        updated=row["completed_at"] or row["started_at"]
        report=report_turn(row["status"],retry,final,updated,bool(final_id))
        if report["waiting"] and time.time()-row["started_at"] > 3600:
            return note("unknown","处理待确认","已超一小时未见最终结果",updated,True)
        return report


def metadata_for(r):
    return dict(at=int(time.time()),thread=r["thread"],retry=r["retry"],
                promptHash=digest(r["prompt"]),incident=r["ident"],title=r["title"],scheduled=r["scheduled"])


def atomic(root, folder, key, data):
    require(HEX.fullmatch(key))
    directory=root/folder
    directory.mkdir(mode=0o700,exist_ok=True)
    tmp=directory/uuid.uuid4().hex
    with tmp.open("x") as f:
        json.dump(data,f,ensure_ascii=False)
        f.flush()
        os.fsync(f.fileno())
    tmp.replace(directory/key)


def save_block(root,r,reason,at):
    if (root/"requests"/r["key"]).exists(): return
    data=metadata_for(r)
    data.update(at=at,reason=reason)
    atomic(root,"attempts",r["key"],data)


def manual(root,r):
    require(not r["receipt"] and (root/"attempts"/r["key"]).is_file())
    # Never submit anything here. Document a handoff so we can recognize an exact
    # manual paste, without ever clicking Send on the user's behalf.
    folder=root/"requests"
    folder.mkdir(mode=0o700,exist_ok=True)
    data=metadata_for(r)
    with (folder/r["key"]).open("x") as f:
        json.dump(dict(data,manual=True,accepted=False),f,ensure_ascii=False)
    return dict(state="manual")


def archive_entry(root, key, rows):
    request=root/"requests"/key
    is_request=request.exists()
    saved=root/"results"/key
    if saved.exists():
        cached=read(saved)
        if cached.get("final") is True and cached.get("key")==key:
            return cached
    data=read(request if is_request else root/"attempts"/key)
    if not data.get("incident"):
        # Upgrade a 1.2 receipt only after unique matching, never by task name.
        candidates=[r for r in rows.values() if r["key"]==key]
        if len(candidates)!=1: return
        route=candidates[0]
        with contextlib.closing(sqlite3.connect((CODEX/"thread_history_1.sqlite").as_uri()+"?mode=ro",
                                               uri=True,timeout=2)) as db:
            db.row_factory=sqlite3.Row
            match=lookup_turn(db,data,route["thread"],route["prompt"])
            if match is None: return
            data=dict(metadata_for(route),turn=match["turn_id"],**data)
    if not HEX.fullmatch(data["incident"]) or str(uuid.UUID(data["thread"]))!=data["thread"]:return
    if not is_request:
        info=note("blocked","未发送",data["reason"],data["at"])
    else:
        try:
            info=lookup_report(data,data["thread"],"",data["retry"],CODEX/"thread_history_1.sqlite")
        except (ValueError,TypeError,KeyError,sqlite3.Error,OSError):
            info=note("unknown","结果待确认","暂时无法读取回执",data["at"],True)
    out=dict(key=key,ident=data["incident"],thread=data["thread"],title=data["title"],
             scheduled=data["scheduled"],at=data["at"],retry=data["retry"],info=info,
             final=is_request and not info["waiting"] and info["code"] not in ("unknown","manual"))
    if out["final"]: atomic(root,"results",key,out)
    return out


def dashboard(root):
    try:
        rows=routes(root)
    except (ValueError,TypeError,KeyError,OSError,Blocked,sqlite3.Error):
        rows={}
    keys=set()
    for folder in ("requests","attempts","results"):
        keys.update(p.name for p in (root/folder).glob("*") if HEX.fullmatch(p.name))
    history=[]
    for key in sorted(keys):
        try:
            entry=archive_entry(root,key,rows)
            if not entry: continue
            history.append(entry)
            route=rows.get(entry["ident"])
            if not route or route["key"]!=key or route["thread"]!=entry["thread"]: continue
            route["feedback"]=entry["info"]
            if route["feedback"]["code"]!="blocked" and not route["receipt"]:
                route["receipt"]="unknown"
        except (OSError,KeyError,ValueError,TypeError,AttributeError,sqlite3.Error):
            for r in rows.values():
                if r["key"]==key and r["receipt"] in ("sent","unknown","manual"):
                    r["feedback"]=note("unknown","结果待确认","回执暂时不可用，请打开对话",0,True)
            continue
    history.sort(key=lambda v:(v["info"]["at"],v["at"]),reverse=True)
    return dict(routes=rows,history=history)


def perform(argv, root):
    require(len(argv)==3 and argv[0] in ("probe","send","manual") and all(HEX.fullmatch(i) for i in argv[1:]))
    r=routes(root).get(argv[1])
    require(r and r["fingerprint"]==argv[2] and not r["handled"])
    if argv[0]=="manual": return manual(root,r)
    try:
        with connection() as call:
            return submit(argv[1],argv[2],call,probe=argv[0]=="probe",root=root)
    except Exception as e:
        if argv[0]!="send": raise
        if (root/"requests"/r["key"]).exists():
            return dict(state="unknown")
        reason=str(e) if isinstance(e,Blocked) else "连接受阻，请打开对话核对"
        save_block(root,r,reason,int(time.time()))
        return dict(state="blocked",message=reason)



def main(argv):
    os.umask(0o077)
    signal.alarm(65)
    if argv == ["list"]:
        return dashboard(ROOT)["routes"]
    if argv == ["dashboard"]:
        return dashboard(ROOT)
    return perform(argv,ROOT)


if __name__ == "__main__":
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except Blocked as e:
        print(json.dumps(dict(state="blocked", message=str(e)),ensure_ascii=False))
    except Exception:
        print(json.dumps(dict(state="blocked", message="连接受阻，请打开原对话核对"),ensure_ascii=False))
