"""Static regression gate for in-app first-party promotions, not a traffic trace."""
from pathlib import Path
import json
r=Path(__file__).resolve().parents[2];views=r/'Feather/Views'
swift='\n'.join(p.read_text() for p in views.rglob('*.swift'))
for token in ('SettingsDonationCellView','sponsors.claration.dev','github.com/sponsors/','Visit Patreon','repository.patreonURL'):
    assert token not in swift,token
catalog=json.loads((r/'Feather/Resources/Localizable.xcstrings').read_text())['strings'];assert not {'Visit Patreon','Remove this Alert','Donate'}&catalog.keys()
about=(views/'Settings/About/AboutView.swift').read_text()
assert 'NBSection(.localized("Credits"))' in about and 'AsyncImage' not in about and 'UIApplication.open("https://github.com/' in about
resolved=list((r/'Feather.xcworkspace').rglob('Package.resolved'))+list((r/'Feather.xcodeproj').rglob('Package.resolved'))
assert resolved
for p in resolved:
    raw=p.read_text().lower()
    for sdk in ('google-mobile-ads','applovin','mopub','ironsource','chartboost','appsflyer','facebook-ios-sdk','firebase-ios-sdk'):
        assert sdk not in raw,sdk
assert (r/'LICENSE').is_file()
print('PASS: in-app promotion surfaces removed; contributor attribution and source metadata supported; no listed ad SDK in resolved packages')
