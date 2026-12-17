import html,re,hashlib,json,time,sqlite3,sys,uuid,os
from pathlib import Path
def install(g):
 db=g['db'];base=g['base'];save=g['save'];one=g['one']
 db.executescript('create table if not exists turns(turn text primary key,tid text,card integer,state text);create table if not exists cursors(k text primary key,t integer);')
 db.execute("create table if not exists intent(turn text primary key,tid text,kind text,card integer)")
 db.execute("create table if not exists prompted(turn text primary key,stamp integer)")
 def recent(tid):
  return db.execute("select card from turns join cards on cards.id=turns.card where tid=? and json_extract(data,'$.status') not in ('取消跟进','已验收','完成') order by turns.rowid desc limit 1",(tid,)).fetchone()
 def decide(a):
  check=g['check']
  tid=str(uuid.UUID(a['thread']));turn=str(uuid.UUID(a['turn']))
  kind=a['decision'];check(kind in ('new','continue','skip'))
  old=db.execute("select tid,kind,card from intent where turn=?",(turn,)).fetchone()
  if old:
   check(old[0]==tid and old[1]==kind,'本轮已有不同判断')
   if kind=='continue':check(old[2]==a.get('id'))
   return one(old[2]) if old[2] else {'skipped':True}
  row=db.execute("select card,tid,state from turns where turn=?",(turn,)).fetchone()
  if row:check(row[1]==tid)
  key='turn:'+turn
  origin=db.execute("select id from cards where origin=?",(key,)).fetchone()
  cid=None
  if kind=='continue':
   d=one(a['id']);cid=d['id']
   check(d['rev']==a['rev'],'请刷新原卡')
   check(not d['origin'].startswith('monitor:') and d['status'] not in ('完成','取消跟进','已验收'),'不能接续此记录')
  if origin and kind!='new' and origin[0]!=cid:
   prev=one(origin[0])
   check(not prev.get('manual') and prev['status'] not in ('已验收','完成'),'已有人工更新')
   check(not db.execute("select 1 from turns where card=? and turn<>?",(prev['id'],turn)).fetchone(),'已有后续任务')
   prev.update(status='取消跟进',reason='本轮语义判断纠正')
   save(prev,'对话纠错')
  if row and not origin and kind=='skip':check(False,'已有关联，保留原卡')
  if kind=='new':
   title=a.get('fields',{}).get('title','').strip()
   check(2<=len(title)<=36 and not re.search(r'[\n<>@]|https?://|/Users/|密码|验证码|密钥|\d{7}',title),'请提供简短非敏感标题')
   d=one(origin[0]) if origin else dict(origin=key,source='Codex',link='codex://threads/'+tid,status='执行中')
   if 'title' not in d.get('manual',[]):d['title']=title
  if kind!='skip':
   if 'status' not in d.get('manual',[]) and d.get('status') not in ('完成','已验收','取消跟进') and not (kind=='new' and origin and row and row[2]=='completed'):
    d['status']={'completed':'已回复','failed':'异常','interrupted':'异常'}.get(row[2] if row else '', '执行中')
   d=save(d,'对话语义登记');cid=d['id']
   db.execute('insert or replace into turns values(?,?,?,?)',(turn,tid,cid,row[2] if row else 'registered'))
  db.execute("insert into intent values(?,?,?,?)",(turn,tid,kind,cid))
  return d if cid else {'skipped':True}
 g['decide']=decide
 def route(tid,turn,msg,status,answer='',name=''):
  tid=str(uuid.UUID(tid));msg=msg.split("## My request:")[-1].strip()
  msg=html.unescape(msg).strip()
  if msg.startswith('<') or re.fullmatch(r'[\d\s.、，,]+',msg):return 'skip'
  if msg.startswith(("<codex_delegation>","<environment_context>","# AGENTS.md")):return
  if '不用记录' in msg:return 'skip'
  if '任务港查一下' in msg:return 'query'
  force=msg.startswith('记到任务港')
  decision=db.execute('select kind,card from intent where turn=? and tid=?',(turn,tid)).fetchone()
  if decision and decision[0]=='skip':return 'skip'
  prior=db.execute('select card,state from turns where turn=?',(turn,)).fetchone()
  if prior and prior[1]==status:return prior[0]
  keyed=db.execute('select id from cards where origin=?',('turn:'+turn,)).fetchone()
  cid=prior[0] if prior else (keyed[0] if keyed else None)
  if not cid and not force and status=='inProgress' and db.execute("select 1 from prompted where turn=? and stamp>?",(turn,time.time()-120)).fetchone():return 'defer'
  ref=re.search(r'(?:任务港|接续|交接|任务)\s*#(\d+)',msg)
  if not cid and ref:cid=int(ref[1])
  text=msg.strip(' *#。！\n')
  if not cid and not force:
   if len(text)>500 or re.search(r'加入记忆|记忆库|记住我的|以后都|以後都|偏好|只讨论|帮我想想|翻译|怎么回|如何回|怎样回|怎麼回|润色|是什么意思|为什么|不太明白|[？?]$|^(如果|假如|如日後|如日后|例如|比如|请问|解释|想了解|聊聊|有没有|有哪些|有什么|我想问|能否解释)',text):return 'skip'
   follow=re.match(r'^(继续|再加|改成|重试|接着|修改一下|帮我改一下|把它|把他|补充|改一下|换成|只改|不用改|还是不行|按刚才|上面那个|这个改|确认执行|那你再|再帮我改)',text)
   if follow:
    row=recent(tid)
    if row:cid=row[0]
    else:return 'skip'
   elif not re.match(r'^(?:(?:麻烦你|麻烦|请你|请|帮我|给我|帮忙|替我|你来|你帮我|现在|直接|把|将|明天|今天|后天|下周[一二三四五六日]?|周[一二三四五六日])[\s，,]*)*(?:整理|检查|修复|开发|设计|实现|创建|新增|新开|新建|提醒|跟进|安排|核对|清理|导出|制作|生成|部署|安装|打包|规划|准备|制作|做一|做个|写一|写个|撰写|汇总|统计|更新|优化|归档|同步|上传|发布|交办|收集|排查|搭建|重构|重做|迁移|完善|处理|(?:把|将)[^，。]{1,24}(?:整理|改成|导出|归档|更新|上传|做成|转成|保存|汇总))',text):return 'skip'
  label=re.sub(r'^(?:(?:记到任务港|麻烦你|请你|请|帮我|帮忙|你帮我|直接|替我|给我)[， ：:\s]*)+','',text).strip()
  sensitive=re.search(r'密码|密钥|token|secret|身份证|账号|邮箱|验证码|@|https?://|\d{6}|/Users/|api.key|电话|银行卡',msg,re.I)
  label=re.split(r'[，。；！？\n]|(?:做完后|完成后|如果需要)',label)[0].strip()
  label=re.sub(r'^(整理|设计|制作|生成|创建|准备|开发|写|做)(?:一个|一份|一下|一张|一套|个)',r'\1',label)
  if label=='整理清单' and re.search('催|跟进',text):label='整理催办清单'
  label=re.sub(r'^新开(?:个|一个)?对话(?:帮我)?','',label)
  if not cid and not force and (len(label)<3 or len(label)>36 or label in ('优化一下','帮我处理','更新一下','处理一下','做一下','做成那个样子')):return 'skip'
  title='私密交办' if sensitive else label[:36] or '待整理事项'
  if cid:
   try:d=one(cid)
   except ValueError:return 'skip'
  else:
   key='turn:'+turn
   d=dict(title=title,source='Codex',origin=key,link='codex://threads/'+tid,status='执行中')
  if cid and d.get('status') in ('取消跟进','已验收','完成'):return 'skip'
  manual=d.get('manual',[])
  review=bool(re.search(r'交给我验收|(?:等我|让我|需要我|由我|给我|提交|等我来|做完后我来|需要|做完后|完成后)验收|验收后再',msg)) and not re.search('不需要验收|无需验收|不用验收|不用我验收|无需我验收',msg)
  if review:d['reviewRequested']=True
  state={'completed':'已回复' ,'failed':'异常','interrupted':'异常','inProgress':'执行中'}.get(status,'未知')
  if status=='completed':
   if decision and d.get('status') in ('异常','待决策','待验收','等回复','部分收到'):state=d['status']
   elif re.search('等待你确认|等你确认|请确认|需要你确认|需要你批准|请你选择|需要你决定|等待审批|请你授权|等待你的确认',answer) and not re.search('不需要你确认|无需你确认|不用等你确认',answer):state='待决策' 
   elif re.search('尚未完成|无法完成|执行失败|加载失败',answer):state='异常'
   elif d.get('reviewRequested'):state='待验收'
   elif re.search('等待回复|等对方回复',answer):state='等回复'
   elif re.search('已核实|已验证|验证通过|已完成',answer) and re.search('查询|检查|核对',msg) and not re.search('验收|交付|确认|审批',msg):state='完成'
  if '状态' not in manual and 'status' not in manual and d.get('status') not in ('已验收','取消跟进'):d['status']=state
  if not sensitive and not decision:
   for k,pattern in [('owner',r'执行人[：:]([^，。\s]{1,12})'),('due',r'截止[日到：: ]*(\d{4}-\d\d-\d\d)'),('follow',r'跟进[日：: ]*(\d{4}-\d\d-\d\d)')]:
    match=re.search(pattern,msg)
    if match and k not in manual:d[k]=match[1]
  if not sensitive and not decision:
   for k,v in g['understand']['parse'](msg).items():
    if k=='status' and (state not in ('执行中','已回复') or v not in ('等回复','部分收到')):continue
    if k not in manual:d[k]=v
  d=save(d,'Codex 自动登记')
  db.execute('insert or replace into turns values(?,?,?,?)',(turn,tid,d['id'],status))
  return d['id']
 def capture():
  if not (base/'auto.enabled').exists():return
  since=int((base/'since').read_text())
  h=sqlite3.connect((Path.home()/'.codex/thread_history_1.sqlite').as_uri()+'?mode=ro',uri=True)
  h.execute('attach ? as s',((Path.home()/'.codex/state_5.sqlite').as_uri()+'?mode=ro',))
  with db:
   db.execute('begin immediate')
   last=(db.execute("select t from cursors where k='last'").fetchone() or [since])[0]
   start=int(time.time())
   for tid,turn,status,msg,answer in h.execute("""select t.thread_id,t.turn_id,t.status,json_extract(i.item_json,'$.content[0].text'),substr(json_extract(a.item_json,'$.text'),1,350)
   from thread_turns t join s.threads s on s.id=t.thread_id join thread_items i on i.thread_id=t.thread_id and i.turn_id=t.turn_id and i.item_id=t.first_user_item_id
   left join thread_items a on a.thread_id=t.thread_id and a.turn_id=t.turn_id and a.item_id=t.final_agent_item_id
   where t.started_at>=? and (t.started_at>=? or t.completed_at>=? or t.status='inProgress') and s.archived=0 and s.source='vscode' and coalesce(s.thread_source,'')!='subagent' and i.item_type='userMessage' order by t.started_at""",(since,last-90,last-90)):
    if msg:route(tid,turn,msg,status,answer or '')
   db.execute("insert or replace into cursors values('last',?)",(start,))
  h.close()
 return route,capture
