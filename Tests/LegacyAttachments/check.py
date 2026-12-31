"""Verify the retired optional decoder cannot be reached. No archive or executable is generated."""
import json, pathlib
r=pathlib.Path(__file__).resolve().parents[2]
fr=(r/'Feather/Utilities/FR.swift').read_text().split('static func signPackageFile(',1)[1]
assert fr.index('reason:.legacySigningArchive') < fr.index('Storage.shared.getFile') < fr.index('makeWritableCopy')
assert 'options.injectionFiles.isEmpty, options.disInjectionFiles.isEmpty' in fr
assert '!options.experiment_replaceSubstrateWithEllekit' in fr
assert 'reason:.legacySigningArchive)))); return' in fr
for file in ('Feather/Utilities/ARDecompression/AR.swift','Feather/Utilities/ARDecompression/Decompression.swift','Feather/Utilities/Handlers/TweakHandler.swift','Feather/Views/Signing/SigningTweaksView.swift'):
    assert not (r/file).exists(),file
prod=[(p,p.read_text()) for p in (r/'Feather').rglob('*.swift')]
for p,s in prod:
    for ref in ('AR(with:', 'func _handleDeb(', 'TweakHandler(app:', 'getInputFiles()', 'extractFile(at: &fileToProcess)', 'SigningTweaksView('):
        assert ref not in s,(p,ref)
s=(r/'Feather/Backend/Operations/JobWorkspaceCleaner.swift').read_text()
assert '"FeatherTweak_"' in s # conservative, owned-legacy-residue fallback still present
project=(r/'Feather.xcodeproj/project.pbxproj').read_text()
assert 'ellekit.deb' not in project and not (r/'Feather/Resources/ellekit.deb').exists()
assert 'SWCompression in Frameworks' not in project and 'productName = SWCompression;' not in project
keys=json.loads((r/'Feather/Resources/JobIssues.xcstrings').read_text())['strings']
key=next(k for k in keys if k.startswith('DEB attachments'))
assert len(keys[key]['localizations'])==16
assert all('DEB' in l['stringUnit']['value'] for l in keys[key]['localizations'].values())
print('PASS: preflight before staging, no active legacy readers or workspaces, existing safe collector and 16 localized reasons.')
