import tempfile,shutil,runpy,uuid
from pathlib import Path
with tempfile.TemporaryDirectory() as t:
 p=Path(t)
 for n in ['capture.py','hub.py','understand.py']:shutil.copy(Path(__file__).with_name(n),p)
 h=runpy.run_path(str(p/'hub.py'))
 def push(msg):return h['route'](str(uuid.uuid4()),str(uuid.uuid4()),msg,'completed')
 for msg in ['<send_user_message_question_reply>请处理</send_user_message_question_reply>','4','你好','不用记录，帮我整理文件']:
  assert push(msg)=='skip'
 i=push('&#x20;帮我整理测试文件')
 assert h['one'](i)['title']=='整理测试文件'
 h['glance']()
 assert (p/'glance').read_text()==''
 print('PASS noise, entities, widget count')
