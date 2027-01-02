from pathlib import Path
import importlib.util,unittest
p=Path(__file__).parent/'P14/runtime273.py'
spec=importlib.util.spec_from_file_location('p14runtime',p)
rt=importlib.util.module_from_spec(spec);spec.loader.exec_module(rt)
class Exact273Tests(unittest.TestCase):
    def test_apple_release_build_only(self):
        good=dict(identifier=rt.RUNTIME,isAvailable=True,version='27.3',buildversion='24C64')
        self.assertTrue(rt.inspect([good]));self.assertFalse(rt.inspect([]))
        for bad in [[good,good],[{**good,'buildversion':'beta'}],[{**good,'isAvailable':False}],[{**good,'version':'27.2'}]]:
            with self.assertRaises(rt.AdmissionError):rt.inspect(bad)
    def test_never_download_on_unknown_or_low_budget(self):
        for has,free,allow in [(True,0,True),(False,rt.INSTALL_MIN-1, True),(False,rt.INSTALL_MIN,False)]:
            with self.assertRaises(rt.AdmissionError):rt.choose_download(has,free,allow)
        self.assertFalse(rt.choose_download(True,rt.EXISTING_MIN,False))
        self.assertTrue(rt.choose_download(False,rt.INSTALL_MIN,True))
