"""Narrow evidence checks for the actual P14 Apple lane, not a simulator substitute."""
from pathlib import Path
import os, re, shutil, subprocess, uuid

VERSION, BUILD = "27.3", "24C64"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"

class EvidenceError(ValueError): pass

def check(ok, why):
    if not ok: raise EvidenceError(why)

CIRCLE_BRANCH = "verify/feather-p14-circle273-postflight9"
CIRCLE_PROJECT = "fe9fac3e-7d78-419f-9059-de023e2cb519"
CIRCLE_DEV = "/Applications/Xcode-27.3.app/Contents/Developer"
CIRCLE_TEMP = Path("/tmp/feather-p14-circle")

def is_circle(env):
    return env.get("CIRCLECI") == "true"

def work_temp(env):
    return CIRCLE_TEMP if is_circle(env) else Path(env["RUNNER_TEMP"])

def context(env):
    if is_circle(env):
        # Never translate a Circle job into a GitHub run ID or a made-up attempt.
        check(not any(env.get(k) for k in ("GITHUB_ACTIONS","GITHUB_SHA","GITHUB_RUN_ID")),
              "mixed-ci-context")
        check(env.get("CIRCLE_PROJECT_ID") == CIRCLE_PROJECT, "wrong-circle-project-id")
        check((env.get("P14_REPO_OWNER"), env.get("P14_REPO_NAME")) ==
              ("raycsec","Feather-performance") and env.get("CIRCLE_BRANCH") == CIRCLE_BRANCH
              and not env.get("CIRCLE_TAG") and env.get("CIRCLE_JOB") == "p14-files",
              "wrong-circle-project-branch-job")
        sha, number = env.get("CIRCLE_SHA1",""), env.get("CIRCLE_BUILD_NUM","")
        check(re.fullmatch(r"[0-9a-f]{40}",sha) and sha == env.get("P14_APPROVED_SHA") and
              number == "9" and number == env.get("P14_APPROVED_BUILD"),
              "unapproved-circle-revision-or-job-number")
        ids = {k:canonical_id(env.get(v,"")) for k,v in
               (("pipelineID","P14_PIPELINE_ID"),("workflowID","CIRCLE_WORKFLOW_ID"),
                ("jobID","CIRCLE_WORKFLOW_JOB_ID"),("projectID","CIRCLE_PROJECT_ID"))}
        return dict(provider="circleci", buildNumber=number, source=sha, **ids)
    run, attempt, sha = (env.get(k, "") for k in ("GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT", "GITHUB_SHA"))
    check(re.fullmatch(r"[1-9][0-9]*",run) and attempt=="1" and re.fullmatch(r"[0-9a-f]{40}",sha), "invalid-ci-context")
    return dict(runID=run, attempt=attempt, source=sha)

def exact_registration(rows):
    hits=[r for r in rows if r.get("identifier")==RUNTIME]
    if not hits: return None
    check(len(hits)==1 and hits[0].get("isAvailable") is True and hits[0].get("version")==VERSION and hits[0].get("buildversion")==BUILD,
          "runtime-identifier-present-but-not-exact")
    return {k: hits[0][k] for k in ("identifier","isAvailable","version","buildversion")}

def registered(receipt, ctx):
    check(all(receipt.get(k)==v for k,v in ctx.items()) and receipt.get("result")=="installed-and-verified" and
          receipt.get("architecture")=="arm64" and receipt.get("xcode")=="Xcode 27.3\nBuild version 27C47" and
          receipt.get("simulatorSDK")==VERSION, "missing-current-run-registration")
    observed=exact_registration([receipt.get("observedRuntime") or {}])
    check(observed is not None,"missing-observed-registration")
    return observed

def canonical_id(value):
    check(isinstance(value,str) and bool(re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}",value)), "invalid-target-uuid")
    return str(uuid.UUID(value))

def target_value(simctl, target, key, timeout):
    env={k:v for k,v in os.environ.items() if not k.startswith(("SIMCTL_CHILD_","SIMULATOR_"))}
    # Never print the rest of the device or host environment, even on error.
    try:
        r=subprocess.run([simctl,"getenv",target,key],stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,
                         timeout=timeout,env=env,text=True,encoding="utf-8")
    except subprocess.TimeoutExpired:
        raise EvidenceError("target-query-timeout:"+key) from None
    check(r.returncode==0,"target-query-failed:"+key)
    return r.stdout.strip()

def attest_boot(simctl, target, name, registration, get=target_value):
    uid=canonical_id(target)
    expected={"SIMULATOR_UDID":uid,"SIMULATOR_DEVICE_NAME":name,"SIMULATOR_RUNTIME_VERSION":registration["version"],
              "SIMULATOR_RUNTIME_BUILD_VERSION":registration["buildversion"]}
    observed={}
    for key,desired in expected.items():
        raw=get(simctl,target,key,45)
        check(raw,"missing-target-field:"+key)
        actual=canonical_id(raw) if key=="SIMULATOR_UDID" else raw
        check(actual==desired,"wrong-target-field:"+key)
        observed[key]=actual
    return dict(device=observed["SIMULATOR_UDID"],name=observed["SIMULATOR_DEVICE_NAME"],os=observed["SIMULATOR_RUNTIME_VERSION"],
                build=observed["SIMULATOR_RUNTIME_BUILD_VERSION"],runtime=registration["identifier"])

def attest_summary(summary, boot):
    counts={"passedTests":1,"failedTests":0,"skippedTests":0,"expectedFailures":0}
    def matches(row):
        return all(type(row.get(k)) is int and row[k]==v for k,v in counts.items())
    check(type(summary.get("totalTestCount")) is int and summary["totalTestCount"]==1 and summary.get("result")=="Passed" and matches(summary),
          "unverified-native-summary")
    configs=summary.get("devicesAndConfigurations") or []
    check(len(configs)==1 and matches(configs[0]),"unverified-native-configuration")
    d=configs[0].get("device",{})
    check(d.get("architecture")=="arm64" and d.get("platform")=="iOS Simulator" and
          canonical_id(d.get("deviceId"))==boot["device"] and d.get("osVersion")==boot["os"] and
          d.get("osBuildNumber")==boot["build"],"xcresult-not-from-admitted-target")
    return {k:d[k] for k in ("architecture","platform","osVersion","osBuildNumber","deviceId")}

def volume_free():
    # APFS volumes can share the same space; these observations must never be added.
    volumes={"workspace":Path.cwd(),"runnerTemp":work_temp(os.environ),
             "developerLibrary":Path("/Library/Developer"),"homeLibrary":Path.home()/"Library"}
    return {k:shutil.disk_usage(path).free for k,path in volumes.items()}

def minimum(free):
    check(set(free)=={"workspace","runnerTemp","developerLibrary","homeLibrary"} and all(type(n) is int and n>=0 for n in free.values()),"invalid-free-space-observation")
    return min(free.values())

def update_sample(audit, free, floor):
    minimum(free)
    if not audit: audit.update(samples=0, first=dict(free), lowest=dict(free))
    audit["samples"]+=1; audit["last"]=dict(free)
    audit["lowest"]={k:min(n,audit["lowest"][k]) for k,n in free.items()}
    audit["sampledPeakVolumeDecreaseBytes"]=max(0,max(audit["first"][k]-n for k,n in audit["lowest"].items()))
    check(minimum(free)>=floor,"insufficient-space-during-build")
