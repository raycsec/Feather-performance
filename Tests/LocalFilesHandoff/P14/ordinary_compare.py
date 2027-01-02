"""Matched, fresh-device control: system-published ordinary folder vs app alias.
Reads synthetic destination for hash evidence only. Never passes a path to Feather.
"""
from pathlib import Path
from types import SimpleNamespace
import hashlib, json, os, plistlib, re, runpy, sqlite3, stat, tempfile, uuid
from contextlib import closing
D=Path(__file__).resolve().parent
r=SimpleNamespace(**runpy.run_path(str(D.parent/"run.py")))
PUBLISHER="org.example.feather.qa.ordinary-export"
FOLDER="Feather QA Published"
EXPORT="testP14ExportOrdinaryFolderWithFiles"
IMPORT="testP14OrdinaryProviderOpenResultAndPersistence"

def check(ok,label):
    if not ok:raise r.Failure(label)

def eligible(prior,ctx):
    """Only add the control when this very run reached the pre-Open branch.
    If the original passes, no change to its result and no needed control.
    """
    f=prior.get("externalFixture",{})
    original=prior.get("productRoute",[])
    alone=prior.get("standaloneAfterProductFailure",{})
    def stalled(rows):
        return (isinstance(rows,list)
                and any(isinstance(q,dict) and q.get("step")=="shelfDidNotOpen"
                        and q.get("visible")=={"shelf":True,"uniqueRoot":False,"downloads":False,"good":False,"bad":False}
                        for q in rows))
    return (prior.get("source")==ctx["source"]
            and all(prior.get("environment",{}).get(k)==v for k,v in ctx.items())
            and prior.get("buildStatus")=="passed" and prior.get("uiCommandStarted") is True
            and prior.get("result")=="failed" and prior.get("stage")=="external-picker-xctest-failed"
            and prior.get("lastUITestPhase") in r.NAV_FAILURES
            and f.get("sourceSealedBeforeColdPicker") is True and f.get("secondLaunchConfirmedAfterBuild") is True
            and stalled(original) and alone.get("status")=="not-demonstrated" and stalled(alone.get("route"))
            and alone.get("importAttempted") is False and alone.get("productPass") is False
            and isinstance(prior.get("resumedTarget"),dict) and prior["resumedTarget"]==prior.get("firstTarget")
            and prior["resumedTarget"].get("build")==r.exact.BUILD)

def publication(device_data,owner,receiver,observation=None):
    device_data=device_data.resolve(strict=True)
    owner=owner.resolve(strict=True);receiver=receiver.resolve(strict=True)
    check(device_data.name=="data" and owner!=receiver and all(p.is_relative_to(device_data) for p in (owner,receiver)),"wrong-control-containers")
    note=r.gate.native.safe(owner,owner/"Library/Application Support/P14-export.json")
    st=note.lstat()
    check(stat.S_ISREG(st.st_mode) and st.st_nlink==1 and 0<st.st_size<=4096,"bad-publication-receipt")
    body=json.loads(note.read_bytes());check(isinstance(body,dict) and set(body)=={"folder","destination"} and body["folder"]==FOLDER,"bad-published-folder")
    raw=Path(body["destination"])
    check(raw.is_absolute() and ".." not in raw.parts and raw.name==FOLDER and not raw.is_symlink(),"bad-destination")
    dest=raw.resolve(strict=True)
    # Normalize standard /var -> /private/var aliases, but reject links below the device root.
    check(dest.is_dir() and dest.name==FOLDER and dest.is_relative_to(device_data) and dest!=device_data
          and not dest.is_relative_to(device_data/"Containers/Data/Application"),"not-an-ordinary-provider-destination")
    anchor=next((x for x in raw.parents if x.resolve(strict=True)==device_data),None)
    check(anchor is not None and dest==device_data/raw.relative_to(anchor),"linked-destination")
    case=r.source_case()
    bad=("bad","Feather-QA-Broken.ipa","",len(r.BAD_BYTES),hashlib.sha256(r.BAD_BYTES).hexdigest())
    files={}
    for role,c in (("valid",case),("negative",bad)):
        if observation is not None:observation["sourceCheck"]="checking-"+role
        f=r.gate.native.safe(dest,dest/c[1])
        # Preserve the original gated attestation itself. If it fails, record
        # only flags for the fixed synthetic file, not its path or contents.
        try:r.gate.native.attest(f,c)
        except r.gate.native.Stop:
            if observation is not None:
                try:meta=f.lstat()
                except OSError:observation["statAtAttestFailure"]="unavailable"
                else:
                    observation["statAtAttestFailure"]={
                        "regular":stat.S_ISREG(meta.st_mode),"oneLink":meta.st_nlink==1,
                        "mode0444":stat.S_IMODE(meta.st_mode)==0o444,"sizeExpected":meta.st_size==c[3]}
            raise
        st=f.lstat()
        files[c[1]]=(st.st_dev,st.st_ino,st.st_mtime_ns,c[3],c[4])
    return dest,files

def verify_ordinary_source(dev,owner,receiver,before,observation):
    """Keep job 8's fail-closed identity checks. Never collapse a sandbox
    path change and a verified file metadata change into 'bytes changed'."""
    observation["sourceCheck"]="not-checked"
    for role,app,expected in (("publisher",PUBLISHER,owner),("receiver",r.AUT,receiver)):
        same=r.container(dev,app)==expected
        observation[role+"PathUnchanged"]=same
        check(same,role+"-container-path-changed")
    observation["sourceCheck"]="checking-publication"
    after=publication(owner.parents[3],owner,receiver,observation)
    observation["sourceCheck"]="attested"
    differences=[]
    if after[0]!=before[0]:differences.append("destination")
    for role,name in (("valid",r.source_case()[1]),("negative","Feather-QA-Broken.ipa")):
        for i,field in enumerate(("device","inode","mtimeNs","size","sha256")):
            if before[1][name][i]!=after[1][name][i]:differences.append(role+"."+field)
    observation["snapshotDifferences"]=differences
    # Require equality of the entire snapshot as originally specified, even
    # if future snapshots include fields not described by the diagnostics.
    check(after==before,"exported-source-snapshot-changed")

def one_case(dev,spec,method,boot,result,seconds):
    r.tool('xcodebuild','test-without-building','-xctestrun',spec,'-destination','platform=iOS Simulator,id='+dev,
           '-only-testing:FeatherSmoke/FeatherSmoke/'+method,'-parallel-testing-enabled','NO','-test-timeouts-enabled','YES',
           '-maximum-test-execution-time-allowance',str(seconds),'-resultBundlePath',result,limit=seconds+120,stage=method)
    summary=json.loads(r.tool('xcrun','xcresulttool','get','test-results','summary','--path',result,stage='ordinary-summary'))
    destination=r.exact.attest_summary(summary,boot)
    rows=r.case_rows(json.loads(r.tool('xcrun','xcresulttool','get','test-results','tests','--path',result,stage='ordinary-case')))
    check(len(rows)==1 and rows[0].get('nodeIdentifier',rows[0].get('name','')).split('/')[-1]==method+'()'
          and str(rows[0].get('result')).lower()=='passed','wrong-ordinary-test-method')
    return destination

def run(derived,out,prior):
    ctx=r.exact.context(os.environ)
    check(eligible(prior,ctx),"control-prerequisite-not-proven")
    check(r.tool('git','rev-parse','HEAD')==ctx['source'] and not out.exists(),"wrong-control-source")
    runtime=r.exact.registered(json.loads((out.parent/'P14-runtime.json').read_text()),ctx)
    app=derived/'Build/Products/Release-iphonesimulator/Feather.app'
    specs=list((derived/'Build/Products').glob('*.xctestrun'))
    check(len(specs)==1 and plistlib.loads((app/'Info.plist').read_bytes())['CFBundleIdentifier']==r.AUT,"wrong-built-product")
    simctl=r.targeted.owned_simctl(r.tool('xcrun','--find','simctl',stage='resolve-simctl'),os.environ['DEVELOPER_DIR'])
    check(simctl is not None,"wrong-simctl")
    report=dict(**ctx,result="failed",sourceKind="system-save-ordinary-local-folder",originalAppContainerPassed=False,releaseAccepted=False)
    def save():
        data=json.dumps(report,sort_keys=True).encode();check(len(data)<=16384,"oversize-control-receipt")
        with tempfile.NamedTemporaryFile(dir=out.parent,delete=False) as f:
            f.write(data); name=f.name
        os.replace(name,out)
    dev=None
    try:
        with tempfile.TemporaryDirectory() as tmp:
            tmp=Path(tmp);source=r.build_shelf(tmp,'arm64',PUBLISHER)
            report['stage']='second-device';save()
            simname='Feather-Ordinary-'+str(uuid.uuid4())
            check(r.exact.minimum(r.exact.volume_free())>=12*2**30,'insufficient-space-for-paired-control')
            result=r.tool(simctl,'create',simname,'com.apple.CoreSimulator.SimDeviceType.iPhone-17',runtime['identifier'],limit=150,stage='create-control')
            check(str(uuid.UUID(result))!=str(uuid.UUID(prior['firstTarget']['device'])),'reused-product-device')
            dev=result
            r.tool(simctl,'boot',dev,limit=150,stage='control-boot')
            r.tool(simctl,'bootstatus',dev,'-b',limit=480,stage='control-bootstatus')
            boot=r.exact.attest_boot(simctl,dev,simname,runtime)
            report['controlDevice']=boot
            for installer,bid in ((source,PUBLISHER),(app,r.AUT)):
                r.tool(simctl,'install',dev,installer,limit=180,stage='install-control')
                installed=r.tool(simctl,'get_app_container',dev,bid,'app',stage='locate-control')
                if bid==PUBLISHER:
                    check(r.shelf.matches_bundle(dev,Path(installed),installer,bid),'installed-control-mismatch')
                else:
                    root=Path(installed).resolve(strict=True)
                    check(root.name=='Feather.app' and root.parent.parent.parts[-7:]==('CoreSimulator','Devices',dev,'data','Containers','Bundle','Application'),'unexpected-simulator-bundle')
                    b=plistlib.loads(r.gate.native.safe(root,root/'Info.plist').read_bytes())
                    check(b['CFBundleIdentifier']==bid and b['CFBundleExecutable']=='Feather','wrong-product-identity')
                    check(r.gate.native.digest(r.gate.native.safe(root,root/'Feather'),256<<20)==r.gate.native.digest(app/'Feather',256<<20),'different-installed-product')
            owner=r.container(dev,PUBLISHER);receiver=r.container(dev,r.AUT)
            report['stage']='native-save-to-files';save()
            report['nativeSaveDestination']=one_case(dev,specs[0],EXPORT,boot,tmp/'publisher.xcresult',155)
            report['stage']='read-only-published-source';save()
            before=publication(owner.parents[3],owner,receiver)
            report['externalSourceVerified']=True;report['stage']='ordinary-cold-product-open';save()
            report['nativeProductDestination']=one_case(dev,specs[0],IMPORT,boot,tmp/'ordinary.xcresult',450)
            report['stage']='source-and-db-postflight';save()
            report['sourcePostflight']={}
            verify_ordinary_source(dev,owner,receiver,before,report['sourcePostflight'])
            report['databaseReceipt']=r.gate.native.stored_record(receiver,r.source_case())
            db=r.gate.native.safe(receiver,receiver/'Library/Application Support/Feather.sqlite')
            with closing(sqlite3.connect(db.as_uri()+'?mode=ro',uri=True)) as conn:
                check(conn.execute('select count(*) from ZIMPORTED').fetchone()[0]==1,'duplicate-rows')
            report.update(result='passed',stage='ordinary-control-complete')
    except (r.Failure,r.gate.native.Stop,r.exact.EvidenceError,ValueError,OSError,sqlite3.Error,KeyError,TypeError) as e:
        report['error']=str(e) if isinstance(e,(r.Failure,r.gate.native.Stop,r.exact.EvidenceError)) else type(e).__name__
    finally:
        if dev:
            report['lastUITestPhase']=r.phases(dev)
            try:r.tool(simctl,'shutdown',dev,limit=75,stage='shutdown-control')
            except r.Failure:pass
            try:r.tool(simctl,'delete',dev,limit=90,stage='delete-control')
            except r.Failure:report.update(result='failed',cleanup='failed')
        save()
    return report['result']=='passed'
