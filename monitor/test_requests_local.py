import datetime as dt
import json
import tempfile
from pathlib import Path
import time
import unittest
import uuid
from unittest.mock import patch

import requests_local as api


class Handoff(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.source = self.root/"monitor"
        self.source.mkdir()
        self.tid = str(uuid.uuid4())
        self.db = patch.object(api, "query",return_value={"archived":0})
        self.db.start()
        self.addCleanup(self.db.stop)
        self.today = dt.date.today()
        now = int(dt.datetime.combine(self.today,dt.time(12)).timestamp())
        clock = patch.object(api.time,"time",return_value=now)
        clock.start()
        self.addCleanup(clock.stop)
        self.now = now
        self.cfg = dict(source=str(self.source.resolve()), daily={"desktop":dict(id=self.tid,label="桌面测试")})
        self.save("routes.json",self.cfg)
        self.save("monitor/settings.json",dict(daily_dir=str(self.source)))
        self.save("monitor/desktop.json",dict(last=str(self.today),status="error"))
        self.calls = []
        self.status = "notLoaded"
        self.turn = "inProgress"
        self.setup_row()

    def save(self, name, obj):
        (self.root/name).write_text(json.dumps(obj))

    def setup_row(self, older=False, pending=False, reason="执行中断或失败"):
        date = self.today-dt.timedelta(days=int(older))
        at = int(dt.datetime.combine(date, dt.time(8)).timestamp())
        key = "mac/desktop@"+str(at)
        kind = "pending" if pending else "failure"
        self.ident = api.digest(key+":"+kind)
        self.row = dict(id=self.ident,source="Mac",title="桌面整理",scheduledAt=at,severity=kind,
                        reason=reason,action="do not send this arbitrary text")
        self.state = dict(last=self.now,errors={})
        self.state["pending" if pending else "failures"] = {key:self.row}
        self.save("monitor/status.json",self.state)
        self.inbox = dict(records={self.ident:self.row},decisions={})
        self.save("inbox.json",self.inbox)
        self.route = api.routes(self.root)[self.ident]

    def call(self, method, args):
        self.calls.append(method)
        self.assertEqual(args["threadId"],self.tid)
        if method == "turn/start":
            self.assertEqual(list(args),["threadId","input"])
            self.assertNotIn(self.row["action"],args["input"][0]["text"])
            if self.turn is None:
                raise TimeoutError()
            return dict(turn=dict(id="run",status=self.turn))
        if method == "thread/resume":
            status = self.status = "idle"
        else:
            self.assertEqual(method,"thread/read")
            status = self.status
        return dict(thread=dict(id=self.tid,ephemeral=False,status=dict(type=status),updatedAt=100))

    def submit(self, probe=False):
        return api.submit(self.ident,self.route["fingerprint"],self.call,probe=probe,root=self.root)

    def test_retry_permits_authorized_moves_after_failed_day(self):
        text=self.route["prompt"]
        for phrase in ("直接按原授权","单独补做失败步骤","保留原标记和互斥锁保护","无需重复确认","删除保护","不外发"):
            self.assertIn(phrase,text)
        self.assertNotIn("先给我预览并等待确认",text)
        self.setup_row(pending=True)
        self.assertNotIn("直接执行",self.route["prompt"])
        self.assertIn("不重跑，不修改",self.route["prompt"])

    def test_loaded_skips_writer(self):
        self.status="idle"
        self.assertEqual(self.submit()["state"],"sent")
        self.assertEqual(self.calls,["thread/read","thread/read","turn/start"])

    def busy_writer(self, after):
        def call(method, args):
            if method=="thread/resume":
                self.calls.append(method)
                raise api.WriterBusy("busy")
            return self.call(method,args)
        with patch.object(api.time,"sleep",side_effect=after):
            return api.submit(self.ident,self.route["fingerprint"],call,root=self.root)

    def test_writer_released_single_delivery(self):
        result=self.busy_writer(lambda _:setattr(self,"status","idle"))
        self.assertEqual(result["state"],"sent")
        self.assertEqual(self.calls.count("turn/start"),1)

    def test_writer_stays_busy(self):
        waits=[]
        self.assertRaises(api.WriterBusy,self.busy_writer,waits.append)
        self.assertEqual(waits,[2,5,10])
        self.assertNotIn("turn/start",self.calls)
        self.assertFalse((self.root/"requests").exists())

    def test_no_late_delivery_after_sleep(self):
        self.assertRaises(api.Blocked,self.busy_writer,lambda _:setattr(api.time.time,"return_value",self.now+60))
        self.assertNotIn("turn/start",self.calls)

    def test_stop_when_busy_or_resolved(self):
        self.assertRaises(api.Blocked,self.busy_writer,lambda _:setattr(self,"status","active"))
        self.status="notLoaded"
        self.assertRaises(api.Blocked,self.busy_writer,lambda _:self.save("monitor/desktop.json",
                          dict(last=str(self.today),status="ok")))
        self.assertNotIn("turn/start",self.calls)

    def test_changed_on_first_load(self):
        old=self.call
        def changed(method,args):
            result=old(method,args)
            if self.status=="idle": result["thread"]["updatedAt"]=101
            return result
        self.call=changed
        self.assertRaises(api.Blocked,self.submit)
        self.assertNotIn("turn/start",self.calls)

    def test_new_progress_during_wait(self):
        old=self.call
        def changed(method,args):
            result=old(method,args)
            if self.status=="idle": result["thread"]["updatedAt"]=101
            return result
        self.call=changed
        self.assertRaises(api.Blocked,self.busy_writer,lambda _:setattr(self,"status","idle"))
        self.assertNotIn("turn/start",self.calls)

    def test_probe_never_resumes(self):
        self.assertTrue(self.route["retry"])
        self.assertEqual(self.submit(True)["state"],"checked")
        self.assertEqual(self.calls,["thread/read"])
        self.assertFalse((self.root/"requests").exists())

    def test_once(self):
        self.assertEqual(self.submit()["state"],"sent")
        self.assertRaises(api.Blocked,self.submit)
        self.assertEqual(self.calls,["thread/read","thread/resume","thread/read","turn/start"])
        self.assertFalse(api.read(self.root/"inbox.json")["decisions"])
        self.assertEqual(api.routes(self.root)[self.ident]["receipt"],"sent")

    def test_lost_reply_no_resend(self):
        self.turn = None
        self.assertEqual(self.submit()["state"],"unknown")
        self.assertRaises(api.Blocked,self.submit)
        self.assertEqual(self.calls.count("turn/start"),1)

    def test_history_or_pending_not_retry(self):
        for params in (dict(older=True),dict(pending=True),dict(reason="部分未完成"),dict(reason="原通知提交失败")):
            self.setup_row(**params)
            self.assertFalse(self.route["retry"])
            self.assertIn("不重跑",self.route["prompt"])

    def test_review_and_retry_share_one_slot(self):
        self.setup_row(pending=True)
        self.assertEqual(self.submit()["state"],"sent")
        self.setup_row()
        self.assertRaises(api.Blocked,self.submit)
        self.assertEqual(self.calls.count("turn/start"),1)

    def test_handled_pending_cannot_bypass(self):
        self.setup_row(pending=True)
        handled=self.ident
        self.setup_row()
        self.inbox["decisions"][handled]=self.now
        self.save("inbox.json",self.inbox)
        self.assertRaises(api.Blocked,self.submit)

    def test_running_late_or_recovered(self):
        for status in ("started", "ok"):
            self.save("monitor/desktop.json",dict(last=str(self.today),status=status))
            self.assertEqual(api.routes(self.root)[self.ident]["receipt"],"locked")
        self.setup_row(pending=True,reason="仍显示运行中，待核对")
        self.assertRaises(api.Blocked,self.submit)

    def test_active_prevents_send(self):
        self.status = "active"
        self.assertRaises(api.Blocked,self.submit)
        self.assertEqual(self.calls,["thread/read"])

    def test_bad_destination_and_handled_blocked(self):
        self.cfg["daily"]["desktop"]["id"] = str(uuid.uuid4())
        self.save("routes.json",self.cfg)
        self.assertRaises(api.Blocked,self.submit)
        self.cfg["daily"]["desktop"]["id"] = self.tid
        self.save("routes.json",self.cfg)
        self.inbox["decisions"][self.ident]=self.now
        self.save("inbox.json",self.inbox)
        self.assertRaises(api.Blocked,self.submit)
        self.assertEqual(self.calls,[])

    def test_changed_after_render(self):
        self.save("monitor/desktop.json",dict(last=str(self.today),status="ok"))
        self.assertRaises(api.Blocked,self.submit)
        self.assertEqual(self.calls,[])

    def test_stale(self):
        self.state["last"] -= 1600
        self.save("monitor/status.json",self.state)
        self.assertRaises(api.Blocked,self.submit)
        self.assertFalse(api.routes(self.root)[self.ident]["retry"])

    def test_refuse_unknown_source(self):
        self.row["source"]="ChatGPT"
        self.save("monitor/status.json",self.state)
        self.save("inbox.json",self.inbox)
        self.assertFalse(api.routes(self.root))

    def test_codex_target(self):
        self.cfg["codex"]=True
        self.save("routes.json",self.cfg)
        at=self.row["scheduledAt"]
        token="codex/do-work/a-turn@"+str(at)
        row=dict(self.row,id=api.digest(token+":failure"),source="Codex",title="测试周报")
        sig=["rule",self.tid,101]
        self.save("monitor/status.json",dict(last=self.now,failures={token:row},
            jobs={"codex/do-work":dict(sig=sig,start=at)}))
        self.save("inbox.json",dict(records={row["id"]:row},decisions={}))
        j=dict(kind="heartbeat",name="测试周报",rrule="rule",target_thread_id=self.tid,created_at=101)
        with patch.object(api,"query",side_effect=[j,{"archived":0},{"status":"failed","newer":0}]):
            route=api.routes(self.root)[row["id"]]
            self.assertTrue(route["retry"])
            self.assertEqual(route["thread"],self.tid)
            self.assertIn("do-work",route["prompt"])
            self.assertNotIn("仅核对本对话",route["prompt"])
            self.assertIn("实际补做",route["prompt"])
        for status, newer in (("failed",1),("inProgress",0),("completed",0)):
            with patch.object(api,"query",side_effect=[j,{"archived":0},{"status":status,"newer":newer}]):
                route=api.routes(self.root)[row["id"]]
                self.assertEqual(bool(route["receipt"]), status != "completed")
                if status=="completed": self.assertFalse(route["retry"])
        j["target_thread_id"]=str(uuid.uuid4())
        with patch.object(api,"query",return_value=j):
            self.assertFalse(api.routes(self.root))


    def history_db(self):
        import sqlite3
        cx=sqlite3.connect(self.root/"thread_history_1.sqlite")
        self.addCleanup(cx.close)
        cx.executescript("""
            CREATE TABLE thread_turns(thread_id text,turn_id text,status text,started_at integer,
                completed_at integer,final_agent_item_id text);
            CREATE TABLE thread_items(thread_id text, turn_id text, item_type text,item_id text,item_json text);
        """)
        patcher=patch.object(api,"CODEX",self.root)
        patcher.start()
        self.addCleanup(patcher.stop)
        return cx

    def add_turn(self,cx,turn,status,text="",prompt=None):
        cx.execute("insert into thread_turns values(?,?,?,?,?,?)",
            (self.tid,turn,status,self.now,self.now if status=="completed" else None,"ans" if text else None))
        if text:
            cx.execute("insert into thread_items values(?,?,?,?,?)",
                (self.tid,turn,"agentMessage","ans",json.dumps({"text":text})))
        if prompt:
            cx.execute("insert into thread_items values(?,?,?,?,?)",
                (self.tid,turn,"userMessage","msg",json.dumps({"content":[dict(type="text",text=prompt)]})))
        cx.commit()

    def outcome(self):
        return api.dashboard(self.root)["history"][0]["info"]["code"]

    def test_independent_result_outlives_incident(self):
        cx=self.history_db()
        self.submit()
        self.assertEqual(self.outcome(),"sent")
        self.add_turn(cx,"run","inProgress")
        self.assertEqual(self.outcome(),"running")
        self.save("monitor/status.json",dict(last=self.now))
        self.save("inbox.json",dict(records={},decisions={}))
        self.add_turn(cx,"unrelated","completed","【任务港·补做成功】")
        self.assertEqual(self.outcome(),"running")
        cx.execute("delete from thread_turns where turn_id='run'")
        self.add_turn(cx,"run","completed","等待预览\n【任务港·等待确认】")
        self.assertEqual(self.outcome(),"approval")
        cx.execute("delete from thread_turns")
        cx.commit()
        self.assertEqual(self.outcome(),"approval")

    def test_final_outcomes(self):
        for line,code in (("【任务港·补做成功】","success"), ("【任务港·此前已完成】","already"),
                          ("【任务港·未完成】","failed"), ("【任务港·待核实】","uncertain"),
                          ("【任务港·补做成功】\n实际还在等待","uncertain"), ("回复完成","uncertain")):
            self.assertEqual(api.report_turn("completed",True,line,1)["code"],code)
            self.assertEqual(api.report_turn("completed",False,line,1)["code"],"review")
        for status in ("failed","interrupted"):
            self.assertEqual(api.report_turn(status,True,"【任务港·补做成功】",1)["code"],"failed")

    def test_review_cannot_attach_to_upgraded_event(self):
        cx=self.history_db()
        self.setup_row(pending=True)
        first=self.ident
        self.submit()
        self.setup_row()
        self.add_turn(cx,"run","completed","【任务港·补做成功】")
        dash=api.dashboard(self.root)
        self.assertEqual(dash["history"][0]["ident"],first)
        self.assertEqual(self.outcome(),"review")
        self.assertNotIn("feedback",dash["routes"][self.ident])
        self.assertRaises(api.Blocked,self.submit)

    def test_legacy_requires_exact_match(self):
        cx=self.history_db()
        self.setup_row(pending=True)
        (self.root/"requests").mkdir()
        self.save("requests/"+self.route["key"],dict(accepted=True,at=self.now))
        self.add_turn(cx,"other","completed","unrelated","wrong")
        self.assertFalse(api.dashboard(self.root)["history"])
        self.add_turn(cx,"right","completed","done",self.route["prompt"])
        self.assertEqual(self.outcome(),"review")

    def test_manual_is_not_delivery(self):
        cx=self.history_db()
        r=self.route
        api.save_block(self.root,r,"对话被占用",self.now)
        self.assertEqual(self.outcome(),"blocked")
        with patch.object(api,"connection",side_effect=AssertionError):
            api.perform(["manual",self.ident,r["fingerprint"]],self.root)
        self.assertFalse(self.calls)
        self.assertEqual(self.outcome(),"manual")
        self.add_turn(cx,"wrong","completed","【任务港·补做成功】","other")
        self.assertEqual(self.outcome(),"manual")
        self.add_turn(cx,"manual","completed","【任务港·补做成功】",r["prompt"])
        self.assertEqual(self.outcome(),"success")
        self.assertRaises(api.Blocked,self.submit)

    def test_preflight_failure_stored_without_send(self):
        import contextlib
        self.history_db()
        self.status="active"
        with patch.object(api,"connection",return_value=contextlib.nullcontext(self.call)):
            reply=api.perform(["send",self.ident,self.route["fingerprint"]],self.root)
        self.assertEqual(self.calls,["thread/read"])
        self.assertEqual(reply["state"],"blocked")
        self.assertEqual(self.outcome(),"blocked")
        self.assertFalse((self.root/"requests").exists())


if __name__=="__main__":
    unittest.main()
