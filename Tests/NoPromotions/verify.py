"""Static regression gate for in-app first-party promotions, not a traffic trace."""
from pathlib import Path
import json
r=Path(__file__).resolve().parents[2];views=r/'Feather/Views'
swift='\n'.join(p.read_text() for p in views.rglob('*.swift'))
for token in ('SettingsDonationCellView','sponsors.claration.dev','github.com/sponsors/','Visit Patreon','repository.patreonURL','recommendedSources','_fetchRecommendedRepositories','want your source to be featured'):
    assert token not in swift,token
catalog=json.loads((r/'Feather/Resources/Localizable.xcstrings').read_text())['strings'];assert not {'Visit Patreon','Remove this Alert','Donate'}&catalog.keys()
# Do not match a generic "star", "review", GitHub URL or a user's source metadata.
retired = set(json.loads((r/'Tests/NoPromotions/retired-source-labels.json').read_text()))
assert not (retired & catalog.keys()), "retired first-party source/CTA labels remain"
app_roots = [r/n for n in ('Feather', 'FeatherActivity', 'SharedProgress', 'NimbleKit/Sources')]
blocked = ('Feather.shouldStar', 'Go to our GitHub and give us a star!', 'SKStoreReviewController', 'AppStore.requestReview', '@Environment(\\.requestReview)')
for root in app_roots:
    for p in root.rglob('*'):
        if p.suffix.lower() not in {'.swift','.m','.mm','.js','.html','.strings','.xcstrings'}:
            continue
        contents=p.read_text()
        for marker in blocked:
            assert marker not in contents, f"first-party prompt guard: {p.relative_to(r)}: {marker}"
settings=(views/'Settings/SettingsView.swift').read_text()
assert 'Button(.localized("GitHub Repository")' not in settings
assert 'Submit Feedback' in settings and '/issues/new/choose' in settings
about=(views/'Settings/About/AboutView.swift').read_text()
assert 'NBSection(.localized("Credits"))' in about and 'AsyncImage' not in about and 'UIApplication.open("https://github.com/' in about
resolved=list((r/'Feather.xcworkspace').rglob('Package.resolved'))+list((r/'Feather.xcodeproj').rglob('Package.resolved'))
assert resolved
for p in resolved:
    raw=p.read_text().lower()
    for sdk in ('google-mobile-ads','applovin','mopub','ironsource','chartboost','appsflyer','facebook-ios-sdk','firebase-ios-sdk'):
        assert sdk not in raw,sdk
assert (r/'LICENSE').is_file()

add=(views/'Sources/SourcesAddView.swift').read_text()
assert 'SourceBatch.load(urls)' in add and 'FR.handleSource(_sourceURL)' in add
assert 'importSources(UIPasteboard.general.string)' in add and 'getSources()' in add
assert '.task {' not in add, 'source dialog must not launch unsolicited source requests'

print("PASS: known first-party promotion triggers and labels absent; source actions, credits and feedback retained; no listed ad SDK in resolved packages")
