from pathlib import Path
import tempfile,sqlite3,shutil,sys,os,json,subprocess,uuid,time
with tempfile.TemporaryDirectory() as temp:
 base=Path(temp);h=base/'hub';h.mkdir();c=base/'.codex';c.mkdir()
 for n in ['hub.py','capture.py','understand.py']:shutil.copy(n,h)
 env={'HOME':temp,'PATH':'/usr/bin:/bin'}
 def run(mode='capture',payload={}):
  return subprocess.check_output([sys.executable,'-IB',str(h/'hub.py'),mode],input=json.dumps(payload).encode(),env=env)
 (h/'auto.enabled').touch();(h/'since').write_text(str(int(time.time())-20))
 run();assert (h/'health').read_text()!='ok'
 s=sqlite3.connect(c/'state_5.sqlite');s.execute('create table threads(id,source,archived,thread_source)')
 t=sqlite3.connect(c/'thread_history_1.sqlite');t.executescript('create table thread_items(thread_id,turn_id,item_id,item_json,item_type); create table thread_turns(thread_id,turn_id,status,started_at,completed_at,first_user_item_id,final_agent_item_id);')
 def send(i,msg):
  turn=str(uuid.uuid4());t.execute('insert into thread_items values(?,?,?,?,?)',(i,turn,turn,json.dumps(dict(content=[dict(text=msg)])),'userMessage'))
  t.execute('insert into thread_turns values(?,?,?,?,?,?,?)',(i,turn,'inProgress',int(time.time()),None,turn,None));t.commit()
  return turn
 src=[]
 for msg in ['帮我整理测试清单','帮我开发测试工具']:
  i=str(uuid.uuid4())
  s.execute("insert into threads values(?,'vscode',0,'user')",(i,));src.append((i,send(i,msg)))
 s.commit();run();w=sqlite3.connect(h/'work.db')
 def count():return w.execute('select count(*) from cards').fetchone()[0]
 assert count()==2 and (h/'health').read_text()=='ok'
 t.execute("update thread_turns set status='completed',completed_at=?",(int(time.time()),));t.commit()
 run();run();assert count()==2 and w.execute("select count(*) from cards where json_extract(data,'$.status')='已回复'").fetchone()[0]==2
 for msg in ('你好','不用记录 帮我做一个表','任务港查一下','交接任务港 #1','帮我重试任务港 #1'):send(src[1][0],msg)
 run();assert count()==2
 send(src[0][0],'记到任务港 周五跟进');run();assert count()==3
 print('PASS two synthetic input replays / offline backfill / completion / duplicate transfer / skip / force / query / cold restart')
