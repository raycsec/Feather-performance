"""Own inert synthetic archive; optional test-owner originals are read in place, never executed."""
import hashlib, os, pathlib, plistlib, subprocess, sys, zipfile
P = pathlib.Path
exe,work=map(P,sys.argv[1:])
def digest(f):
    h=hashlib.sha256()
    while chunk:=f.read(1<<18):h.update(chunk)
    return h.hexdigest()
def hashfile(p):
    with p.open('rb') as f:return digest(f)
def fixture(output):
    with zipfile.ZipFile(output,'x') as z:
        for filename, body in [('Info.plist',plistlib.dumps({'CFBundleIdentifier':'org.example.own','CFBundleExecutable':'Fixture','CFBundleShortVersionString':'1'})),
                               ('Fixture',b'inert bytes; not executable code'),
                               ('PlugIns/Inert.appex/Info.plist',plistlib.dumps({'CFBundleExecutable':'Widget','CFBundleIdentifier':'org.example.own.widget'})),
                               ('PlugIns/Inert.appex/Widget',b'inert extension'),('Models/weights',bytes(range(256))*4700)]:
            i=zipfile.ZipInfo('Payload/Fixture.app/'+filename)
            i.external_attr=(0o100755 if filename.endswith(('Fixture','Widget')) else 0o100644)<<16
            z.writestr(i,body,compress_type=zipfile.ZIP_DEFLATED)
def run(source,app,version,route,where,pin=None):
    before=hashfile(source)
    if pin:assert before==pin,'wrong original: abort'
    root=work/where;root.mkdir()
    subprocess.run([exe,source,root,app,version,route],check=True)
    restored=root/'valid'/app
    with zipfile.ZipFile(source) as z:
        assert z.testzip() is None
        expected={};total=0
        for member in z.infolist():
            if member.is_dir() or not member.filename.startswith('Payload/'+app+'/'):continue
            name=member.filename[len('Payload/'+app+'/'):]
            with z.open(member) as f:expected[name]=digest(f)
            total+=member.file_size
        for tree in (restored,root/'manual'/app):
            actual={x.relative_to(tree).as_posix():hashfile(x) for x in tree.rglob('*') if x.is_file()}
            assert actual==expected and expected
    assert hashfile(source)==before
    print(f'PASS: input SHA={before}; {len(expected)} restored files, {total} bytes independently compared')
source=work/'own.ipa';fixture(source);run(source,'Fixture.app','1','direct','synthetic')
if folder:=os.environ.get('FEATHER_IMU423_DIR'):
    for kind,pin in [('Unsigned','f3b85dc27f3a80df61fd0115ae55c07cb8a259ab889e4cf1646a509e0449cd34'),
                     ('Feather-STORE','a5f19d8f848d48930c7678b677ec2a6b291ecc7ab3706922d00eaa6270f3f3c7')]:
        run(P(folder)/('IMUNavigator-4.2.3-423-'+kind+'.ipa'),'IMUNavigator.app','4.2.3','stage',kind,pin)
