"""Test-only. Refuses keyboard injection unless fixture owns foreground/hit thumbnail."""
import json, subprocess, time
from pathlib import Path
stage=Path('build/fixture-path.txt').read_text().strip()
driver=stage+'/driver'
report=Path('/private/tmp/hc-report.json')
app='/Applications/HoverClose.app/Contents/MacOS/HoverClose'
def inspect():
    return json.loads(subprocess.check_output([app,'--inspect']))['windows']
def fixture(): return json.loads(report.read_text())
def invoke(*args): subprocess.run(list(args),check=True)
# Only switch to the test app; no real user window is a close target.
w=inspect()
if not w:
    invoke('open','-a',stage+'/HoverClose Test Fixture.app')
    time.sleep(.4)
    invoke('open','/System/Applications/Mission Control.app')
    time.sleep(.8)
    w=inspect()
target=next(x for x in w if x['testTitle']=='HoverClose Test Target A' and x['hitSelf'] and x['resolvable'])
r=fixture(); pid=str(r['pid']); before=[x['title'] for x in r['windows']]
assert 'HoverClose Test Front' in before
invoke(driver,pid,'move','overview',str(target['x']),str(target['y']))
time.sleep(.25)
state=json.loads(Path.home().joinpath('Library/Logs/HoverClose/status.json').read_text())
assert state['enabled'],state
invoke(driver,pid,'key','overview','13','1048576','press')
time.sleep(.6)
r=fixture(); after=[x['title'] for x in r['windows']]
result={'before':before,'after':after,'events':r['events'][-6:],'status':state,
        'pass': 'HoverClose Test Target A' not in after and 'HoverClose Test Front' in after and 'HoverClose Test Target B' in after}
Path('build/integration-close-result.json').write_text(json.dumps(result,ensure_ascii=False,indent=2))
print(json.dumps(result,ensure_ascii=False,indent=2))
assert result['pass'], 'Target A must close, Front and B must survive'
