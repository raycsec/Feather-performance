"""Invoke only after the existing simulator gates. Report unavailable/error without turning it into a pass."""
import hashlib,json,os,pathlib,subprocess,sys
P=pathlib.Path
root=P(__file__).resolve().parents[2];temp=P(os.environ['RUNNER_TEMP']).resolve()
sha=os.environ['GITHUB_SHA'];assert subprocess.check_output(['git','rev-parse','HEAD'],text=True,cwd=root).strip()==sha
device=temp/'tested-product/Feather-unsigned.ipa';report=json.loads((device.parent/'Feather-unsigned.verification.json').read_text())
def artifact_ok():
    return device.is_file() and report['source_commit']==sha and report['ipa_bytes']==device.stat().st_size and report['sha256']==hashlib.file_digest(device.open('rb'),'sha256').hexdigest()
if not artifact_ok():raise SystemExit('Unverified input device artifact.')
out=temp/'Feather-activity-evidence';out.mkdir(exist_ok=False)
normal=out/'activity.json';restart=out/'relaunch.json';grant=out/'continued.json'
cmd=[sys.executable,'-B',str(root/'Tests/ActivityApple/run.py'),'--result',str(normal),'--relaunch-result',str(restart),
     '--grant-result',str(grant),'--spm',str(temp/'spm'),'--reuse-finished-ci-derived',str(temp/'feather-p2-ui/derived')]
try:code=subprocess.run(cmd,cwd=root,timeout=3020).returncode
except subprocess.TimeoutExpired:code=124
ok=artifact_ok()
if not ok:code=1
def readcase(file):
    if not file.is_file():return 'not-run-or-missing'
    val=json.loads(file.read_text())
    if val.get('source')!=sha or val.get('testOnly') is not True or val.get('physicalDevice') is not False:return 'invalid'
    return val.get('result','invalid')
checks={'activityObject':readcase(normal),'sameDaemonGenerationAcrossTwoProcesses':readcase(restart),'continuedSystemGrant':readcase(grant)}
if code==0 and not all(v=='passed' for v in checks.values()):code=1
(out/'summary.json').write_text(json.dumps({'source':sha,'exit':code,'status':'verified' if code==0 else ('unavailable-or-not-held' if code==77 else 'failed-or-incomplete'),
   'artifactsObserved':checks,'originalDeviceIPAUnchanged':ok,'instrumentedSimulatorOnly':True,'physicalDeviceOrIslandVisuals':False,'userForceQuitTested':False},indent=2)+'\n')
raise SystemExit(code)
