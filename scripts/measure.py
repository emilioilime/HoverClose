#!/usr/bin/env python3
"""Bounded passive process sample. Does not open/close windows or send keys."""
import json,subprocess,time,statistics,sys
from pathlib import Path
pid=int(subprocess.check_output(['pgrep','-x','HoverClose']).strip())
status=Path.home()/'Library/Logs/HoverClose/status.json'
def read():
    fields=subprocess.check_output(['ps','-p',str(pid),'-o','time=,rss=']).decode().split()
    parts=fields[0].split(':'); cpu=sum(float(x)*60**i for i,x in enumerate(reversed(parts)))
    return {'wall':time.monotonic(),'cpu_seconds':cpu,'rss_mib':int(fields[1])/1024,'status_mtime':status.stat().st_mtime_ns,
            'overview': '总览：' in json.loads(status.read_text()).get('status','')}
samples=[read()]
for _ in range(10):
    time.sleep(2);samples.append(read())
intervals=[100*(b['cpu_seconds']-a['cpu_seconds'])/(b['wall']-a['wall']) for a,b in zip(samples,samples[1:])]
result={'pid':pid,'duration_seconds':samples[-1]['wall']-samples[0]['wall'],
 'cpu_single_core_mean_percent':100*(samples[-1]['cpu_seconds']-samples[0]['cpu_seconds'])/(samples[-1]['wall']-samples[0]['wall']),
 'cpu_min_percent':min(intervals),'cpu_max_percent':max(intervals),
 'rss_mib_min':min(x['rss_mib'] for x in samples),'rss_mib_max':max(x['rss_mib'] for x in samples),
 'observed_status_rewrites':sum(a['status_mtime']!=b['status_mtime'] for a,b in zip(samples,samples[1:])),
 'overview_samples':sum(x['overview'] for x in samples),'samples':samples}
Path(sys.argv[1]).write_text(json.dumps(result,indent=2))
print(json.dumps({k:v for k,v in result.items() if k!='samples'},indent=2))
