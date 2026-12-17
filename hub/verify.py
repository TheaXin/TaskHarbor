import json,sys,tempfile,subprocess,shutil,os
from pathlib import Path
with tempfile.TemporaryDirectory() as folder:
 p=Path(folder);h=p/'hub';h.mkdir();shutil.copy(Path(__file__).with_name('hub.py'),h)
 for n in ('capture.py','understand.py'):shutil.copy(Path(__file__).with_name(n),h)
 (p/'source.txt').write_text(folder)
 (p/'feed.json').write_text(json.dumps(dict(issues=[],events=[dict(id=str(i),title='测试',severity='failure',reason='中断',scheduledAt=i,source='Codex') for i in range(3)])))
 def invoke(args,x):
  return json.loads(subprocess.check_output([sys.executable,'-IB',str(h/'hub.py')]+args,input=json.dumps(x).encode(),env={'HOME':folder,'PATH':'/usr/bin:/bin'}))
 def ui(**kw):return invoke(['native'],kw)
 def m(scope,**kw):return invoke(['mcp',scope],dict(id=1,method='tools/call',params=dict(name='harbor_'+scope,arguments=kw)))
 def data(r):return json.loads(r['result']['content'][0]['text'])
 assert 'error' in m('read',op='list')
 for s in ('read','write'):(h/(s+'.enabled')).touch()
 a=ui(op='home')['cards'];assert len(a)==1 and a[0]['count']==3
 assert len(ui(op='history',id=1))==3 and ui(op='home')['cards'][0]['status']=='异常'
 assert 'error' in m('read',op='create',origin='a')
 c=dict(op='create',origin='photo',fields=dict(title='示例门店照片',status='执行中'))
 r=data(m('write',**c));assert data(m('write',**c))==r
 ui(op='create',origin='idea',fields=dict(title='新想法'))
 assert ui(op='get',id=r['id'])['status']=='执行中'
 d=ui(op='update',**r,fields=dict(status='部分收到',missing='仅乙店',follow='2026-12-18',due='2026-12-23'))
 assert d==data(m('read',op='get',id=r['id'])) and d['follow']!=d['due']
 assert 'error' in ui(op='update',**r,fields=dict(title='stale'))
 assert 'error' in m('write',op='update',id=d['id'],rev=d['rev'],fields=dict(missing='覆盖'))
 assert ui(op='restore',id=d['id'],rev=d['rev'],seq=r['rev'])['status']=='执行中'
 assert Path(ui(op='backup')['path']).exists()
 print('PASS merge3 history open persistence duplicate idea partial follow MCP/native access conflict override restore backup')
 b=ui(op='quick',text='明天找小王跟进示例门店照片，还欠乙店、丙店')
 assert b['owner']=='小王' and b['missing']=='乙店、丙店' and 'due' not in b and b['follow']
 b=ui(op='quick',id=b['id'],rev=b['rev'],text='乙店已交')
 assert b['missing']=='丙店'
 b=ui(op='quick',id=b['id'],rev=b['rev'],text='丙店已交')
 assert b['status']=='待验收' and not b['missing']
 print('PASS natural input partial -> only remaining -> review')
