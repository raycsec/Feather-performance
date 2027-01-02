"""Real filesystem receipts and fail-closed transition tests on hosts without Xcode."""
import importlib.util
from pathlib import Path
import tempfile
import unittest
import uuid

ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location('p13_native_gate',ROOT/'Tests/LocalFilesHandoff/native_runner.py')
arm=importlib.util.module_from_spec(spec);spec.loader.exec_module(arm)


class NativeLane(unittest.TestCase):
    def test_environment_is_pinned(self):
        values=['Darwin arm64','Xcode 26.3\nBuild version 17C529','26.2',
                [dict(identifier=arm.RUNTIME,isAvailable=True,version='26.2')],[dict(identifier=arm.DEVICE)]]
        self.assertEqual(arm.validate(*values)['xcode'],'26.3')
        for i,bad in [(0,'Darwin x86_64'),(1,'Xcode 27\nBuild version 18A1'),(2,'26.4'),
                      (3,[dict(identifier=arm.RUNTIME,isAvailable=False,version='26.2')]),
                      (3,[dict(identifier=arm.RUNTIME,isAvailable=True,version='26.3')]),(4,[])]:
            other=values.copy();other[i]=bad
            with self.subTest(i=i,value=bad),self.assertRaises(arm.EnvironmentMismatch):arm.validate(*other)

    def test_each_of_five_stages_is_mandatory_and_ordered(self):
        for fail in [None,0,1,2,3,4]:
            calls=[]
            def step(i):
                def op():
                    calls.append(i)
                    if i==fail:raise RuntimeError('stage failed')
                    return 1.5 if i==1 else None
                return op
            with self.subTest(fail=fail):
                if fail is None:self.assertEqual(arm.with_parked_device(*(step(i) for i in range(5))),1.5)
                else:
                    with self.assertRaises(RuntimeError):arm.with_parked_device(*(step(i) for i in range(5)))
                self.assertEqual(calls,list(range(5 if fail is None else fail+1)))

    def test_two_real_marker_launches(self):
        with tempfile.TemporaryDirectory() as tmp:
            m=Path(tmp)/'receipt'; times=[0]; dev=str(uuid.uuid4()); bid='example.p13'
            def launch(*args,limit,stage):
                self.assertEqual(args[:5],('xcrun','simctl','launch',dev,bid))
                m.write_text(args[6]);return bid+': 218'
            def prove(old,n):
                return arm.write_launch_marker(launch,dev,bid,m,old,n,.5,
                                               lambda d:times.__setitem__(0,times[0]+d),lambda:times[0])
            first=prove(None,str(uuid.uuid4()));second=prove(first,str(uuid.uuid4()))
            self.assertNotEqual(first,second);self.assertEqual(m.read_text(),second)
            with self.assertRaisesRegex(ValueError,'changed-between-boots'):prove(first,str(uuid.uuid4()))
            with self.assertRaisesRegex(ValueError,'preexisting'):prove(None,str(uuid.uuid4()))

    def test_pid_is_not_a_launch_receipt(self):
        with tempfile.TemporaryDirectory() as tmp:
            m=Path(tmp)/'receipt';old=str(uuid.uuid4());m.write_text(old);t=[0]
            with self.assertRaisesRegex(ValueError,'not-ready'):
                arm.write_launch_marker(lambda *a,**k:'shelf: 123','device','shelf',m,old,str(uuid.uuid4()),.25,
                                        lambda d:t.__setitem__(0,t[0]+d),lambda:t[0])

    def test_early_nonzero_and_deadline_are_not_success(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);p=root/'Tests/LocalFilesHandoff/build_arm.sh'
            p.parent.mkdir(parents=True);p.write_text('exit 44\n')
            with self.assertRaisesRegex(ValueError,'build-failed'):arm.compile_release(root,root/'input')
            p.write_text('sleep 5\n')
            with self.assertRaisesRegex(ValueError,'build-timeout'):arm.compile_release(root,root/'input',.05)


if __name__=='__main__':unittest.main()
