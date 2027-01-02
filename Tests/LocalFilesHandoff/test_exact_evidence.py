"""Host-independent protocol tests. Child tools here are test doubles, not Apple evidence."""
from pathlib import Path
import importlib.util, os, tempfile, time, unittest
from unittest.mock import patch

DIR=Path(__file__).parent
def load(name,p):
    spec=importlib.util.spec_from_file_location(name,p)
    obj=importlib.util.module_from_spec(spec);spec.loader.exec_module(obj)
    return obj
ev=load('p14ev',DIR/'P14/exact_evidence.py')
rt=load('p14rt',DIR/'P14/runtime273.py')
arm=load('p14arm',DIR/'native_runner.py')
UID='9DF9D14E-A604-496D-ACF7-C7EF84998621'
REG=dict(identifier=ev.RUNTIME,isAvailable=True,version=ev.VERSION,buildversion=ev.BUILD)
COUNTS=dict(passedTests=1,failedTests=0,skippedTests=0,expectedFailures=0)
def volumes(n):
    return {k:n for k in ('workspace','runnerTemp','developerLibrary','homeLibrary')}

class ExactEvidence(unittest.TestCase):
    def test_registration_is_bound_to_current_run_and_actual_row(self):
        ctx=ev.context(dict(GITHUB_RUN_ID='513',GITHUB_RUN_ATTEMPT='1',GITHUB_SHA='a'*40))
        r=dict(ctx,result='installed-and-verified',observedRuntime=REG,architecture='arm64',simulatorSDK='27.3',xcode='Xcode 27.3\nBuild version 27C47')
        self.assertEqual(ev.registered(r,ctx),REG)
        for key,v in [('attempt','2'),('source','b'*40),('runID','514'),('result','unverified'),('architecture','x64'),
                      ('simulatorSDK','27.4'),('xcode','Xcode 27.3'),('observedRuntime',{**REG,'buildversion':'beta'})]:
            with self.subTest(key=key),self.assertRaises(ev.EvidenceError):ev.registered({**r,key:v},ctx)
    def test_auto_registration_needs_no_dmg_or_second_import(self):
        with tempfile.TemporaryDirectory() as d:
            report={};states=iter((None,REG));calls=[]
            rt.prepare_runtime(report,Path(d),lambda:next(states),lambda a,b,c:calls.append(c),
                               lambda:volumes(50*rt.GIB),True,lambda:None)
            self.assertEqual(calls,['official-download']);self.assertEqual(report['importAttempts'],0);self.assertEqual(report['observedRuntime'],REG)
    def test_export_requires_one_import_and_actual_registered_build(self):
        with tempfile.TemporaryDirectory() as d:
            for final in [None,REG]:
                report={}; observations=iter((None,None,final)); calls=[]
                def command(a,b,stage):
                    calls.append(stage)
                    if stage=='official-download': (Path(a[-1])/'source.dmg').write_text('fixture')
                def attempt():rt.prepare_runtime(report,Path(d),lambda:next(observations),command,
                                            lambda:volumes(50*rt.GIB),True,lambda:None)
                if final:attempt()
                else:
                    with self.assertRaises(rt.AdmissionError):attempt()
                self.assertEqual(calls,['official-download','official-import'])
    def test_42gib_is_not_a_feather_peak_disk_measurement(self):
        report={};calls=[]
        with tempfile.TemporaryDirectory() as d:
            with self.assertRaisesRegex(rt.AdmissionError,'insufficient-space'):
                rt.prepare_runtime(report,Path(d),lambda:None,lambda *a:calls.append(a),lambda:volumes(45373468672),True,lambda:None)
        self.assertFalse(calls);self.assertEqual(report['downloadAttempts'],0)
        self.assertEqual(report['freeBytesBefore']['workspace'],45373468672)
    def test_targeted_boot_has_four_distinct_observations(self):
        fields={'SIMULATOR_UDID':UID,'SIMULATOR_DEVICE_NAME':'qa','SIMULATOR_RUNTIME_VERSION':'27.3','SIMULATOR_RUNTIME_BUILD_VERSION':'24C64'}
        seen=[]
        def query(tool,uid,key,budget):
            self.assertEqual((tool,uid,budget),('/x/simctl',UID,45))
            seen.append(key);return fields[key]
        proof=ev.attest_boot('/x/simctl',UID,'qa',REG,query)
        self.assertEqual(len(set(seen)),4);self.assertEqual(proof['device'],UID.lower())
        for key,wrong in [('SIMULATOR_UDID',''),('SIMULATOR_UDID','9df9d14e-a604-496d-acf7-c7ef84998622'),
                          ('SIMULATOR_DEVICE_NAME','wrong'),('SIMULATOR_RUNTIME_VERSION','27.2'),('SIMULATOR_RUNTIME_BUILD_VERSION','24C64b')]:
            with self.subTest(key=key),self.assertRaises(ev.EvidenceError):
                ev.attest_boot('/x/simctl',UID,'qa',REG,lambda s,i,k,b:wrong if key==k else fields[k])
    def test_real_child_target_getenv_sanitizes_and_times_out(self):
        with tempfile.TemporaryDirectory() as d:
            sh=Path(d)/'simctl'
            sh.write_text('#!/bin/sh\n[ "$1" = getenv ] && [ "$2" = target ] && [ "$3" = TEST ] && [ -z "${SIMCTL_CHILD_OVERRIDE+x}" ] && [ -z "${SIMULATOR_OVERRIDE+x}" ] || exit 7\nprintf "%s\\n" actual\n')
            sh.chmod(0o700)
            with patch.dict(os.environ,{'SIMCTL_CHILD_OVERRIDE':'value','SIMULATOR_OVERRIDE':'value'}):
                self.assertEqual(ev.target_value(sh,'target','TEST',2),'actual')
            with self.assertRaisesRegex(ev.EvidenceError,'target-query-failed'):ev.target_value(sh,'other','TEST',2)
            sh.write_text('#!/bin/sh\nexec sleep 2\n')
            with self.assertRaisesRegex(ev.EvidenceError,'target-query-timeout'):ev.target_value(sh,'target','TEST',.05)
    def test_xcresult_device_is_exact_and_zero_skips(self):
        b={'device':UID.lower(),'os':'27.3','build':'24C64'}
        d=dict(platform='iOS Simulator',architecture='arm64',deviceId=UID,osVersion='27.3',osBuildNumber='24C64')
        config=dict(COUNTS,device=d)
        s=dict(COUNTS,totalTestCount=1,result='Passed',devicesAndConfigurations=[config])
        self.assertEqual(ev.attest_summary(s,b),d)
        for change in [dict(result='Failed'),dict(skippedTests=1),dict(expectedFailures=1),dict(passedTests=True),
                       dict(devicesAndConfigurations=[]),dict(devicesAndConfigurations=[config,config])]:
            with self.assertRaises(ev.EvidenceError):ev.attest_summary({**s,**change},b)
        for key,val in [('deviceId',UID[:-1]+'2'),('osBuildNumber','24C64b'),('architecture','x86_64'),('platform','iOS'),('osVersion','27.2')]:
            with self.assertRaises(ev.EvidenceError):ev.attest_summary({**s,'devicesAndConfigurations':[{**config,'device':{**d,key:val}}]},b)
    def test_measurements_do_not_sum_shared_apfs_capacity(self):
        observations=[volumes(20),{**volumes(11),'workspace':10},volumes(18)]
        report={}
        for f in observations:ev.update_sample(report,f,10)
        self.assertEqual(report['sampledPeakVolumeDecreaseBytes'],10)
        self.assertEqual(report['samples'],3)
        with self.assertRaisesRegex(ev.EvidenceError,'insufficient-space'):
            ev.update_sample(report,{**volumes(19),'runnerTemp':9},10)
        self.assertEqual(report['last']['runnerTemp'],9)
    def test_real_owned_build_interrupted_on_measured_low_space(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); script=root/'Tests/LocalFilesHandoff/build_arm.sh';script.parent.mkdir(parents=True)
            marker=root/'unexpected'
            script.write_text('sleep 0.4\ntouch "$1"\n')
            seen=[]
            def sample():
                seen.append(1)
                if len(seen)>1:raise ev.EvidenceError('insufficient-space-during-build')
            with self.assertRaisesRegex(ev.EvidenceError,'insufficient-space'):arm.compile_release(root,marker,2,sample,.05)
            time.sleep(.45);self.assertFalse(marker.exists())
    def test_build_success_records_final_space(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d);script=root/'Tests/LocalFilesHandoff/build_arm.sh';script.parent.mkdir(parents=True);script.write_text('exit 0\n')
            observations=[]
            arm.compile_release(root,root/'unused',2,lambda:observations.append(1),.1)
            self.assertGreaterEqual(len(observations),2)

if __name__=='__main__':unittest.main()
