#!/usr/bin/env python3
"""Validate only the phase-two/main feature delta, not inherited upstream UI."""
import json
from pathlib import Path
from check_feature_catalogs import ROOT,LANGS,formats,unique_pairs
IDENTICAL={'Page':{'fr'},'Bytes':{'de','es'},'Mode':{'id'}}
def check(root:Path=ROOT):
    keys=json.loads((root/'Tests/Localization/main-feature-keys.json').read_text())
    assert len(keys)==len(set(keys))==200
    d=json.loads((root/'Feather/Resources/Localizable.xcstrings').read_text(),object_pairs_hook=unique_pairs)
    assert d['sourceLanguage']=='en'
    for key in keys:
        local=d['strings'][key]['localizations']
        for lang in LANGS:
            unit=local[lang]['stringUnit'];v=unit['value']
            assert unit['state']=='translated' and v.strip() and formats(v)==formats(key),(key,lang)
            assert v!=key or lang in IDENTICAL.get(key,()),(key,lang,'source fallback')
            assert not any(ch in v for ch in ('\x00','\ufffd','\u202d','\u202e')),(key,lang)
            for token in ('APFS','PEM','ZIP','IPA','TIPA','TLS','iOS','localhost','Feather','256','24'):
                if token in key:assert token in v,(key,lang,token)
            if key.endswith('in Payload.'):assert 'Payload' in v,(key,lang)
    print(f'PASS main feature delta: {len(keys)} keys x {len(LANGS)} non-English locales (plus English source). Pre-existing upstream text is outside this coverage count.')
if __name__=='__main__':check()
