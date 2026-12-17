import datetime as dt,re,hashlib
def parse(msg,ref=None):
 today=ref or dt.date.today()
 d={}
 def date(v):
  if v in ['今天','明天','后天','大后天']:return str(today+dt.timedelta(days=['今天','明天','后天','大后天'].index(v)))
  if '周' in v or '星期' in v:
   delta='一二三四五六日天'.index(v[-1])%7-today.weekday()
   return str(today+dt.timedelta(days=delta+(7 if delta<0 or v.startswith('下') else 0)))
  parts=list(map(int,re.findall(r'\d+',v)))
  if len(parts)==3:return str(dt.date(*parts))
  t=dt.date(today.year,*parts)
  return str(t.replace(year=t.year+1) if t<today else t)
 for part in re.split('[，,。；;\\n]',msg):
  for m in re.finditer(r'大后天|今天|明天|后天|下?(?:周|星期)[一二三四五六日天]|\d{4}-\d{2}-\d{2}|\d{1,2}[月/]\d{1,2}日?',part):
   after=part[m.end():];before=part[:m.start()]
   k='due' if re.search(r'(截止|最迟|交付日|限期)[日到为：: ]*$',before) or re.match(r'\s*(前|截止|交齐|交付|完成|提交)',after) else 'follow'
   try:d[k]=date(m[0])
   except ValueError:pass
 for k,pat in [('owner',r'(?:找|交给|请|让|由|执行人[：:])\s*([\w·]{1,16}?)(?:负责|跟进|提交|收集|处理|确认|补交|整理|提供|[，,。 ]|$)'),('missing',r'(?:还欠|尚欠|欠交|还差|只差|未交[：:])\s*([^，,。；;\n]+)'),('project',r'项目[：:]([^，,。]+)'),('requester',r'需求人[：:]([^，,。]+)'),('follower',r'跟进人[：:]([^，,。]+)')]:
  m=re.search(pat,msg)
  if m and not (k=='owner' and re.search('其他应用|重连|系统|软件|所有|重新|这个|不要|进行|设置',m[1])) and not (k=='owner' and m[1] in ('所有','全部','每个','各个','其他','其它','所有的','每一个')) and m[1] not in ('帮我','你','我','帮忙','处理','跟进','确认','提醒我'):d[k]=m[1].strip()
 if re.search('收齐|全部收到|已交齐|提交验收|待验收',msg) and not re.search('没|未|还欠|尚欠',msg):d.update(missing='',status='待验收',follow='',next='验收交付物')
 elif d.get('missing'):d.update(status='部分收到',next='只催欠交项')
 elif re.search('等审批|待确认|待决策',msg):d['status']='待决策'
 elif re.search('等回复|等回覆|等候|催办|催一下|跟进|交给',msg):d['status']='等回复'
 elif d.get('follow') or d.get('due'):d['status']='执行中'
 if re.search('不用跟进|取消跟进',msg):d['status']='取消跟进'
 if msg in ('验收通过','已验收'):d['status']='已验收'
 if msg in ('完成','已完成'):d['status']='完成'
 return d
def quick(a,call,one):
 msg=a['text'].strip()
 d=parse(msg)
 if 'id' in a:
  old=one(a['id'])
  if not d:d['next']=msg
  if old.get('missing') and re.search('已交|已收到',msg) and 'missing' not in d:
   left=[x for x in re.split('[、,， ]+',old['missing']) if x not in msg]
   d.update(missing='、'.join(left),status='部分收到' if left else '待验收')
   if not left:d.update(next='验收交付物',follow='')
  return call(dict(op='update',id=a['id'],rev=a['rev'],fields=d),'本人')
 title=re.split('[，,。]',msg)[0] or msg
 d.update(title=title,source='本机速记')
 if len(title)<len(msg) and not d.get('next'):d['next']=msg[len(title)+1:]
 key=hashlib.sha256((msg+str(d.get('follow',''))+str(d.get('due',''))).encode()).hexdigest()
 return call(dict(op='create',origin='quick:'+key,fields=d),'本人')
