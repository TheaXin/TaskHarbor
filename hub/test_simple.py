import tempfile,runpy,datetime,shutil
from pathlib import Path
with tempfile.TemporaryDirectory() as t:
 p=Path(t)
 for n in ['capture.py','hub.py','understand.py']:shutil.copy(Path(__file__).with_name(n),p)
 h=runpy.run_path(str(p/'hub.py'))
 def apply(**kw):return h['call'](kw,'本人')
 d=apply(op='create',origin='test',fields=dict(title='测试',status='待验收'))
 for patch in [dict(follow=str(datetime.date.today()+datetime.timedelta(days=1))),dict(status='已验收')]:
  r=apply(op='update',id=d['id'],rev=d['rev'],fields=patch)
  assert all(r[k]==v for k,v in patch.items())
  try:apply(op='update',id=d['id'],rev=d['rev'],fields=patch)
  except ValueError:pass
  else:raise AssertionError
  d=apply(op='restore',id=r['id'],rev=r['rev'],seq=d['rev'])
  assert d['status']=='待验收' and not d.get('follow')
 print('PASS snooze, accept, undo, conflict')
