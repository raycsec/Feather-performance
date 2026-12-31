"""Independent simulator-only platform API observation. No product, private user input or alternate import route."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import secrets
import shutil
import subprocess
import sys
import tempfile
import time
import uuid

HERE = Path(__file__).resolve().parent
PUBLIC_SHA = '5c347cba1665df551275dbde61a044ec138bed481040501ca49e6b6f5079f967'
CASES = {'knownIdentity', 'wrongCredential', 'damagedMac', 'publicCertificateOnly'}
# These two exact standardized test vectors contain only certificates. No
# historical private identity, weak-key generation or password trial is used.
PUBLIC_HISTORY = {
    'v3-certs-RC2.p12':'256b253deda40a5b7fdc25516675879ecba95e0a60baebda65c3cf0e820d846e',
    'v3-certs-TDES.p12':'0e8abdb7bb893639631bdde642b93036a51df8f754664664948223be9600cdcb',
}
HISTORY_CASES = {'historicalRC2CertOnly', 'historicalTDESCertOnly'}
def copy_public_history(source, app):
    for name, sha in PUBLIC_HISTORY.items():
        p=source/'test'/'certs'/name
        expect(p.is_file() and not p.is_symlink() and p.stat().st_size==1568, 'historical public test vector unavailable')
        data=p.read_bytes()
        expect(hashlib.sha256(data).hexdigest()==sha, 'unrecognized historical public test vector')
        (app/name).write_bytes(data)



def expect(value, reason):
    if not value:
        raise ValueError(reason)


def openssl(command, args, env, source=None):
    # Never print derived key material or passphrases. Private key file is created encrypted from birth.
    done = subprocess.run([command, *args], input=source, env=env, capture_output=True, timeout=45)
    expect(done.returncode == 0, 'synthetic fixture generation failed')
    return done.stdout


def generate(private, app, command):
    public = (HERE/'upstream-public-root.pem').read_bytes()
    expect(hashlib.sha256(public).hexdigest() == PUBLIC_SHA and b'PRIVATE KEY' not in public, 'wrong upstream public certificate')
    secret = secrets.token_hex(24)
    env = dict(PATH=os.environ['PATH'], LC_ALL='C', HOME=str(private), FIXTURE_SECRET=secret,
               ENC_SECRET=secrets.token_hex(24))
    version = openssl(command, ['version'], env)
    expect(re.search(rb'^OpenSSL 3[.]', version), 'standard OpenSSL 3 fixture generator required')
    call = lambda *args, source=None: openssl(command, list(args), env, source)
    pem, key = private/'leaf.pem', private/'fresh.encrypted'
    call('req','-new','-x509','-newkey','rsa:2048','-days','1','-sha256','-subj','/CN=Disposable platform observation',
         '-passout','env:ENC_SECRET','-keyout',str(key),'-out',str(pem))
    expect(key.read_bytes().startswith(b'-----BEGIN ENCRYPTED PRIVATE KEY-----'), 'test key must be created encrypted')
    (app/'known-leaf.der').write_bytes(call('x509','-in',str(pem),'-outform','DER'))
    params = ['pkcs12','-export','-certpbe','AES-256-CBC','-keypbe','AES-256-CBC','-macalg','SHA256','-iter','100000','-passout','env:FIXTURE_SECRET']
    normal = call(*params,'-in',str(pem),'-inkey',str(key),'-passin','env:ENC_SECRET')
    (app/'generated.p12').write_bytes(normal)
    (app/'public-certificate-only.p12').write_bytes(call(*params,'-nokeys',source=public))
    # One known bit of the public MAC field changed, no password change, protected data unchanged.
    sys.path.insert(0, str(HERE.parent/'PKCS12Interop'))
    from fixtures import parts,tlv
    tag, seq, tail = tlv(normal); expect(tag==0x30 and not tail, 'unexpected synthetic DER')
    fields = parts(seq); expect(len(fields)==3, 'expected synthetic MAC')
    digest = parts(parts(fields[2][1])[0][1])[1]
    expect(digest[0] == 4 and len(digest[1]) == 32 and normal.count(digest[1]) == 1, 'unexpected synthetic MAC field')
    idx = normal.index(digest[1]); damaged = bytearray(normal);damaged[idx] ^= 1
    (app/'damaged-mac.p12').write_bytes(damaged)
    # Only generated temporary encrypted material goes in the temporary test app.
    return secret


def validate(report, run, history=False):
    expect(report.get('schema')==1 and report.get('run')==run and isinstance(report.get('os'), str), 'wrong run')
    rows = report['observations']
    expect(set(rows)==(CASES | HISTORY_CASES if history else CASES), 'missing observation')
    for row in rows.values():
        expect(set(row)=={'osStatus','identityCount','matchingPublicLeafCount'} and
               all(type(v) is int for v in row.values()) and 0 <= row['matchingPublicLeafCount'] <= row['identityCount'], 'invalid observation')
    for key in ('wrongCredential','damagedMac'):
        expect(rows[key]['osStatus']!=0 and rows[key]['identityCount']==0, 'negative control not rejected')
    expect(rows['publicCertificateOnly']['identityCount']==0, 'certificate alone wrongly returned identity')
    if history:
        for key in HISTORY_CASES:
            expect(rows[key]['identityCount']==0, 'public certificate-only history returned an identity')
    positive=rows['knownIdentity']
    expect(positive['osStatus']==0 and positive['identityCount']==positive['matchingPublicLeafCount']==1,
           'platform did not return the exact generated identity')
    return True


def tool(*args, limit=45):
    p = subprocess.run(list(map(str,args)),capture_output=True,text=True,timeout=limit)
    if p.returncode: raise RuntimeError(str(args[0])+' '+str(args[1])+': exit '+str(p.returncode))
    return p.stdout.strip()


def observe(dst, binary, runtime, model, history=None):
    expect(not dst.exists() and not dst.is_symlink() and dst.parent.is_dir(), 'fresh result required')
    report={'schema':1,'host':platform.system(),'outcome':'not-run','historicalCertificateOnlyRequested':history is not None,'scope':'new iOS simulator only; no physical device, user material, policy change, private key export, signing or product integration'}
    if sys.platform!='darwin' or not shutil.which('xcrun'):
        report['reason']='Apple iOS Simulator host unavailable'
        with dst.open('x') as f: json.dump(report,f,indent=2);f.write('\n')
        return 77
    device=None;run=str(uuid.uuid4()); cleanup=True
    try:
        report['sourceCommit']=tool('git','-C',HERE.parents[1],'rev-parse','HEAD')
        expect(re.fullmatch(r'[0-9a-f]{40}',report['sourceCommit']), 'git source identity unavailable')
        arch=platform.machine();expect(arch in ('arm64','x86_64'),'unsupported host')
        bid='org.example.feather.observation.'+'r'+uuid.uuid4().hex
        with tempfile.TemporaryDirectory(prefix='feather-native-cert-') as tmp:
            private=Path(tmp);app=private/'Observation.app';app.mkdir(mode=0o700)
            secret=generate(private,app,binary)
            if history is not None: copy_public_history(history,app)
            meta=dict(CFBundleIdentifier=bid,CFBundleInfoDictionaryVersion='6.0',CFBundleVersion='1',CFBundleShortVersionString='1.0',CFBundleExecutable='Observation',CFBundlePackageType='APPL',
                      CFBundleName='Observation',MinimumOSVersion='16.0',UIDeviceFamily=[1],LSRequiresIPhoneOS=True,CFBundleSupportedPlatforms=['iPhoneSimulator'],
                      UILaunchScreen={}, SyntheticCredential=secret, RunNonce=run, ExpectHistoricalCertificateOnly=history is not None)
            (app/'Info.plist').write_bytes(plistlib.dumps(meta))
            sdk=tool('xcrun','--sdk','iphonesimulator','--show-sdk-path')
            tool('xcrun','--sdk','iphonesimulator','clang','-target',arch+'-apple-ios16.0-simulator','-isysroot',sdk,'-fobjc-arc',
                 HERE/'Probe.m','-framework','UIKit','-framework','Foundation','-framework','Security','-o',app/'Observation',limit=120)
            tool('/usr/bin/codesign','--force','--sign','-',app)
            new=tool('xcrun','simctl','create','Feather-observation-'+run,model,runtime)
            expect(str(uuid.UUID(new)).lower()==new.lower(),'invalid created simulator id');device=new
            tool('xcrun','simctl','boot',device,limit=150);tool('xcrun','simctl','bootstatus',device,'-b',limit=420)
            tool('xcrun','simctl','install',device,app,limit=150)
            data=Path(tool('xcrun','simctl','get_app_container',device,bid,'data'))
            dest=data/'Documents/observation.json'
            expect(data.is_absolute() and not dest.exists(),'stale/invalid result')
            tool('xcrun','simctl','launch',device,bid)
            deadline=time.monotonic()+45
            while not dest.is_file() and time.monotonic()<deadline: time.sleep(.25)
            expect(dest.is_file() and not dest.is_symlink() and 0 < dest.stat().st_size < 8192,'no simulator observation')
            raw=json.loads(dest.read_bytes())
            expect(raw.get('run')==run,'wrong simulator output')
            # Only fixed, nonsensitive integers leave the disposable sandbox, including failed controls.
            rows=raw.get('observations',{})
            report['observations']={k:{field:val for field,val in row.items() if field in ('osStatus','identityCount','matchingPublicLeafCount') and type(val) is int}
                                    for k,row in rows.items() if k in CASES | HISTORY_CASES and isinstance(row,dict)}
            report['runtime']=runtime
            if isinstance(raw.get('os'),str) and re.fullmatch(r'[0-9]+(?:[.][0-9]+){1,2}',raw['os']): report['os']=raw['os']
            validate(raw,run,history is not None);report['outcome']='passed'
    except (RuntimeError,ValueError,OSError,KeyError,subprocess.SubprocessError) as exc:
        report.update(outcome='failed',reason=str(exc)[:180] if isinstance(exc,(RuntimeError,ValueError)) else type(exc).__name__)
    finally:
        if device is not None:
            try: tool('xcrun','simctl','delete',device,limit=90)
            except (RuntimeError,OSError,subprocess.SubprocessError): cleanup=False
        report['createdSimulatorDeleted']=cleanup if device is not None else None
        if not cleanup:report['outcome']='failed';report['cleanupError']=True
        with dst.open('x') as f: json.dump(report,f,indent=2);f.write('\n')
    return 0 if report['outcome']=='passed' else 1


if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('--result',required=True,type=Path);p.add_argument('--openssl',default='openssl')
    p.add_argument('--public-history-source',type=Path,default=None,help='optional local official OpenSSL tree, exact certificate-only samples checked by SHA256')
    a=p.parse_args();os.umask(0o077)
    sys.exit(observe(a.result,a.openssl,'com.apple.CoreSimulator.SimRuntime.iOS-26-2','com.apple.CoreSimulator.SimDeviceType.iPhone-17',a.public_history_source))
