import pathlib,subprocess,tempfile
root=pathlib.Path(__file__).resolve().parents[1]
old=pathlib.Path('/Applications/HoverClose.app')
stage=pathlib.Path(tempfile.mkdtemp(prefix='HoverClose-sign-update.',dir='/private/tmp'))
new=stage/'HoverClose.app'
subprocess.run(['ditto',str(old),str(new)],check=True)
subprocess.run(['/usr/libexec/PlistBuddy','-c','Set :CFBundleVersion 6',str(new/'Contents/Info.plist')],check=True)
subprocess.run(['python3',str(root/'scripts/sign.py'),str(new)],check=True)
def requirement(app):
 r=subprocess.run(['codesign','-d','-r-',str(app)],capture_output=True,text=True,check=True)
 return next(x for x in r.stderr.splitlines()+r.stdout.splitlines() if x.startswith('designated =>'))
a,b=requirement(old),requirement(new)
assert a==b,(a,b)
subprocess.run(['codesign','--verify','--strict','--deep',str(new)],check=True)
(root/'build/signing-update-check.txt').write_text('PASS: build 5 and build 6 retain identical certificate-pinned designated requirement.\n'+a+'\n')
print('PASS: update has identical certificate-pinned application identity')
