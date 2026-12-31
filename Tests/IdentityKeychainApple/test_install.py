import pathlib, subprocess, sys, unittest
from unittest.mock import patch
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parent))
import run

class SingleBoundedInstall(unittest.TestCase):
    def test_one_install_exact_device_no_alternate(self):
        with patch.object(run,'command',return_value='') as command:
            duration=run.install_probe('owned-id',pathlib.Path('own.app'))
            command.assert_called_once_with('xcrun','simctl','install','owned-id',pathlib.Path('own.app'),limit=180)
            self.assertGreaterEqual(duration,0)
    def test_timeout_not_a_pass_or_retry(self):
        with patch.object(run,'command',side_effect=subprocess.TimeoutExpired('simctl',180)) as command:
            with self.assertRaises(run.StageFailure) as caught:run.install_probe('owned-id',pathlib.Path('own.app'))
            self.assertEqual(caught.exception.stage,'test-app-install-timeout')
            self.assertEqual(command.call_count,1)
    def test_command_refusal_is_not_misclassified_as_slow(self):
        with patch.object(run,'command',side_effect=run.StageFailure('original-tool-failure')):
            with self.assertRaises(run.StageFailure) as caught:run.install_probe('owned-id',pathlib.Path('own.app'))
            self.assertEqual(caught.exception.stage,'original-tool-failure')
