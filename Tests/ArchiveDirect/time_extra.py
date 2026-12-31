"""Test Info-ZIP local UT vs central UT on the real import/restore route.
Optional --pair takes only these two explicit, original IMU test artifacts.
No files are downloaded or modified; extracted data lives in temporary roots.
"""
import argparse,hashlib,json,pathlib,plistlib,stat,struct,subprocess,tempfile,zipfile
P=pathlib.Path
KNOWN=('837b900c50d5a156c26153fa8a5e80fecc8d43d1ababf0096a91f75fe9325693',
       'b51195c466dcf541296588f90c1ceb680414fb6404c02a23e83ed3e562a70115')
def digest(f):
    h=hashlib.sha256()
    while data:=f.read(262144):h.update(data)
    return h.hexdigest()
def hashfile(p):
    with p.open('rb') as f:return digest(f)
def ut(flags,stamp):
    data=bytes([flags])+stamp
    return struct.pack('<HH',0x5455,len(data))+data
def synthetic(dst,body,central=None):
    """Create by a regular ZIP writer; optional equal-length central variation for controlled negatives."""
    with zipfile.ZipFile(dst,'w',compression=zipfile.ZIP_STORED) as z:
        for path,data,mode in [('Test.app/Info.plist',plistlib.dumps({'CFBundleIdentifier':'org.example.own.fixture','CFBundleExecutable':'Own'}),0o100644),
                               ('Test.app/Own',b'own-inert-shape',0o100755),('Test.app/files/data',b'original data '*8000,0o100644)]:
            i=zipfile.ZipInfo('Payload/'+path);i.external_attr=mode<<16
            if path.endswith('/data'):i.extra=body
            z.writestr(i,data)
    if central is not None:
        assert len(central)==len(body)
        with zipfile.ZipFile(dst) as z:cd=z.start_dir
        b=bytearray(dst.read_bytes())
        while b[cd:cd+4]==b'PK\x01\x02':
            n,e,c=struct.unpack_from('<HHH',b,cd+28)
            if b[cd+46:cd+46+n].endswith(b'/data'):
                assert b[cd+46+n:cd+46+n+e]==body
                b[cd+46+n:cd+46+n+e]=central;break
            cd+=46+n+e+c
        else:raise AssertionError('missing fixture record')
        dst.write_bytes(b)
def route(exe,source,expected,app):
    source_before=hashfile(source)
    with tempfile.TemporaryDirectory(prefix='feather-time-extra-') as tmp:
        root=P(tmp);report=json.loads(subprocess.check_output([exe,source,root,app],text=True))
        assert report['direct']==expected and report['sourceUnchanged'],(source.name,report)
        assert report['hashedBytes']==source.stat().st_size
        if expected in (0,15):
            assert report['part']==report['hasOffset']==0,report
            assert report['validate']==report['restore']==0,report
            if expected==15:assert report['stage']==report['stageCapture']==0
            with zipfile.ZipFile(source) as z:
                assert z.testzip() is None
                restored=root/'restored';count=logical=0; manifest={}
                for i in z.infolist():
                    if not i.filename.startswith('Payload/'+app+'/'):continue
                    dest=restored/i.filename.removeprefix('Payload/'); rel=dest.relative_to(restored).as_posix().rstrip('/')
                    assert app in dest.parts and '..' not in dest.parts and not dest.is_symlink()
                    if i.is_dir():assert dest.is_dir();continue
                    with z.open(i) as f:expected_sha=digest(f)
                    assert dest.is_file() and dest.stat().st_size==i.file_size and hashfile(dest)==expected_sha,rel
                    mode=(i.external_attr>>16)&0o777
                    if mode:assert stat.S_IMODE(dest.stat().st_mode)==mode,rel
                    manifest[rel]=(i.file_size,expected_sha);count+=1;logical+=i.file_size
                assert logical==report['logicalBytes'] and count>0 and len([p for p in restored.rglob('*') if p.is_file()])==count
                report.update(files=count,logicalVerifiedBytes=logical,verifiedZipEntries=len(z.infolist()),
                   independentTreeSha256=hashlib.sha256(json.dumps(manifest,sort_keys=True,separators=(',',':')).encode()).hexdigest())
        else:
            assert report['restore']==report['validate']==report['stageCapture']==-1 and not any((root/'restored').iterdir())
    assert source_before==hashfile(source)
    return {'archive':source.name,'sha256':source_before,**report}
def main():
    a=argparse.ArgumentParser();a.add_argument('exe',type=P);a.add_argument('--pair',type=P,nargs=2);a.add_argument('--swift-control',type=P);args=a.parse_args();exe=str(args.exe.resolve())
    if args.pair:
        assert tuple(map(hashfile,args.pair))==KNOWN,'Unexpected inputs; refuse to inspect'
        result=[route(exe,p,15,'IMUNavigator.app') for p in args.pair]
        assert result[0]['independentTreeSha256']==result[1]['independentTreeSha256']
        print(json.dumps(result,indent=2));return
    t=struct.pack('<I',1700000000);aux=struct.pack('<HHB',0xcafe,1,6)
    cases=[('canonical',ut(1,t),None,0),('copied-atime',ut(3,t),None,15),('copied-ctime',ut(5,t),None,15),
           ('copied-both',ut(7,t),None,15),('different',ut(3,t),ut(3,struct.pack('<I',1700000001)),1),
           ('no-equal-central',ut(3,t),ut(1,t),1),('partial-time',ut(3,t+b'\x00'),None,1),
           ('ambiguous',ut(3,t)*2,None,1),('second-field',aux+ut(3,t),aux+ut(1,t),1)]
    with tempfile.TemporaryDirectory() as d:
        for label,body,c,expected in cases:
            p=P(d)/(label+'.ipa');synthetic(p,body,c);result=route(exe,p,expected,'Test.app')
            if expected!=1:continue
            assert result['part']==3 and result['namedDataMember']==1,result
            if label=='partial-time': # The central TLV itself fails. No invented offset.
                assert result['hasOffset']==0;continue
            with zipfile.ZipFile(p) as z, p.open('rb') as f:
                offset=z.getinfo('Payload/Test.app/files/data').header_offset
                f.seek(offset+26);nameLen,extraLen=struct.unpack('<HH',f.read(4))
                assert extraLen>0;utAt=offset+30+nameLen+(len(aux) if label=='second-field' else 0)
            assert result['hasOffset']==1 and result['offset']==utAt,result
            if label=='second-field' and args.swift_control:
                # The independent Swift test must reject the same bytes with the exact observed local offset.
                dest=args.swift_control
                with dest.open('xb') as f:f.write(p.read_bytes())
                with dest.with_suffix('.offset').open('x') as f:f.write(str(utAt))
    print(f'PASS: {len(cases)} local/central UT controls, decisions, full CRC/CAS restore and independent file bytes.')
if __name__=='__main__':main()
