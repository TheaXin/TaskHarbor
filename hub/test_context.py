import tempfile,runpy,shutil,uuid,subprocess,json,sys
from pathlib import Path
with tempfile.TemporaryDirectory() as t:
 p=Path(t)
 for n in ('hub.py','understand.py','capture.py'):shutil.copy(n,p)
 for n in ('read','write','auto'):(p/(n+'.enabled')).touch()
 h=runpy.run_path(str(p/'hub.py'))
 tid,turn=str(uuid.uuid4()),str(uuid.uuid4())
 def hint(text):
  return subprocess.check_output([sys.executable,'-IB',str(p/'hub.py'),'hook'],input=json.dumps(dict(hook_event_name='UserPromptSubmit',session_id=tid,turn_id=turn,prompt=text)).encode()).decode()
 assert turn in hint('没有看到测试页面')
 assert not hint('不用记录，帮我做个表')
 assert 'harbor_read' in hint('任务港查一下')
 assert not hint('你好')
 k=h['api'](dict(op='create',origin='turn:'+turn,fields=dict(title='补齐台账',source='Codex',status='执行中')),'write')
 for state in ('inProgress','completed','completed'):
  assert h['route'](tid,turn,'没有看到测试页面',state)==k['id']
 assert h['db'].execute('select count(*) from cards').fetchone()[0]==1
 assert h['one'](k['id'])['status']=='已回复'
 print('PASS hook context, opt-out, query, dedup & lifecycle')
