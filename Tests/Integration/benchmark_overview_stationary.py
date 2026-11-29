#!/usr/bin/env python3
"""Measure HoverClose while Mission Control is open over a disposable test window."""
import ctypes
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time

root=Path(__file__).resolve().parents[2]
stage=Path((root/'build/fixture-path.txt').read_text().strip())
fixture=stage/'HoverClose Test Fixture.app'
driver=stage/'driver'
app=Path('/Applications/HoverClose.app/Contents/MacOS/HoverClose')
status_path=Path.home()/'Library/Logs/HoverClose/status.json'
work=Path(tempfile.mkdtemp(prefix='HoverClose-overview-benchmark.',dir='/private/tmp'))
report=work/'report.json'
commands=work/'command.json'
out=root/'build/performance/overview-stationary.json'

class Usage(ctypes.Structure):
    _fields_=[('uuid',ctypes.c_ubyte*16)]+[(n,ctypes.c_uint64) for n in (
        'user','system','idle_wakes','interrupt_wakes','pageins','wired','resident',
        'footprint','start','exit','child_user','child_system','child_idle','child_interrupt',
        'child_pageins','child_elapsed','disk_read','disk_written')]
# proc_pid_rusage CPU counters are Mach absolute-time ticks, not nanoseconds.
class Timebase(ctypes.Structure): _fields_=[('numer',ctypes.c_uint32),('denom',ctypes.c_uint32)]
system=ctypes.CDLL('/usr/lib/libSystem.B.dylib')
timebase=Timebase()
if system.mach_timebase_info(ctypes.byref(timebase)) != 0 or not timebase.denom:
    raise RuntimeError('Cannot read Mach timebase')
ticks_to_ns=timebase.numer/timebase.denom
lib=ctypes.CDLL('/usr/lib/libproc.dylib',use_errno=True)
lib.proc_pid_rusage.argtypes=[ctypes.c_int,ctypes.c_int,ctypes.c_void_p]
lib.proc_pid_rusage.restype=ctypes.c_int
class Point(ctypes.Structure): _fields_=[('x',ctypes.c_double),('y',ctypes.c_double)]
cg=ctypes.CDLL('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
cf=ctypes.CDLL('/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
cg.CGEventCreate.argtypes=[ctypes.c_void_p];cg.CGEventCreate.restype=ctypes.c_void_p
cg.CGEventGetLocation.argtypes=[ctypes.c_void_p];cg.CGEventGetLocation.restype=Point
cf.CFRelease.argtypes=[ctypes.c_void_p]
def cursor():
    event=cg.CGEventCreate(None)
    if not event: raise RuntimeError('Cannot query pointer')
    try: return cg.CGEventGetLocation(event)
    finally: cf.CFRelease(event)
def run(*args):
    return subprocess.run([str(x) for x in args],capture_output=True,text=True,check=True,timeout=10)
def inspect():
    return json.loads(run(app,'--inspect').stdout)['windows']
def target(windows):
    return next((w for w in windows if w.get('identifier','').startswith('local.emilio.HoverCloseTestFixture.space.')
                 and w.get('hitSelf') and w.get('resolvable')
                 and w.get('testTitle','').startswith('HoverClose Test')),None)
def wait_for(fn,timeout=20):
    until=time.monotonic()+timeout
    last=None
    while time.monotonic()<until:
        try:
            last=fn()
            if last: return last
        except (FileNotFoundError,json.JSONDecodeError): pass
        time.sleep(.2)
    raise RuntimeError(f'Timed out waiting for setup; last={last}')
def read_status(): return json.loads(status_path.read_text())
def read(pid):
    info=Usage()
    if lib.proc_pid_rusage(pid,2,ctypes.byref(info)) != 0:
        raise OSError(ctypes.get_errno(),'proc_pid_rusage failed')
    s=read_status()
    if s['pid'] != pid or not s['enabled'] or not s['trusted']:
        raise RuntimeError(f'App status changed: {s}')
    p=cursor()
    return {'monotonic':time.monotonic(), 'cpu_ticks':info.user+info.system,
            'memory_bytes':info.footprint,'resident_bytes':info.resident,
            'idle_wakes':info.idle_wakes,'disk_written_bytes':info.disk_written,
            'position':[p.x,p.y], 'status':s['status']}

result={'version':None,'test_window':'disposable fixture','samples':[],'valid':False}
fixture_pid=None
try:
    initial=read_status()
    result['version']=initial['version']
    app_pid=int(initial['pid'])
    os.kill(app_pid,0)
    if not initial['enabled'] or not initial['trusted']: raise RuntimeError('HoverClose is not enabled')
    # Only disposable fixture windows are created. No close shortcut is generated.
    run('open','-n',fixture,'--args',report,commands)
    state=wait_for(lambda: json.loads(report.read_text()) if report.exists() else None)
    fixture_pid=str(state['pid'])
    run('open','-a',fixture)
    # Open only if not already open; starting/activating the fixture usually dismisses it.
    if not inspect(): run('open','/System/Applications/Mission Control.app')
    item=wait_for(lambda: target(inspect()))
    run(driver,fixture_pid,'move','overview',item['x'],item['y'])
    wait_for(lambda: '总览：目标已锁定' in read_status()['status'])
    time.sleep(1)
    print('总览和悬停目标已确认，开始 30 秒采样。',flush=True)
    base=time.monotonic()
    for index in range(31):
        delay=base+index-time.monotonic()
        if delay>0: time.sleep(delay)
        result['samples'].append(read(app_pid))
    samples=result['samples']
    intervals=[100*(b['cpu_ticks']-a['cpu_ticks'])*ticks_to_ns/1e9/(b['monotonic']-a['monotonic']) for a,b in zip(samples,samples[1:])]
    elapsed=samples[-1]['monotonic']-samples[0]['monotonic']
    origin=samples[0]['position']
    max_displacement=max(((p['position'][0]-origin[0])**2+(p['position'][1]-origin[1])**2)**.5 for p in samples)
    overview_count=sum('总览：' in p['status'] for p in samples)
    lock_count=sum('总览：目标已锁定' in p['status'] for p in samples)
    result.update({'mach_timebase':{'numerator':timebase.numer,'denominator':timebase.denom},'elapsed_seconds':elapsed,'cpu_mean_percent_one_core':100*(samples[-1]['cpu_ticks']-samples[0]['cpu_ticks'])*ticks_to_ns/1e9/elapsed,
                   'cpu_median_interval_percent_one_core':statistics.median(intervals),
                   'cpu_min_interval_percent_one_core':min(intervals),'cpu_max_interval_percent_one_core':max(intervals),
                   'physical_footprint_min_mib':min(x['memory_bytes'] for x in samples)/1048576,
                   'physical_footprint_max_mib':max(x['memory_bytes'] for x in samples)/1048576,
                   'physical_footprint_mean_mib':statistics.mean(x['memory_bytes'] for x in samples)/1048576,
                   'resident_min_mib':min(x['resident_bytes'] for x in samples)/1048576,
                   'resident_max_mib':max(x['resident_bytes'] for x in samples)/1048576,
                   'idle_wakes_total':samples[-1]['idle_wakes']-samples[0]['idle_wakes'],
                   'bytes_written_delta':samples[-1]['disk_written_bytes']-samples[0]['disk_written_bytes'],
                   'overview_confirmed_samples':overview_count,'target_locked_samples':lock_count,
                   'max_pointer_displacement_pixels':max_displacement,
                   'valid':overview_count==len(samples) and lock_count==len(samples) and max_displacement<1})
    print(json.dumps({k:v for k,v in result.items() if k!='samples'},ensure_ascii=False,indent=2),flush=True)
finally:
    if fixture_pid:
        try:
            item=target(inspect())
            if item:
                run(driver,fixture_pid,'move','overview',item['x'],item['y'])
                run(driver,fixture_pid,'key','overview','53','0','press')
        except Exception as e: result['cleanup_overview_error']=str(e)
        try:
            commands.write_text(json.dumps({'sequence':789987,'command':'quit'}))
            for _ in range(30):
                try: os.kill(int(fixture_pid),0)
                except ProcessLookupError: break
                time.sleep(.1)
        except Exception as e: result['cleanup_fixture_error']=str(e)
    out.parent.mkdir(parents=True,exist_ok=True)
    out.write_text(json.dumps(result,ensure_ascii=False,indent=2))
    print(f'结果文件: {out}',flush=True)
