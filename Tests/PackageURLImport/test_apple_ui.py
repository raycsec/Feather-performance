import contextlib,hashlib,importlib.util,json,pathlib,sqlite3,subprocess,sys,tempfile,unittest,uuid
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parent))
import apple_ui as ui
from unittest.mock import patch

class Checks(unittest.TestCase):
 def test_expired_case_never_starts_another_tool(self):
  token=ui.CASE_DEADLINE.set(ui.time.monotonic()-1)
  try:
   with patch.object(ui.subprocess,'run') as run:
    with self.assertRaisesRegex(ui.StageError,'^installSimulatorProduct-case-deadline$'):
     ui.call(['simctl'],240,'installSimulatorProduct')
    run.assert_not_called()
  finally:ui.CASE_DEADLINE.reset(token)
 def test_timeout_preserves_exact_stage_and_only_fixed_public_marker(self):
  with patch.object(ui.subprocess,'run',side_effect=subprocess.TimeoutExpired('xcodebuild',330,output=b'PRIVATE\nP9_URL submit\nP9_URL row')):
   with self.assertRaisesRegex(ui.StageError,'^release-ui-execution-timeout-last-row$'):
    ui.call(['xcodebuild'],330,'release-ui-execution')
  with patch.object(ui.subprocess,'run',side_effect=subprocess.TimeoutExpired('simctl',240,stderr=b'private')):
   with self.assertRaisesRegex(ui.StageError,'^installSimulatorProduct-timeout$'):
    ui.call(['simctl'],240,'installSimulatorProduct')
 def test_method_cannot_be_substituted(self):
  original=ui.call
  for passed,failed,skipped,name,ok in [(1,0,0,'testP9ManualOrdinaryAsset',True),(1,0,0,'testP9ManualStoreAsset',False),(0,0,1,'testP9ManualOrdinaryAsset',False),(1,1,0,'testP9ManualOrdinaryAsset',False)]:
   with self.subTest(passed=passed,skipped=skipped,name=name):
    def fake(args,*_):
     return json.dumps({'passedTests':passed,'failedTests':failed,'skippedTests':skipped} if 'summary' in args else {'testNodes':[{'nodeType':'Test Case','nodeIdentifier':name,'result':'Passed'}]})
    try:
     ui.call=fake
     if ok:ui.xc('none','testP9ManualOrdinaryAsset')
     else:
      with self.assertRaises(ui.StageError):ui.xc('none','testP9ManualOrdinaryAsset')
    finally:ui.call=original
 def test_restored_tree_checks_contents_names_and_links(self):
  with tempfile.TemporaryDirectory() as t:
   r=pathlib.Path(t);(r/'a').write_bytes(b'hi');i=ui.tree_hash(r)
   (r/'a').rename(r/'b');self.assertNotEqual(i,ui.tree_hash(r));(r/'b').rename(r/'a')
   (r/'a').write_bytes(b'ho');self.assertNotEqual(i,ui.tree_hash(r))
   (r/'link').symlink_to(r/'a')
   with self.assertRaises(ui.StageError):ui.tree_hash(r)
 def test_missing_receipt_and_mismatched_committed_row_do_not_pass(self):
  with tempfile.TemporaryDirectory() as t:
   r=pathlib.Path(t);sha='a'*64;seal='b'*64;size=23;uid=str(uuid.uuid4())
   with self.assertRaisesRegex(ui.StageError,'noOriginalReceipt'):ui.attest_db(r,size,sha,r/'out','unused')
   records=r/'FeatherOriginalImportIndex-v1/records';records.mkdir(parents=True);f=records/(sha+'-23.json')
   base={'schema':1,'original':{'sha256':sha,'byteCount':size},'manifestSHA256':seal,'versionID':uid,'checksum':'x'};f.write_text(json.dumps(base))
   with self.assertRaisesRegex(ui.StageError,'receiptChecksum'):ui.attest_db(r,size,sha,r/'out','unused')
   base['checksum']=hashlib.sha256(f'Feather-Original-IPA/v1\n{sha}\n{size}\n{uid}\n{seal}'.encode()).hexdigest();f.write_text(json.dumps(base))
   v=r/'FeatherBundleSnapshots-v1'/uid;v.mkdir(parents=True);(v/'seal').write_bytes(bytes.fromhex(seal))
   with contextlib.closing(sqlite3.connect(r/'Feather.sqlite')) as cn:
    cn.execute('create table ZIMPORTED(ZUUID text,ZIDENTIFIER text)')
    cn.execute('insert into ZIMPORTED values(?,?)',(uid,'wrong.bundle'));cn.commit()
   with self.assertRaisesRegex(ui.StageError,'wrongLibraryRows'):ui.attest_db(r,size,sha,r/'out','unused')
 def test_runner_marker_is_diagnostic_only_and_whitelisted(self):
  with tempfile.TemporaryDirectory() as t:
   f=pathlib.Path(t)/'step'
   self.assertIsNone(ui.observed_test_step(f))
   for value in ui.STEPS:
    f.write_text(value);self.assertEqual(ui.observed_test_step(f),value)
   for value in (b'prefix submitted',b'link?token=xyz',b'Q'*17,b'\xff'):
    f.write_bytes(value);self.assertIsNone(ui.observed_test_step(f))
   f.write_text('submitted');link=f.with_name('link');link.symlink_to(f)
   self.assertIsNone(ui.observed_test_step(link))
 def test_only_bounded_public_job_evidence_is_read(self):
  with tempfile.TemporaryDirectory() as t:
   root=pathlib.Path(t);d=root/'Library/Application Support/FeatherOperations';d.mkdir(parents=True);f=d/'jobs-v1.json'
   f.write_text(json.dumps({'jobs':[{'kind':'download','status':'failed','stage':'Importing directly to library','current':0,'receivedPackageBytes':36883655,'terminalReason':'invalidArchive','title':'UNSAFE_PRIVATE','detail':'https://private.example/?token=PRIVATE'}]}))
   v=ui.observed_job(root);self.assertEqual(v['current'],0);self.assertEqual(v['receivedPackageBytes'],36883655);self.assertNotIn('PRIVATE',str(v))
   f.write_text(json.dumps({'jobs':[{'kind':'download','stage':'secret','terminalReason':'secret','status':'secret','current':-1}]}))
   v=ui.observed_job(root);self.assertNotIn('secret',str(v));self.assertNotIn('current',v)
 def test_fixed_public_addresses_only(self):
  self.assertEqual(set(ui.METHODS),{'ordinary','store'})
  self.assertEqual(len(ui.TREE),64)
  for _,f,size,h in ui.ASSETS:self.assertRegex(f,r'^IMUNavigator_\w+\.ipa$');self.assertGreater(size,1<<20);self.assertEqual(len(h),64)

if __name__=='__main__':unittest.main()
