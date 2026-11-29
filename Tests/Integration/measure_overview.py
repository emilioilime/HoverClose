import json,time,tempfile,subprocess,sys
from pathlib import Path
stage=Path('build/fixture-path.txt').read_text().strip()
work=Path(tempfile.mkdtemp(prefix='HoverClose-perf.',dir='/private/tmp'))
report=work/'report.json'; commands=work/'command.json'
exe='/Applications/HoverClose.app/Contents/MacOS/HoverClose'
driver=stage+'/driver';pid=None
r=lambda:json.loads(report.read_text())
def inspect(): return json.loads(subprocess.check_output([exe,'--inspect']))['windows']
def run(*a): subprocess.run([str(x) for x in a],check=True)
def thumb(ws): return next((w for w in ws if w['identifier'].startswith('local.emilio.HoverCloseTestFixture.space.') and w['hitSelf'] and w['resolvable']),None)
try:
 run('open','-n',stage+'/HoverClose Test Fixture.app','--args',report,commands)
 for _ in range(100):
  if report.exists(): break
  time.sleep(.1)
 pid=str(r()['pid'])
 if not inspect(): run('open','/System/Applications/Mission Control.app')
 t=None
 for _ in range(60):
  t=thumb(inspect())
  if t: break
  time.sleep(.2)
 assert t,'No fixture thumbnail'
 snapshot=inspect()
 Path(sys.argv[1]+'.resolution.json').write_text(json.dumps([w for w in snapshot if 'uuremote' in w['identifier'] or 'HoverCloseTestFixture' in w['identifier']],indent=2))
 run(driver,pid,'move','overview',str(t['x']),str(t['y']))
 time.sleep(.5)
 run('python3','scripts/measure.py',sys.argv[1])
finally:
 if pid:
  t=thumb(inspect())
  if t:
   run(driver,pid,'move','overview',str(t['x']),str(t['y']))
   run(driver,pid,'key','overview','53','0','press')
  commands.write_text(json.dumps({'sequence':987654,'command':'quit'}))
