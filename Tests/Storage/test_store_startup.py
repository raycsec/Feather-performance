"""Source-level regression guard for the fail-closed Core Data startup policy."""
from pathlib import Path
import unittest


class StoreStartupPolicy(unittest.TestCase):
    def test_open_failure_does_not_reset_the_library(self):
        source = (Path(__file__).resolve().parents[2] /
                  'Feather/Backend/Storage/Storage.swift').read_text()
        self.assertEqual(source.count('loadPersistentStores {'), 1)
        # Fail closed, rather than presenting a fresh, empty library.
        self.assertIn('if let error', source)
        self.assertIn('fatalError("Unable to open Feather library', source)
        for token in ('removeItem(', 'removeFileIfNeeded(', 'destroyPersistentStore',
                      '_destroyStore', 'UserDefaults.standard.set'):
            self.assertNotIn(token, source)


if __name__ == '__main__':
    unittest.main()
