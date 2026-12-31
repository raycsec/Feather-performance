"""Source/registration contract only; not a LaunchServices or provider UI witness."""
from pathlib import Path
import plistlib
import unittest

R = Path(__file__).resolve().parents[2]


class ExternalOpen(unittest.TestCase):
    def test_alternate_viewer_only(self):
        plist = plistlib.loads((R / 'Feather/Resources/Info.plist').read_bytes())
        self.assertIs(plist['LSSupportsOpeningDocumentsInPlace'], True)
        rows = plist['CFBundleDocumentTypes']
        types = [uti for row in rows for uti in row['LSItemContentTypes']]
        base = '$(PRODUCT_BUNDLE_IDENTIFIER)'
        self.assertCountEqual(types, ['com.apple.application-bundle', 'public.zip-archive',
                               'com.apple.itunes.ipa', base+'.ipa', base+'.tipa'])
        for row in rows:
            self.assertEqual((row['CFBundleTypeRole'], row['LSHandlerRank']), ('Viewer', 'Alternate'))
        declared = {r['UTTypeIdentifier']: r['UTTypeTagSpecification'] for r in plist['UTExportedTypeDeclarations']}
        self.assertEqual(set(declared), {base+'.ipa', base+'.tipa'})
        for suffix in ('ipa', 'tipa'):
            self.assertEqual(declared[base+'.'+suffix]['public.filename-extension'], [suffix])
            self.assertNotIn('application/octet-stream', declared[base+'.'+suffix].get('public.mime-type', []))
        self.assertIn('feather', plist['CFBundleURLTypes'][0]['CFBundleURLSchemes'])
        router = (R/'Feather/Utilities/ExternalDocuments/ExternalDocumentRouter.swift').read_text()
        self.assertIn('static let selectionTypes: [UTType] = [.data]', router)

    def test_inspect_before_explicit_choice(self):
        app = (R/'Feather/FeatherApp.swift').read_text()
        route = app.split('} else if url.isFileURL {', 1)[1].split('private var reviewingDocumentOrLink:', 1)[0]
        self.assertIn('guard !reviewingDocumentOrLink', route)
        self.assertIn('if let request = ExternalFolderOpen(url)', route)
        self.assertIn('incomingFolder = request', route)
        self.assertIn('archiveOffer = lease ?? LaunchFileLease(url)', route)
        for action in ('ExternalRun', 'Import.run', 'handlePackageFile', 'ExternalDocumentRouter.route'):
            self.assertNotIn(action, route)
        review = app.split('struct SystemArchiveReview:', 1)[1].split('class AppDelegate:', 1)[0]
        self.assertNotIn('.onAppear', review)
        self.assertIn('action: confirm', review)
        self.assertIn('probe?.cancel(); dismiss()', review)
        confirmed = review.split('private func confirm()', 1)[1]
        for guard in ('LibraryAccess.shared.ready, let url = file.archiveSource', 'ExternalDocumentRouter.route([url]',
                      'FR.handlePackageFile(selected)', 'withExtendedLifetime(source)', 'rejected: { issue = $0 }'):
            self.assertIn(guard, confirmed)
        view = (R/'Feather/Views/Library/ExternalAppFolderView.swift').read_text()
        self.assertIn('choose(initialURL)', view)
        self.assertIn('run(.save)', view)


if __name__ == '__main__':
    unittest.main()
