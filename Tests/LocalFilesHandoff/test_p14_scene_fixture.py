"""IP-simulator fixture startup protocol tests; never claim Apple runtime evidence."""
from pathlib import Path
import json, os, plistlib, subprocess, tempfile, unittest, uuid
from unittest.mock import patch
from test_targeted_provider import run
from test_native_runner import arm

class SceneFixture(unittest.TestCase):
    def test_generated_actual_info_plist_wires_a_native_scene(self):
        # Execute the actual generator. Apple compiler/linker/sign commands must
        # be exercised by the real CI, not counted here as a native build.
        commands=[]
        with tempfile.TemporaryDirectory() as td,patch.object(run,'tool',side_effect=lambda *a,**kw:commands.append(a)):
            app=run.build_shelf(Path(td),'arm64')
            info=plistlib.loads((app/'Info.plist').read_bytes())
            self.assertIs(info['UIFileSharingEnabled'],True);self.assertIs(info['LSSupportsOpeningDocumentsInPlace'],True)
            m=info['UIApplicationSceneManifest']
            self.assertIs(m['UIApplicationSupportsMultipleScenes'],False)
            configs=m['UISceneConfigurations']['UIWindowSceneSessionRoleApplication']
            self.assertEqual(len(configs),1)
            c=configs[0];self.assertEqual(c['UISceneClassName'],'UIWindowScene')
            objc=(run.ROOT/'Tests/LocalFilesHandoff/FixtureShelf.m').read_text()
            self.assertIn('@interface '+c['UISceneDelegateClassName']+' : UIResponder <UIWindowSceneDelegate>',objc)
            self.assertIn('initWithWindowScene:',objc);self.assertIn('sceneDidBecomeActive:',objc)
            self.assertIn('create:YES error:&',objc)
            self.assertTrue(any('clang' in a for a in commands))

    def test_write_failure_phase_cannot_replace_app_marker(self):
        with tempfile.TemporaryDirectory() as td:
            root=Path(td);marker=root/'marker';diag=root/'diagnostic';n=str(uuid.uuid4())
            # Use a real, short child PID. Even confirmed exit is only an observation.
            child=subprocess.Popen(['true']);child.wait()
            diag.write_text(f'{child.pid}|{n}|marker-write-failed|cocoa|513')
            seen=[]
            with self.assertRaisesRegex(arm.EnvironmentMismatch,'not-ready'):
                arm.write_launch_marker(lambda *a,**kw:f'shelf: {child.pid}','d','shelf',marker,None,n,0,
                                        lambda _:None,lambda:1,diag,seen.append)
            v=seen[-1];self.assertEqual(v['marker'],'absent');self.assertTrue(v['returnedPID'])
            self.assertEqual(v['fixturePhase'],dict(status='current',phase='marker-write-failed',errorDomain='cocoa',errorCode=513))
            self.assertIn(v['hostPIDSample'],('pid-absent','pid-present','pid-inaccessible','pid-unknown'))
            self.assertNotIn(str(root),json.dumps(v));self.assertNotIn(n,json.dumps(v))

    def test_host_observes_only_bounded_current_fixture_data(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'d';n=str(uuid.uuid4());pid=os.getpid()
            for data,status in [(f'41|{n}|marker-written|none|0','other-launch'),
                                (f'{pid}|{uuid.uuid4()}|marker-written|none|0','other-launch'),
                                (f'{pid}|-|invalid-arguments|none|0','missing-nonce-on-returned-pid'),
                                (f'{pid}|{n}|SECRET|cocoa|4','invalid'),('x'*220,'wrong-size')]:
                p.write_text(data)
                self.assertEqual(arm._phase(p,pid,n),{'status':status})
            other=p.with_suffix('.alias');other.symlink_to(p)
            self.assertEqual(arm._phase(other,pid,n),{'status':'symlink'})

    def test_matching_diagnostic_and_running_pid_alone_do_not_pass(self):
        with tempfile.TemporaryDirectory() as td:
            b=Path(td);p=b/'marker';d=b/'phase';n=str(uuid.uuid4());old=str(uuid.uuid4())
            p.write_text(old)
            d.write_text(f'{os.getpid()}|{n}|marker-written|none|0')
            seen=[]
            with self.assertRaisesRegex(arm.EnvironmentMismatch,'not-ready'):
                arm.write_launch_marker(lambda *a,**k:f'app: {os.getpid()}','dev','app',p,old,n,0,
                                        lambda _:None,lambda:1,d,seen.append)
            self.assertEqual(seen[-1]['marker'],'different-nonce')
            self.assertEqual(seen[-1]['hostPIDSample'],'pid-present')
            self.assertEqual(seen[-1]['fixturePhase']['phase'],'marker-written')
    def test_nonzero_or_malformed_launch_separate_from_marker_timeout(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'m';n=str(uuid.uuid4())
            def failed(*a,**k):raise RuntimeError('synthetic launch failure')
            for command,reason in [(failed,'launch-command-error'),(lambda *a,**k:'no pid','unexpected-launch-output')]:
                seen=[]
                with self.assertRaises((RuntimeError,arm.EnvironmentMismatch)):
                    arm.write_launch_marker(command,'d','bid',p,None,n,0,lambda _:None,lambda:1,emit=seen.append)
                self.assertEqual(seen[-1],{'state':reason,'returnedPID':False})
    def test_original_two_nonce_proof_with_opaque_or_missing_diagnostics(self):
        with tempfile.TemporaryDirectory() as td:
            b=Path(td);p=b/'marker';d=b/'none';seen=[]
            def launch(*a,**kw):p.write_bytes(a[-1].encode());return f'app: {os.getpid()}'
            one,two=str(uuid.uuid4()),str(uuid.uuid4())
            for old,n in [(None,one),(one,two)]:
                self.assertEqual(arm.write_launch_marker(launch,'dev','app',p,old,n,0,
                                   lambda _:None,lambda:1,d,seen.append),n)
                self.assertEqual((seen[-1]['state'],seen[-1]['marker'],seen[-1]['fixturePhase']['status']),
                                 ('verified','matched','absent'))
