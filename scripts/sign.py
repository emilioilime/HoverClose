#!/usr/bin/env python3
"""Persistent app-specific local signing; no root trust or TCC database changes."""
import hashlib,json,os,secrets,subprocess,sys,tempfile
from pathlib import Path
os.umask(0o077)
base=Path.home()/'Library/Application Support/HoverCloseSigning'
config=base/'config.json'
def run(args,**kw):
    try:
        return subprocess.run([str(a) for a in args],check=True,capture_output=True,**kw)
    except subprocess.CalledProcessError as error:
        sys.exit(Path(str(args[0])).name + ': ' + error.stderr.decode(errors='replace'))
if sys.argv[1:] == ['--setup']:
    if config.exists():
        print('Persistent signing identity already exists');sys.exit(0)
    base.mkdir(parents=True,exist_ok=True);base.chmod(0o700)
    password=secrets.token_urlsafe(32)
    keychain=base/'HoverClose.keychain-db'
    with tempfile.TemporaryDirectory(prefix='HoverClose-signing.',dir='/private/tmp') as tmp:
        tmp=Path(tmp)
        cfg=tmp/'openssl.cnf'
        cfg.write_text('[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=extensions\n[dn]\nCN=HoverClose Local Signing\n[extensions]\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\nsubjectKeyIdentifier=hash\n')
        run(['/usr/bin/openssl','req','-new','-newkey','rsa:2048','-nodes','-x509','-days','3650','-config',cfg,'-keyout',tmp/'key.pem','-out',tmp/'cert.pem'])
        run(['/usr/bin/openssl','pkcs12','-export','-inkey',tmp/'key.pem','-in',tmp/'cert.pem','-out',tmp/'identity.p12','-passout','stdin'],input=(password+'\n').encode())
        der=run(['/usr/bin/openssl','x509','-in',tmp/'cert.pem','-outform','DER']).stdout
        fingerprint=hashlib.sha1(der).hexdigest().upper()
        run(['/usr/bin/security','create-keychain','-p',password,keychain])
        run(['/usr/bin/security','set-keychain-settings','-lut','3600',keychain])
        run(['/usr/bin/security','unlock-keychain','-p',password,keychain])
        run(['/usr/bin/security','import',tmp/'identity.p12','-k',keychain,'-P',password,'-T','/usr/bin/codesign'])
        run(['/usr/bin/security','set-key-partition-list','-S','apple-tool:,apple:','-s','-k',password,keychain])
    # Dedicated signing key only. Keep local; never place in project or archives.
    config.write_text(json.dumps({'keychain':str(keychain),'password':password,'fingerprint':fingerprint}))
    config.chmod(0o600)
    print('Created fixed local identity:',fingerprint)
else:
    if not config.exists(): sys.exit('Run python3 scripts/sign.py --setup once; refusing ad-hoc fallback')
    c=json.loads(config.read_text())
    app=Path(sys.argv[1])
    run(['/usr/bin/security','unlock-keychain','-p',c['password'],c['keychain']])
    requirement='=designated => identifier "local.emilio.HoverClose" and certificate leaf = H"'+c['fingerprint']+'"'
    try:
        r=run(['/usr/bin/codesign','--force','--sign',c['fingerprint'],'--keychain',c['keychain'],'--timestamp=none','--requirements',requirement,app])
        print(r.stderr.decode().strip())
    except subprocess.CalledProcessError as e:
        sys.exit(e.stderr.decode())
    print('Signed using persistent local certificate')
