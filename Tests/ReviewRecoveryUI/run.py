#!/usr/bin/env python3
"""Exercise the real review component with XCTest in a fresh, owned simulator; no signing workflow."""
import argparse, datetime, hashlib, json, os, pathlib, platform, plistlib, re, shutil, subprocess, sys, tempfile, time, uuid
from project import APP, APP_ID, TEST, SWIFT, KIT, project
from diagnostics import CASES, METHOD, REPAIR, METHODS, host_progress, run_xctest
P=pathlib.Path
ROOT=P(__file__).resolve().parents[2]
P11="56e9f7d46cf6b4e1c7ee2d9c70c7d80a81d73743"
P11_DIAGNOSTIC_PARENT="d4ade3f3617ac86b1ff2b6d371b70010b539c397"
RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-26-2"; DEVICE="com.apple.CoreSimulator.SimDeviceType.iPhone-17"
REV="0a6149bff4fb00921ce0ec1811f726b166638095"
class Failure(Exception): pass
def need(ok,msg):
    if not ok:raise Failure(msg)
def command(cmd,label,*,read=False,timeout=60):
    try:r=subprocess.run(list(map(str,cmd)),capture_output=True,timeout=timeout,check=False)
    except subprocess.TimeoutExpired:raise Failure(label+"-timeout") from None
    except OSError:raise Failure(label+"-unavailable") from None
    if r.returncode:
        if label=="build-component":
            # Locally generated CI source only; no paths or fixture materials. File and
            # line suffice to distinguish a toolchain error from an assertion failure.
            notes=re.findall(r"([_A-Za-z0-9]+\.(?:swift|c|h)):(\d+):(?:\d+:)?\s*(?:fatal )?error:",(r.stdout+r.stderr).decode(errors="replace"))
            for f,n in sorted(set(notes))[:8]:print("P8_COMPILE_ERROR",f,n,flush=True)
        raise Failure(label+"-exit-"+str(r.returncode))
    return r.stdout.decode(errors="strict").strip() if read else None

def fixture(out,openssl):
    if openssl is None:raise Failure("openssl-missing")
    # All three files and temporary secret material newly generated in a private temp directory for this run.
    priv=out/"private";priv.mkdir(mode=0o700)
    key,cert,der=priv/"fixture.key",priv/"fixture.pem",priv/"fixture.der"
    ssl=lambda *args:command([openssl,*args],"generate-disposable-input",timeout=35)
    ssl("req","-x509","-newkey","rsa:2048","-nodes","-keyout",key,"-out",cert,"-days","2","-subj","/CN=UI Fixture Only/O=Local QA")
    ssl("x509","-in",cert,"-outform","DER","-out",der)
    ssl("pkcs12","-export","-inkey",key,"-in",cert,"-out",out/"supplied.p12","-passout","pass:ui-fixture")
    now=datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    raw=priv/"fixture.plist"
    raw.write_bytes(plistlib.dumps({"Name":"Opaque UI fixture","CreationDate":now-datetime.timedelta(minutes=1),"ExpirationDate":now+datetime.timedelta(days=1),
        "Entitlements":{"application-identifier":"EXAMPLE001.org.example.fixture","get-task-allow":False},
        "Platform":["iOS"],"TeamIdentifier":["EXAMPLE001"],"ApplicationIdentifierPrefix":["EXAMPLE001"],"DeveloperCertificates":[der.read_bytes()]}))
    ssl("cms","-sign","-binary","-nodetach","-in",raw,"-signer",cert,"-inkey",key,"-outform","DER","-out",out/"allow.mobileprovision")

def resolve(spm,arch):
    found=list(spm.glob("checkouts/*/Frameworks/OpenSSL.xcframework/Info.plist"))
    need(len(found)==1,"OpenSSL-manifest-not-unique")
    f=found[0]; checkout=f.parents[2]
    need(command(["git","-C",checkout,"rev-parse","HEAD"],"dependency-identity",read=True)==REV,"wrong-OpenSSL-revision")
    command(["git","-C",checkout,"diff","--quiet","HEAD","--","Frameworks/OpenSSL.xcframework"],"modified-OpenSSL",timeout=60)
    lib=[x for x in plistlib.loads(f.read_bytes())["AvailableLibraries"] if x["SupportedPlatform"]=="ios" and x.get("SupportedPlatformVariant")=="simulator" and arch in x["SupportedArchitectures"]]
    need(len(lib)==1,"missing-simulator-slice")
    b=f.parent/lib[0]["LibraryIdentifier"]/lib[0]["BinaryPath"]; fw=f.parent/lib[0]["LibraryIdentifier"]/lib[0]["LibraryPath"]
    need(b.is_file() and fw.name=="OpenSSL.framework" and fw.is_dir() and b.resolve().is_relative_to(checkout.resolve()),"unexpected-framework-layout")
    command(["xcrun","lipo",b,"-verify_arch",arch],"simulator-architecture")
    header=command(["xcrun","otool","-arch",arch,"-hv",b],"simulator-image-type",read=True)
    need("DYLIB" in header or "OBJECT" in header,"unsupported-OpenSSL-image")
    return fw,"DYLIB" in header

COUNTS={"starts":4,"completions":4,"accepted":1,"rejected":3,"lastAcceptedGeneration":4,"selected":1}
REPAIR_COUNTS={"starts":2,"completions":2,"accepted":1,"rejected":1,"lastAcceptedGeneration":2,"selected":0,"writes":1,"rejectedWrongCredential":1}
def verify_cases(summary,tree,receipts,required):
    # The release caller always requires both exact test names and both receipts.
    need(required and len(set(required))==len(required) and set(required)<=set(METHODS),"bad-test-selection")
    need(set(receipts)==set(required),"unexpected-receipt-set")
    for key,value in [("passedTests",len(required)),("failedTests",0),("skippedTests",0)]:
        need(type(summary.get(key))==int and summary[key]==value,"unexpected-test-count")
    def walk(rows):
        for node in rows:
            if node.get("nodeType")=="Test Case":yield node
            else:yield from walk(node.get("children",[]))
    allcases=list(walk(tree.get("testNodes",[])))
    seen=[]
    for m in allcases:
        name=m.get("nodeIdentifier") or m.get("name","")
        case=re.search(r"(?:^|[/ .])(test[A-Za-z0-9_]+)(?:\(\))?$",name)
        need(case is not None and str(m.get("result","")).lower()=="passed","missing-exact-passed-test");seen.append(case.group(1))
    need(sorted(seen)==sorted(required),"unexpected-test-cases")
    for method in required:
        observed=receipts[method];expected={METHOD:COUNTS, REPAIR:REPAIR_COUNTS}[method]
        need(isinstance(observed,dict) and set(observed)==set(expected) and all(type(observed[k])==int and observed[k]==v for k,v in expected.items()),"missing-permitted-final-attempt")

def verify_receipts(summary,tree,counters,repair):
    verify_cases(summary,tree,{METHOD:counters,REPAIR:repair},METHODS)

def main():
    ap=argparse.ArgumentParser();ap.add_argument("--spm",required=True,type=P);ap.add_argument("--result",required=True,type=P)
    ap.add_argument("--candidate-preflight",action="store_true",help="isolate signed simulator host launch before the unchanged XCTest")
    ap.add_argument("--diagnostic-case",choices=sorted(CASES),
                    help="Run one exact isolated case only; cannot satisfy the full review gate.")
    a=ap.parse_args()
    methods=(CASES[a.diagnostic_case],) if a.diagnostic_case else METHODS
    dest=a.result.resolve()
    if dest.exists() or dest.is_relative_to(ROOT) or not dest.parent.is_dir():raise SystemExit("Fresh result outside the checkout required")
    sha=command(["git","-C",ROOT,"rev-parse","HEAD"],"git-head",read=True)
    need(re.fullmatch(r"[0-9a-f]{40}",sha) and os.getenv("GITHUB_SHA",sha)==sha,"candidate-mismatch")
    fields={"source":sha,"testMethods":list(methods),"schema":2,"coverage":"one-case-diagnostic" if a.diagnostic_case else "two-method-gate","outcome":"not-run","physicalDevice":False,"actualUserIdentityUsed":False,
        "installedOnPhysicalDevice":False,"authorizationOrSigningVerified":False,"scope":"Production review component, gate and metadata reader; synthetic presenter and credential-input files. Not the full Feather library, Keychain path, signer or device trust."}
    device=None;booted=False;success=False;stage="prerequisites";began=time.monotonic()
    try:
        need(sys.platform=="darwin","Apple-SDK-and-simulator-required")
        if os.getenv("GITHUB_ACTIONS"):
            need(os.environ.get("GITHUB_REPOSITORY","").lower()=="raycsec/feather-performance" and
                 a.spm.resolve()==(P(os.environ["RUNNER_TEMP"])/"feather-p8-probe-spm").resolve(),"wrong-dedicated-probe-input")
        # Reject uncommitted production/fixture files; simulation can use prepared
        # third-party paths from a prior job step but cannot tamper with the app.
        command(["git","-C",ROOT,"diff","--quiet","HEAD","--",*SWIFT,KIT,"Tests/ReviewRecoveryUI","Feather/Resources/SigningReview.xcstrings"],"dirty-fixture-or-product")
        if a.candidate_preflight:
            need(a.diagnostic_case=="credential" and os.getenv("GITHUB_REF")=="refs/heads/fix/p12-url-recovery","incorrect-probe-scope")
            command(["git","-C",ROOT,"diff","--quiet",P11,"HEAD","--",*SWIFT,KIT,
                     "Feather/Resources/SigningReview.xcstrings","Tests/ReviewRecoveryUI/project.py","Tests/SimulatorProbeInputs"],"changed-review-source")
            fields.update(productionBase=P11, diagnosticCase="credential", fullReviewGateSatisfied=False)
        elif a.diagnostic_case:
            need(command(["git","-C",ROOT,"show","-s","--format=%P","HEAD"],"diagnostic-parent",read=True)==P11_DIAGNOSTIC_PARENT,"unexpected-diagnostic-parent")
            need(command(["git","-C",ROOT,"show","-s","--format=%P","HEAD^"],"diagnostic-base",read=True)==P11,"not-frozen-P11")
            command(["git","-C",ROOT,"diff","--quiet",P11,"HEAD","--",*SWIFT,KIT,
                     "Feather/Resources/SigningReview.xcstrings","Tests/ReviewRecoveryUI/project.py",
                     "Tests/SimulatorProbeInputs"],"changed-release-input")
            fields.update(productionBase=P11, diagnosticCase=a.diagnostic_case, fullReviewGateSatisfied=False)
        if a.spm.resolve().name=='feather-p8-probe-spm':
            sys.path.insert(0,str(ROOT/'Tests/SimulatorProbeInputs'))
            from prepare import verify_consumer,Fail
            try:verify_consumer(a.spm.resolve())
            except Fail as error:raise Failure("pinned-input-"+str(error)) from None
        arch=platform.machine();need(arch in ("x86_64","arm64"),"unsupported-runner")
        fw,dynamic=resolve(a.spm.resolve(),arch)
        command(["xcrun","--sdk","iphonesimulator","--show-sdk-version"],"simulator-SDK")
        os.umask(0o077)
        with tempfile.TemporaryDirectory(prefix="Feather-review-UI-") as d:
            work=P(d); stage="project"
            fixture(work,shutil.which("openssl")); proj=project(ROOT,work,fw,dynamic)
            stage="create-simulator"
            device=command(["xcrun","simctl","create","Feather-review-"+str(uuid.uuid4()),DEVICE,RUNTIME],stage,read=True,timeout=45)
            need(re.fullmatch(r"[A-Fa-f0-9-]{36}",device),"bad-created-identifier")
            deadline=began+(1510 if a.candidate_preflight else 1150)  # Keep time for cleanup under the 21-minute CI step.
            def remaining(limit):return max(1,min(limit,int(deadline-time.monotonic())))
            def timed(cmd, label, limit):
                started=time.monotonic()
                try:return command(cmd,label,timeout=remaining(limit))
                finally:fields.setdefault("stageSeconds",{})[label]=round(time.monotonic()-started,2)
            derived=work/"derived";bundle=work/"observed.xcresult"
            xc=["xcodebuild","-quiet","-project",proj,"-scheme","Recovery","-configuration","Debug","-destination","platform=iOS Simulator,id="+device,
                "-destination-timeout","60","-derivedDataPath",derived,"-parallel-testing-enabled","NO","ARCHS="+arch,"ONLY_ACTIVE_ARCH=YES"]
            stage="build-component";timed(xc+["build-for-testing"],stage,720)
            # Avoid compiling against a simulator simultaneously doing first-boot migration.
            stage="boot-simulator";timed(["xcrun","simctl","boot",device],stage,70);booted=True
            stage="simulator-ready";timed(["xcrun","simctl","bootstatus",device,"-b"],stage,450)
            if a.candidate_preflight:
                stage="preflight-install"
                app=derived/"Build/Products/Debug-iphonesimulator"/(APP+".app")
                need(app.is_dir() and not app.is_symlink() and plistlib.loads((app/"Info.plist").read_bytes())["CFBundleIdentifier"]==APP_ID,"wrong-preflight-app")
                timed(["xcrun","simctl","install",device,app],stage,60)
                stage="preflight-launch";timed(["xcrun","simctl","launch",device,APP_ID,"--missing-credential-fixture"],stage,60)
                stage="preflight-visible"
                u=P(command(["xcrun","simctl","get_app_container",device,APP_ID,"data"],stage,read=True,timeout=remaining(20)))
                mark=u/"Documents"/"review-stage.json"
                until=time.monotonic()+remaining(75)
                expected={"case":"credential","generation":0,"phase":"host-visible"}
                while host_progress(mark)!=expected and time.monotonic()<until:time.sleep(0.5)
                need(host_progress(mark)==expected,"fixture-did-not-appear-in-independent-launch")
                fields["preflightHostVisible"]=True
                timed(["xcrun","simctl","terminate",device,APP_ID],"preflight-terminate",30)
                mark.unlink() # Only our synthetic one-run receipt; never report preflight as an XCTest observation.
            stage="interact-with-production-review"
            select=TEST+"/RecoveryUI"+("/"+methods[0] if a.diagnostic_case else "")
            # Default release gate remains both cases at its previous limits.
            # The isolated experiment grants no extra time to a single UI case.
            argv=[v for v in xc if v!="-quiet"]+["test-without-building","-only-testing:"+select,
                  "-test-timeouts-enabled","YES","-maximum-test-execution-time-allowance","180",
                  "-resultBundlePath",bundle]
            ev=run_xctest(argv,remaining(650 if a.candidate_preflight else 300))
            fields["interaction"]=ev
            # Only report presence, not a test verdict, for an incomplete result.
            ev["resultBundleCreated"]=bundle.is_dir()
            if ev["timeout"] or ev["exit"]!=0:
                try:
                    u=P(command(["xcrun","simctl","get_app_container",device,APP_ID,"data"],
                                "failed-fixture-container",read=True,timeout=remaining(10)))
                    ev["fixtureHost"]=host_progress(u/"Documents"/"review-stage.json")
                except (Failure,OSError):
                    ev["fixtureHost"]=None
                raise Failure(stage+("-timeout" if ev["timeout"] else "-exit-"+str(ev["exit"])))
            stage="independent-readback"
            get=lambda action:json.loads(command(["xcrun","xcresulttool","get","test-results",action,"--path",bundle],stage,read=True,timeout=remaining(30)))
            container=P(command(["xcrun","simctl","get_app_container",device,APP_ID,"data"],"fixture-container",read=True))
            def observed(filename):
                receipt=container/"Documents"/filename
                need(not receipt.is_symlink() and receipt.is_file() and receipt.stat().st_size<=2048,"missing-fixture-receipt")
                return json.loads(receipt.read_bytes())
            receipts={m:observed({METHOD:"recovery-evidence.json",REPAIR:"credential-evidence.json"}[m]) for m in methods}
            verify_cases(get("summary"),get("tests"),receipts,methods)
            if METHOD in receipts:fields["fixtureJobCounts"]=receipts[METHOD]
            if REPAIR in receipts:fields["missingCredentialCounts"]=receipts[REPAIR]
            notes={METHOD:["missing-PKCS12-disables-confirm-not-a-device-lock","same-identity-fresh-recheck-still-missing",
                    "select-another-after-old-worker-and-sheet-ended-does-not-start-signing","repaired-file-not-retroactive",
                    "new-report-read-real-CMS-and-leaf","only-last-explicit-confirm-accepted"],
                   REPAIR:["only-proven-missing-credential-offered-form","blank-without-explicit-empty-disabled",
                    "incorrect-fixture-input-rejected","one-validated-add-to-ephemeral-memory","subsequent-review-requires-explicit-consent"]}
            fields.update(outcome="diagnostic-case-passed" if a.diagnostic_case else "passed",
                sdk=command(["xcrun","--sdk","iphonesimulator","--show-sdk-version"],"SDK-version",read=True),
                simulator="iPhone 17 / iOS 26.2 / "+arch,observations=[n for m in methods for n in notes[m]])
            success=True
    except Exception as e:
        fields.update(outcome="failed",stage=stage,reason=str(e) if isinstance(e,Failure) else type(e).__name__)
    finally:
        if device and re.fullmatch(r"[A-Fa-f0-9-]{36}",device):
            if booted:
                try:command(["xcrun","simctl","shutdown",device],"shutdown-new-simulator",timeout=20)
                except Failure:pass # delete the same disposable device even when already shut down
            try:command(["xcrun","simctl","delete",device],"delete-new-simulator",timeout=25)
            except Failure:fields.update(outcome="failed",stage="cleanup",reason="delete-new-simulator-failed");success=False
        fields['elapsedSeconds']=int(time.monotonic()-began)
        with dest.open('x') as f:json.dump(fields,f,indent=2,sort_keys=True);f.write('\n')
    print("P8 review interaction:",fields["outcome"],fields.get("stage","complete"),fields.get("reason",""))
    return 0 if success else 1
if __name__=="__main__":sys.exit(main())
