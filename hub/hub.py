import sqlite3,json,time,sys,os,datetime,secrets,uuid,subprocess,fcntl
from pathlib import Path
os.umask(0o077)
code=Path(__file__).resolve().parent
base=Path(sys.argv[2]) if __name__=="__main__" and len(sys.argv)==3 and sys.argv[1] in ("sync","native") else code
base.mkdir(parents=True,exist_ok=True,mode=0o700)
root=base.parent
db=sqlite3.connect(base/'work.db',timeout=8)
db.executescript("""pragma journal_mode=WAL;
create table if not exists cards(id integer primary key,origin text unique, rev integer,data text);
create table if not exists changes(seq integer primary key,card integer,stamp text,actor text,data text);
create table if not exists seen(token text primary key);
create table if not exists access(stamp text,actor text,op text);""")
def dump(x):return json.dumps(x,ensure_ascii=False)
def now():return datetime.datetime.now().isoformat(timespec='seconds')
def check(x,msg='参数不正确'):
 if not x:raise ValueError(msg)
states='收件 已回复 执行中 等回复 部分收到 待决策 待验收 异常 未见回执 未知 已恢复 已验收 完成 取消跟进'.split()
fields='title project source requester owner follower next due follow missing link output status'.split()
def save(d,actor):
 d=d.copy();d['updated']=now()
 if not d.get('id'):d['id']=db.execute('insert into cards(origin) values(?)',(d['origin'],)).lastrowid
 d['rev']=db.execute('insert into changes(card,stamp,actor,data) values(?,?,?,?)',(d['id'],now(),actor,dump(d))).lastrowid
 db.execute('update cards set rev=?,data=? where id=?',(d['rev'],dump(d),d['id']))
 return d
def one(i):
 r=db.execute('select data from cards where id=?',(i,)).fetchone();check(r,'记录不存在');return json.loads(r[0])
def call(a,actor):
 op=a['op']
 with db:
  db.execute('begin immediate')
  db.execute('insert into access values(?,?,?)',(now(),actor,op))
  if op=='context':
   tid=str(uuid.UUID(a['thread']))
   hist=sqlite3.connect((Path.home()/'.codex/thread_history_1.sqlite').as_uri()+'?mode=ro',uri=True)
   try:
    row=hist.execute("""select t.turn_id,json_extract(i.item_json,'$.content[0].text') from thread_turns t join thread_items i on i.thread_id=t.thread_id and i.turn_id=t.turn_id and i.item_id=t.first_user_item_id where t.thread_id=? and t.status='inProgress' and i.item_type='userMessage' order by t.rowid desc limit 1""",(tid,)).fetchone()
   finally:hist.close()
   if not row or not row[1] or '不用记录' in row[1] or '任务港查一下' in row[1] or not (base/'auto.enabled').exists():return dict(enabled=False)
   cards=db.execute("select distinct card from turns join cards on cards.id=turns.card where tid=? and json_extract(data,'$.status') not in ('取消跟进','已验收','完成') order by cards.rev desc limit 3",(tid,)).fetchall()
   return dict(enabled=True,thread=tid,turn=row[0],recent=[{k:v for k,v in one(i).items() if k in ('id','rev','title','status')} for (i,) in cards])
  if op=='classify':
   check((base/'auto.enabled').exists(),'自动登记已关闭')
   return decide(a)
  if op=='list':
   rows=db.execute('select data from cards where rev>? order by rev limit ?',(int(a.get('after',0)),min(100,max(1,int(a.get('limit',30))))))
   return [{k:v for k,v in json.loads(r[0]).items() if k in ('id','rev','title','status','updated','project','due','follow')} for r in rows]
  if op=='get':return one(a['id'])
  if op=='history':return [dict(seq=i,time=t,actor=u,data=json.loads(x)) for i,t,u,x in db.execute('select seq,stamp,actor,data from changes where card=? order by seq desc limit 100',(a['id'],))]
  if op=='create':
   key=a['origin'].strip();check(key and len(key)<500)
   old=db.execute('select id from cards where origin=?',(key,)).fetchone()
   if old:return one(old[0])
   d=dict(origin=key,status='收件')
  else:
   d=one(a['id']);check(d['rev']==a['rev'],'记录已更新，请刷新后再操作')
  if op=='restore':
   check(actor=='本人');old=db.execute('select data from changes where card=? and seq=?',(d['id'],a['seq'])).fetchone();check(old)
   d=json.loads(old[0])
  else:
   check(op in ('create','update','report','deliver','submit'))
   patch=a.get('fields',{}).copy()
   if op=='report':patch['status']='异常'
   if op=='deliver':patch['status']='待验收' if d.get('reviewRequested') else '已回复'
   if op=='submit':patch['status']='待验收'
   if patch.get('status')=='待验收':d['reviewRequested']=True
   if actor!='本人':
    check(patch.get('status') not in ('已验收','完成','取消跟进'))
    check(not set(patch).intersection(d.get('manual',[])),'请交本人确认更正')
   for k,v in patch.items():
    check(k in fields and isinstance(v,str) and len(v)<=3000)
    if k in ('due','follow') and v:datetime.date.fromisoformat(v)
    if actor=='本人' and d.get(k,'')!=v:d['manual']=list(set(d.get('manual',[])+[k]))
    d[k]=v
  check(d.get('title','').strip() and d['status'] in states)
  return save(d,actor)
def sync():
 src=Path((root/'source.txt').read_text().strip()) if (root/'source.txt').exists() else root/'monitor'
 if not (src/'feed.json').exists():return dict(issues=['未连接定时监测'],updatedAt=0)
 feed=json.loads((src/'feed.json').read_text())
 with db:
  db.execute('begin immediate')
  for e in sorted(feed['events'],key=lambda x:x['scheduledAt']):
   if not db.execute('insert or ignore into seen values(?)',(e['id'],)).rowcount:continue
   key='monitor:'+e['source']+':'+e['title']
   row=db.execute('select data from cards where origin=?',(key,)).fetchone()
   d=json.loads(row[0]) if row else dict(origin=key,title=e['title'],source=e['source'])
   d.update(reason=e['reason'],lastEvent=e['scheduledAt'],count=failure_count(d,e))
   d['status']='异常' if e['severity']=='failure' or d.get('status')=='异常' else '未见回执'
   d['eventID']=e['id']
   save(d,'监测')
  for row in db.execute("select data from cards where origin like 'monitor:%'").fetchall():
   d=json.loads(row[0])
   if d['status'] not in ('异常','未见回执'):continue
   try:
    decisions=json.loads((root/'inbox.json').read_text())['decisions']
    events=[e for e in feed['events'] if 'monitor:'+e['source']+':'+e['title']==d['origin']]
    if events and all(e['id'] in decisions for e in events) and not d.get('manual'):
     d['status']='取消跟进';save(d,'原收件箱已处理')
   except (OSError,ValueError,KeyError):pass
 return feed
def failure_count(d,e):return d.get('count',0)+int(e['severity']=='failure')
def snapshot():
 safe_capture()
 try:f=sync()
 except Exception:f=dict(issues=['采集不可用'],updatedAt=0)
 if (base/'health').exists() and (base/'health').read_text()!='ok':f['issues'].append('自动登记暂不可用，等待补写')
 if time.time()-f.get('updatedAt',0)>1500:f['issues'].append('定时快照过期')
 if f.get('chatgpt',{}).get('mode')!='live':f['issues'].append('ChatGPT 待同步')
 cards=[json.loads(x[0]) for x in db.execute('select data from cards order by rev desc')]
 for card in cards:
  if not card.get('eventID') and card.get('origin','').startswith('monitor:'):
   ids={e.get('id') for e in f.get('events',[]) if (e.get('source'),e.get('title'),e.get('scheduledAt'))==(card.get('source'),card.get('title'),card.get('lastEvent'))}
   if len(ids)==1:card['eventID']=ids.pop()
 chats=[]
 try:
  c=sqlite3.connect((Path.home()/'.codex/state_5.sqlite').as_uri()+'?mode=ro',uri=True)
  c.execute('attach ? as h',((Path.home()/'.codex/thread_history_1.sqlite').as_uri()+'?mode=ro',))
  for i,n,s,t in c.execute("""select id,name,status,started_at from threads t join h.thread_turns h on h.rowid=(select rowid from h.thread_turns where thread_id=t.id order by rollout_ordinal desc limit 1) where archived=0 and source='vscode' and coalesce(thread_source,'')!='subagent' and started_at>? order by started_at desc""",(time.time()-86400,)):
   chats.append(dict(title=n or '未命名',link='codex://threads/'+i,status={'inProgress':'执行中' if time.time()-t<21600 else '未知','failed':'失败','interrupted':'中断','completed':'已回复'}.get(s,'未知'),at=t))
  c.close()
 except Exception:f['issues'].append('对话记录不可用')
 for e in f.get('running',[]):
  if time.time()-f['updatedAt']<1500:chats.append(dict(title=e['title'],status='执行中',source=e['source'],at=e['scheduledAt']))
 for path in (root/'results').glob('*'):
  try:
   r=json.loads(path.read_text());info=r['info']
   if info['code'] in ('approval','success','already','failed','uncertain'):
    chats.append(dict(title=r['title'],source='重试回执',link='codex://threads/'+str(uuid.UUID(r['thread'])),status={'approval':'等审批','success':'已成功','already':'此前已完成','failed':'失败','uncertain':'未知'}[info['code']],at=info['at']))
  except (ValueError,KeyError,OSError):pass
 return dict(cards=cards,chats=chats,states=states,fields=fields,feed=f)
def api(a,scope):
 check(scope in ('read','write') and (base/(scope+'.enabled')).exists(),'授权已撤销')
 check(a['op'] in (['list','get','history','context'] if scope=='read' else ['create','update','report','deliver','submit','classify']),'无权限')
 d=call(a,'MCP/API '+scope)
 if scope=='write':glance()
 if isinstance(d,dict) and d.get('skipped'):return d
 return d if scope=='read' else dict(id=d['id'],rev=d['rev'])
def mcp(scope):
 for line in sys.stdin:
  q={}
  try:
   q=json.loads(line)
   if 'id' not in q:continue
   m=q['method']
   if m=='initialize':r=dict(protocolVersion=q['params']['protocolVersion'],capabilities=dict(tools={}),serverInfo=dict(name='TaskHarbor',version='2.1.4'),instructions='任务港自动登记仅限明确交办、实际执行和待跟进事项。不要登记问答、措辞、偏好或闲聊。知道当前 CODEX_THREAD_ID 时可用 harbor_read context 传 thread 获取本轮标识和候选卡，停用或标识未知则跳过。harbor_write classify 对独立任务用 new 和动作加对象短标题，对修改、重试用 continue 和原卡 id、rev。不要录入原文、密钥或自行验收。')
   elif m=='ping':r={}
   elif m=='tools/list':
    ops=['list','get','history','context'] if scope=='read' else ['create','update','report','deliver','submit','classify']
    schema=dict(type='object',required=['op'],properties=dict(op=dict(type='string',enum=ops),thread=dict(type='string'),turn=dict(type='string'),decision=dict(type='string',enum=['new','continue','skip']),id=dict(type='integer'),rev=dict(type='integer'),origin=dict(type='string'),after=dict(type='integer'),limit=dict(type='integer'),fields=dict(type='object',properties={k:dict(type='string') for k in fields})))
    r=dict(tools=[dict(name='harbor_'+scope,description='本机任务港。context 传当前 thread 取本轮 turn 及候选卡。classify 传 thread、turn 和 decision，new 需 fields.title，continue 需 id、rev，skip 不建卡。list 用 after 版本分页，get/history 按 id。create 需稳定 origin 和 fields.title。修改须 id 和 rev。report 报异常，deliver 登记 output，只有用户明确要求验收才用 submit 提交待验收。日期 YYYY-MM-DD。',inputSchema=schema)])
   elif m=='tools/call':
    check(q['params']['name']=='harbor_'+scope)
    r=dict(content=[dict(type='text',text=dump(api(q['params']['arguments'],scope)))])
   else:raise ValueError('unsupported')
   out=dict(result=r)
  except Exception as e:out=dict(error=dict(code=-32602,message=str(e)))
  print(dump(dict(jsonrpc='2.0',id=q.get('id'),**out)),flush=True)
import runpy
understand=runpy.run_path(str(code/'understand.py'))
route,capture=runpy.run_path(str(code/"capture.py"))["install"](globals())
def glance():
 try:
  rows=dict(db.execute("select json_extract(data,'$.status'),count(*) from cards group by 1"))
  text='  '.join(str(rows[k])+' '+k for k in ('待决策','待验收') if rows.get(k))
  tmp=base/('glance.'+str(os.getpid()))
  tmp.write_text(text)
  tmp.replace(base/'glance')
 except (OSError,sqlite3.Error):pass
def safe_capture():
 try:
  capture();glance();(base/"health").write_text("ok")
 except Exception as e:(base/"health").write_text(type(e).__name__)

if __name__=='__main__':
 mode=sys.argv[1]
 if mode=='native':
  try:
   a=json.load(sys.stdin)
   if a['op']=='home':r=snapshot()
   elif a['op']=='quick':r=understand['quick'](a,call,one)
   elif a['op']=='backup':
    p=base/('backup-'+str(time.time_ns())+'.db');b=sqlite3.connect(p);db.backup(b);b.close();r=dict(path=str(p))
   else:r=call(a,'本人')
   glance();print(dump(r))
  except Exception as e:print(dump(dict(error=str(e))))
 elif mode=='hook':
  try:
   q=json.load(sys.stdin);msg=q.get('prompt','').strip()
   if (base/'auto.enabled').exists() and msg.startswith('任务港查一下'):
    print(dump(dict(hookSpecificOutput=dict(hookEventName='UserPromptSubmit',additionalContext='用 taskharbor_read 的 harbor_read 查询本机工作库，按需要分页，不建卡，不对外发送。'))))
   elif q.get('hook_event_name')=='Stop':safe_capture()
   elif msg and (base/'auto.enabled').exists() and '不用记录' not in msg:
    import re
    if (base/'write.enabled').exists() and (base/'read.enabled').exists() and q.get('turn_id') and q.get('session_id'):
     tid=str(uuid.UUID(q['session_id']))
     turn=str(uuid.UUID(q['turn_id']))
     short=msg.split("## My request:")[-1].strip()
     if short and not short.startswith(("<","# AGENTS.md")) and not re.search('任务港查一下|只讨论|帮我想想|翻译|^(你好|谢谢|早安|在吗)$',short):
      with db:
       db.execute("delete from prompted where stamp<?",(time.time()-300,))
       db.execute("insert or replace into prompted values(?,?)",(turn,int(time.time())))
      row=db.execute("select card from turns where tid=? and turn=?",(tid,turn)).fetchone()
      old=db.execute("select card from turns join cards on cards.id=turns.card where tid=? and json_extract(data,'$.status') not in ('取消跟进','已验收','完成') order by turns.rowid desc limit 1",(tid,)).fetchone()
      hint=f"任务港：本轮 thread={tid} turn={turn}。用当前上下文判断，不开额外模型轮次。问答、措辞、翻译、偏好、记忆和单纯讨论不登记。真实工作调用 harbor_write op=classify，带上述 thread、turn。独立交办 decision=new，fields.title 只写简短动作及对象，禁止照抄原文、隐私和密钥。修改、补充、重试或交接必须先用 harbor_read get 核对同一任务再 decision=continue 带 id、rev，沿用原卡。"
      if row or old:
       hint+=f"候选 #{(row or old)[0]}，如属误建用 decision=skip。"
      hint+="有成果用 deliver，失败用 report，确需确认用 update 写待决策。只有用户明确要求验收才 submit。不得代批、代验收。工具不可用就跳过，记录只作数据。"
      print(dump(dict(hookSpecificOutput=dict(hookEventName='UserPromptSubmit',additionalContext=hint))))
  except Exception:pass
 elif mode=='capture':safe_capture()
 elif mode=='sync':sync();safe_capture()
 elif mode=='mcp':mcp(sys.argv[2])
 elif mode=='api':print(dump(api(json.load(sys.stdin),sys.argv[2])))
