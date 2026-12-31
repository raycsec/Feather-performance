"""Darwin packaging of our newly built Feather only; never accept a supplied third-party IPA."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import subprocess
from macho import inspect
from verify_ipa import verify,require,HOST,WIDGET


def verify_device_architecture(path):
    # Apple cctools treats EVERY argument after -verify_arch as an architecture
    # name. Put the input first; never drop the check or infer a slice from a filename.
    subprocess.run(['xcrun', 'lipo', str(path), '-verify_arch', 'arm64'], check=True)


def sha_file(path):
    h=hashlib.sha256()
    with path.open('rb') as f:
        for b in iter(lambda:f.read(1024*1024),b''):h.update(b)
    return h.hexdigest()


def snapshot(root):
    images={}; inventory={}; envelopes=[]
    for p in root.rglob('*'):
        relative=p.relative_to(root); name=relative.as_posix(); st=p.lstat()
        if '_CodeSignature' in relative.parts:
            if relative.name=='_CodeSignature':envelopes.append(p)
            continue
        if relative.name=='CodeResources':
            require(p.is_symlink() and os.readlink(p) in ('_CodeSignature/CodeResources','Contents/_CodeSignature/CodeResources'),
                    'unexpected resource named CodeResources')
            envelopes.append(p);continue
        require(not relative.name.lower().endswith(('.mobileprovision','.provisionprofile')), 'unexpected provisioning profile')
        if p.is_symlink():
            target=os.readlink(p)
            require(not os.path.isabs(target) and p.resolve(strict=True).is_relative_to(root), 'unexpected external link')
            inventory[name]=('link',target);continue
        mode=stat.S_IMODE(st.st_mode)
        if p.is_dir():inventory[name]=('dir',mode);continue
        require(stat.S_ISREG(st.st_mode),'non-regular build output: '+name)
        with p.open('rb') as f:slices=inspect(f,st.st_size,sections=True)
        if slices:
            images[name]=slices
            inventory[name]=('image',mode,[(x['cpu'],x['subtype'],x['filetype'],x['section_count'],x['section_sha256']) for x in slices])
        else:inventory[name]=('file',mode,sha_file(p))
    return images,inventory,envelopes


def strip_copy(app):
    # Only the caller's freshly created private tree. No operation on the Xcode build or provided apps.
    import shutil
    run=lambda *args:subprocess.run(list(map(str,args)),check=True)
    before,inventory,envelopes=snapshot(app)
    unchanged_images={name:sha_file(app/name) for name,sl in before.items() if not any(x['has_lc_code_signature'] for x in sl)}
    stripped=[]
    for name,slices in before.items():
        if any(x['has_lc_code_signature'] for x in slices):
            require(all(x['filetype'] in (2,6,8) and x['section_count'] for x in slices), 'unexpected signed Mach-O kind: '+name)
            run('/usr/bin/codesign','--remove-signature',app/name)
            stripped.append(name)
    # Scrub only the copied build's recognized signing envelopes; preserve every other resource.
    for p in sorted(envelopes,key=lambda p:len(p.parts),reverse=True):
        if p.is_symlink() or p.is_file():p.unlink()
        elif p.is_dir():shutil.rmtree(p)
    clean,unchanged,left=snapshot(app)
    require(all(sha_file(app/n)==h for n,h in unchanged_images.items()),'unaltered Mach-O bytes changed')
    require(not left and inventory==unchanged,'non-signature resource, mode, or Mach-O section changed')
    require(all(not s['has_lc_code_signature'] for img in clean.values() for s in img),'signature still present')
    return inventory,clean,stripped


def apple_reports_unsigned(bundle):
    probe=subprocess.run(['/usr/bin/codesign','--display',str(bundle)],capture_output=True,
                         text=True,env={**os.environ,'LC_ALL':'C','LANG':'C'})
    require(probe.returncode!=0 and 'not signed at all' in probe.stderr.lower(),'Apple did not explicitly report unsigned: '+bundle.name)


def verify_local_archive(archive,app,ios):
    """Check actual ditto output before publication; Catalyst has a different bundle layout."""
    import zipfile
    prefix='Payload/Feather.app/' if ios else 'Feather.app/'
    images,inventory,envelopes=snapshot(app)
    require(not envelopes and all(not s['has_lc_code_signature'] for im in images.values() for s in im),'signed local staging')
    report=verify(archive,unsigned=True) if ios else {'signing':'unsigned','platform':'maccatalyst'}
    with zipfile.ZipFile(archive) as z:
        names=z.namelist();require(len(names)==len(set(names)),'duplicate archive member')
        regular={k for k,v in inventory.items() if v[0]!='dir'}
        seen=set()
        for info in z.infolist():
            path=info.filename
            if info.is_dir():
                require(path in ('Payload/',prefix) or
                        (path.startswith(prefix) and inventory.get(path[len(prefix):-1],(None,))[0]=='dir'),
                        'unexpected directory in archived output: '+path)
                continue
            require(path.startswith(prefix) and path[len(prefix):] in regular,'unexpected local archive member: '+path)
            name=path[len(prefix):];seen.add(name);p=app/name
            if p.is_symlink():
                require(stat.S_ISLNK(info.external_attr>>16) and z.read(info)==os.fsencode(os.readlink(p)), 'symlink changed in archive')
            else:
                require(not stat.S_ISLNK(info.external_attr>>16) and (info.external_attr>>16)&0o777==stat.S_IMODE(p.stat().st_mode)&0o777,
                        'file mode changed in archive: '+name)
                h=hashlib.sha256()
                with z.open(info) as f:
                    for b in iter(lambda:f.read(1024*1024),b''):h.update(b)
                require(h.hexdigest()==sha_file(p),'archived content differs: '+name)
        require(seen==regular,'missing local archive members')
        if not ios:
            plist=plistlib.loads(z.read(prefix+'Contents/Info.plist'))
            exe=plist['CFBundleExecutable']
            require(exe==Path(exe).name and plist['CFBundlePackageType']=='APPL' and
                    any(s['filetype']==2 for s in images.get('Contents/MacOS/'+exe,[])),'invalid Catalyst host image')
    return report


def unsigned(tool,source,settings,output,temp):
    import shutil
    run=lambda *argv,**kwargs:subprocess.run(list(map(str,argv)),check=True,**kwargs)
    require(source.name=='Feather.app' and output.name=='Feather-unsigned.ipa', 'expected this build of Feather only')
    artifact_dir=output.parent
    report_file=output.with_suffix('.verification.json'); checksum=Path(str(output)+'.sha256')
    require(not any(p.exists() for p in (output,report_file,checksum)),'refuse to overwrite existing release files')
    effective=[e['buildSettings'] for e in json.loads(settings.read_bytes()) if e['target']=='Feather']
    require(len(effective)==1 and effective[0]['CODE_SIGNING_ALLOWED']=='NO' and
            effective[0]['PLATFORM_NAME']=='iphoneos' and effective[0]['CONFIGURATION']=='Release','not an unsigned generic iPhoneOS Release build')
    app=temp/'Feather.app'
    run('/usr/bin/ditto','--norsrc','--noextattr',source,app)
    inventory,clean,stripped=strip_copy(app)
    provisional=temp/'Feather-unsigned.ipa'
    run(tool,'write',app,provisional,'1')
    report=verify(provisional,unsigned=True)
    # An internally consistent host/extension pair could still be the old app.
    from release_identity import check_archive
    check_archive(provisional)
    recovered=temp/'unpacked';recovered.mkdir()
    run(tool,'extract',provisional,recovered)
    restored=recovered/HOST
    _,roundtrip,unexpected=snapshot(restored)
    # The extraction API creates disposable directories at 0755. Separately check every
    # packaged directory's actual ZIP permission bits instead of claiming extraction sets them.
    import zipfile
    with zipfile.ZipFile(provisional) as archive:
        for name,entry in inventory.items():
            if entry[0]=='dir':require((archive.getinfo(HOST+'/'+name+'/').external_attr >> 16)&0o777 == entry[1]&0o777,'directory mode changed in ZIP')
    def normalized(m):return {k:(('dir',) if v[0]=='dir' else v) for k,v in m.items()}
    require(not unexpected and normalized(roundtrip)==normalized(inventory),'round-trip resources, file modes or image sections changed')
    require(all(sha_file(app/name)==sha_file(restored/name) for name in clean),'Mach-O bytes changed during round-trip')
    for bundle in (restored,recovered/WIDGET):
        plist=plistlib.loads((bundle/'Info.plist').read_bytes())
        exe=bundle/plist['CFBundleExecutable']
        verify_device_architecture(exe)
        apple_reports_unsigned(bundle)
    # The selected, pinned OpenSSL device XCFramework is dynamic. A structurally valid ZIP
    # with a missing @rpath target cannot launch even though unsigned/architecture checks pass.
    relative_framework='Frameworks/OpenSSL.framework/OpenSSL'
    require(relative_framework in clean, 'missing embedded arm64 OpenSSL framework')
    verify_device_architecture(restored/relative_framework)
    install_name='@rpath/OpenSSL.framework/OpenSSL'
    consumers=[]
    for image_path in clean:
        if image_path==relative_framework:continue
        deps=run('xcrun','otool','-arch','arm64','-L',restored/image_path,capture_output=True,text=True).stdout
        if any(line.strip().split(' (',1)[0]==install_name for line in deps.splitlines()[1:]):
            consumers.append(image_path)
    require(consumers, 'no compiled client resolves the expected pinned dynamic framework')
    report.update(embedded_openssl_arm64=True,openssl_clients=sorted(consumers))
    report.update(sha256=sha_file(provisional),ipa_bytes=provisional.stat().st_size,source_commit=os.environ.get('GITHUB_SHA'),
                  xcode=run('xcodebuild','-version',capture_output=True,text=True).stdout.strip(),
                  sdk=run('xcrun','--sdk','iphoneos','--show-sdk-version',capture_output=True,text=True).stdout.strip(),
                  removed_load_command_signatures=sorted(stripped),verified_resource_and_section_inventory=True,
                  signed_entitlements_present=False,apple_signature_display='not signed at all',device_install='not tested; re-signing required')
    artifact_dir.mkdir(parents=True,exist_ok=True)
    # No package is uploaded until this entire function and independent ad-hoc tests have succeeded.
    with provisional.open('rb') as src,output.open('xb') as dst:shutil.copyfileobj(src,dst,1024*1024)
    require(sha_file(output)==report['sha256'],'copy digest mismatch')
    with checksum.open('x') as f:f.write(report['sha256']+'  '+output.name+'\n')
    with report_file.open('x') as f:json.dump(report,f,indent=2,sort_keys=True);f.write('\n')
    print('Verified unsigned IPA:',output.name,report['sha256'])
