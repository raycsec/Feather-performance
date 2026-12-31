from pathlib import Path
import plistlib,unittest
R=Path(__file__).resolve().parents[2]
class ExternalOpen(unittest.TestCase):
    def test_alternate_viewer_only(self):
        p=plistlib.loads((R/'Feather/Resources/Info.plist').read_bytes());self.assertIs(p['LSSupportsOpeningDocumentsInPlace'],True)
        rows=p['CFBundleDocumentTypes'];chosen=[x for x in rows if 'com.apple.application-bundle' in x['LSItemContentTypes']]
        self.assertEqual(len(chosen),1);self.assertEqual((chosen[0]['CFBundleTypeRole'],chosen[0]['LSHandlerRank']),('Viewer','Alternate'))
        self.assertFalse(any('public.folder' in x['LSItemContentTypes'] for x in rows))
    def test_inspect_before_explicit_choice(self):
        app=(R/'Feather/FeatherApp.swift').read_text()
        code=app.split('else if let request = ExternalFolderOpen(url)',1)[1].split('else if url.isFileURL',1)[0]
        self.assertIn('incomingFolder == nil',code);self.assertNotIn('ExternalRun',code);self.assertNotIn('Import.run',code)
        view=(R/'Feather/Views/Library/ExternalAppFolderView.swift').read_text()
        self.assertIn('choose(initialURL)',view);self.assertIn('run(.save)',view)
if __name__=='__main__':unittest.main()
