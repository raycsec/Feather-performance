#!/usr/bin/env python3
"""Generate original streaming fixtures for a *controlled* real-device test.
No downloads, signing/credentials, private input, or deltas to other apps."""
import argparse,hashlib,json,os,pathlib,platform,plistlib,shutil,stat,subprocess,tempfile,zipfile
P=pathlib.Path;ROOT='Payload/FeatherBenchData.app/';MIB=1<<20;GIB=1<<30;DATE=(2024,1,2,3,4,6)
def write_info(name,mode=0o644):
    zi=zipfile.ZipInfo(ROOT+name,DATE);zi.create_system=3;zi.external_attr=(stat.S_IFREG|mode)<<16
    return zi
def generate(output,preset,workload,host_only,allow_large):
    sizes={'smoke':8*MIB,'dense20':20*GIB,'dense30':30*GIB};total=sizes[preset]
    if preset!='smoke' and not allow_large:raise SystemExit('Large generation requires --allow-large and at least the logical size plus 1 GiB free.')
    if output.exists() or output.is_symlink():raise SystemExit('Refusing to overwrite an existing destination.')
    if shutil.disk_usage(output.parent).free<total+GIB:raise SystemExit('Insufficient space: nothing created.')
    if not host_only and platform.system()!='Darwin':raise SystemExit('Use a Mac with Xcode or --host-only for a non-installable fixture.')
    items=[];parts=0;left=total
    with tempfile.TemporaryDirectory(dir=output.parent,prefix='.feather-bench-') as d:
        tmp=P(d);out=tmp/'generated.ipa';binary=tmp/'Probe'
        if host_only:binary.write_bytes(b'Host-only archive fixture; not an executable.\n')
        else:
            sdk=subprocess.check_output(['xcrun','--sdk','iphoneos','--show-sdk-path'],text=True).strip()
            subprocess.run(['xcrun','--sdk','iphoneos','clang','-target','arm64-apple-ios16.0','-isysroot',sdk,'-fobjc-arc','-O2','-Wno-deprecated-declarations','-framework','UIKit','-framework','Foundation',str(P(__file__).with_name('probe.m')),'-o',binary],check=True)
            subprocess.run(['xcrun','lipo',str(binary),'-verify_arch','arm64'],check=True)
        info={'CFBundlePackageType':'APPL','CFBundleExecutable':'Probe','CFBundleIdentifier':'com.raysec.fixture.featherbench','CFBundleVersion':'1','CFBundleShortVersionString':'1.0','CFBundleName':'FeatherBenchData','CFBundleDisplayName':'Feather Bench Data','MinimumOSVersion':'16.0','LSRequiresIPhoneOS':True,'UIDeviceFamily':[1,2],'UILaunchScreen':{}}
        with zipfile.ZipFile(out,'x',allowZip64=True) as z:
            z.writestr(write_info('Info.plist'),plistlib.dumps(info));z.writestr(write_info('Probe',0o755),binary.read_bytes())
            per=64*MIB if total>GIB else 2*MIB
            while left:
                n=min(per,left);name=f'asset-{parts:04d}.bin';digest=hashlib.sha256();zi=write_info('FixtureAssets/'+name)
                kind=parts%4 if workload=='mixed' else 0
                zi.compress_type=zipfile.ZIP_DEFLATED if kind in (2,3) else zipfile.ZIP_STORED
                with z.open(zi,'w',force_zip64=True) as f:
                    for offset in range(0,n,MIB):
                        k=min(MIB,n-offset);key=parts if kind!=1 else parts-1
                        if kind==2:buf=(b'Independent synthetic test material.\n'*((k+36)//37+1))[:k]
                        else:
                            buf=hashlib.shake_256(f'fixture-v1/{key}/{offset}'.encode()).digest(k)
                            if kind==3:buf=buf.translate(bytes(i%16 for i in range(256)))
                        if len(buf)!=k:raise RuntimeError('generator length mismatch')
                        digest.update(buf);f.write(buf)
                items.append({'name':name,'bytes':n,'sha256':digest.hexdigest()});parts+=1;left-=n
            meta={'generation':'feather-test-data-v1','workload':workload,'logicalResourceBytes':total,'hostOnly':host_only,'resources':items}
            z.writestr(write_info('FixtureManifest.json'),json.dumps(meta,separators=(',',':')).encode())
        # Same-volume exclusive link: a racing user file is never overwritten.
        os.link(out,output)
    return {'path':str(output),'compiledForIPhoneOS':not host_only,'deviceInstallationTested':False,'logicalResourceBytes':total,'archiveBytes':output.stat().st_size,'allocatedBytes':output.stat().st_blocks*512,'files':parts}
if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('output',type=P);p.add_argument('--preset',choices=['smoke','dense20','dense30'],default='smoke');p.add_argument('--workload',choices=['opaque','mixed'],default='opaque');p.add_argument('--allow-large',action='store_true');p.add_argument('--host-only',action='store_true',help='produce a non-executable archive for portable validation only')
    a=p.parse_args();print(json.dumps(generate(a.output.resolve(),a.preset,a.workload,a.host_only,a.allow_large),indent=2))
