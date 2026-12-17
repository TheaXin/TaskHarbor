import tempfile,runpy,uuid,shutil
from pathlib import Path
with tempfile.TemporaryDirectory() as t:
 p=Path(t)
 for n in ['capture.py','hub.py','understand.py']:shutil.copy(Path(__file__).with_name(n),p)
 h=runpy.run_path(str(p/'hub.py'))
 def submit(msg,answer='',status='completed'):
  tid,turn=str(uuid.uuid4()),str(uuid.uuid4())
  k=h['route'](tid,turn,msg,'inProgress')
  if k=='skip':return k
  h['route'](tid,turn,msg,status,answer)
  return h['one'](k)['status']
 assert submit('帮我设计一个页面','已交付')=='已回复'
 assert submit('帮我整理文件，做完后让我验收','已交付')=='待验收'
 assert submit('帮我整理文件，不需要验收','已完成')=='已回复'
 assert submit('帮我整理文件','请确认是否删除')=='待决策'
 assert submit('帮我整理文件','','failed')=='异常'
 assert submit('帮我整理文件','执行失败')=='异常'
 assert submit('待处理是什么意思？','执行失败')=='skip'
 assert submit('帮我优化待处理和待验收界面','已交付')=='已回复'
 assert submit('帮我检查文件','已核实')=='完成'
 print('PASS 9 intervention cases')
