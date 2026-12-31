#!/usr/bin/env python3
"""Validate real device IPA localization, including the embedded Activity extension.
Plain/binary Apple string-table plists are read directly; macOS plutil handles
the legacy OpenStep .strings format. No execution of the downloaded product."""
import json,plistlib,shutil,subprocess,sys,zipfile
from pathlib import Path
from check_feature_catalogs import ROOT,LANGS,CATALOGS
HOST="Payload/Feather.app";WIDGET=HOST+"/PlugIns/FeatherActivity.appex"
RETIRED_KEYS=set(json.loads((ROOT/'Tests/NoPromotions/retired-source-labels.json').read_text()))
PROMO=('Feather.shouldStar','Go to our GitHub and give us a star!','sponsors.claration.dev','github.com/sponsors/claration','SettingsDonationCellView','Visit Patreon','Remove annoying alerts like these after getting beta access')
def decode_table(data):
    try: o=plistlib.loads(data)
    except plistlib.InvalidFileException:
        if not shutil.which('plutil'):raise ValueError('OpenStep strings need Apple plutil')
        o=plistlib.loads(subprocess.check_output(['plutil','-convert','xml1','-o','-','--','-'],input=data))
    if not isinstance(o,dict):raise ValueError('not a localized strings table')
    return o
def read_product_table(z,info):
    if info.file_size > 32*1024**2:
        raise ValueError('out-of-range table: '+info.filename)
    decoded=decode_table(z.read(info))
    if is_host_labels(info.filename) and RETIRED_KEYS.intersection(decoded):
        raise ValueError('retired first-party label in '+info.filename)
    return decoded

def is_host_labels(path):
    parts=path.split('/')
    return len(parts)==4 and '/'.join(parts[:2])==HOST and parts[2].endswith('.lproj') and parts[3]=='Localizable.strings'

def scan_compiled(z,scope):
    needles=[v.encode(enc) for v in PROMO for enc in ('utf-8','utf-16-le','utf-16-be')]
    overlap=max(map(len,needles))-1
    # Inspect every executable/resource in the built product using bounded chunks.
    for info in z.infolist():
        if info.filename.startswith(scope+'/') and (info.filename.lower().endswith('.deb')
                or '/SWCompression_SWCompression.bundle/' in info.filename):
            raise ValueError('retired optional signing-attachment resource in '+info.filename)
        if info.is_dir() or not info.filename.startswith(scope+'/'):continue
        with z.open(info) as f:
            tail=b''
            for chunk in iter(lambda:f.read(256*1024),b''):
                part=tail+chunk
                if any(n in part for n in needles):raise ValueError('known first-party promotion marker in '+info.filename)
                tail=part[-overlap:]
def verify_license(z,source):
    license_text=source.read_bytes()
    try: info=z.getinfo(HOST+'/LICENSE')
    except KeyError: raise ValueError("missing packaged GPL license") from None
    if info.file_size != len(license_text) or z.read(info) != license_text:
        raise ValueError("incomplete or different packaged GPL license")

def verify(product,r=ROOT):
    tables={Path(rel).stem:json.loads((r/rel).read_text())['strings'] for rel in CATALOGS}
    tables['ExternalApp']=json.loads((r/'Feather/Resources/ExternalApp.xcstrings').read_text())['strings']
    full=json.loads((r/'Feather/Resources/Localizable.xcstrings').read_text())['strings']
    tables['Localizable']={k:full[k] for k in json.loads((r/'Tests/Localization/main-feature-keys.json').read_text())}
    count=0
    with zipfile.ZipFile(product) as z:
        scan_compiled(z,HOST)
        # The application uses the canonical root license directly as a target resource.
        verify_license(z,r/'LICENSE')
        checked_host_labels=set()
        for bundle,names in [(HOST,tables.keys()),(WIDGET,['TaskProgress'])]:
            for table in names:
                rows=tables[table]
                for lang in LANGS:
                    path=bundle+'/'+lang+'.lproj/'+table+'.strings'
                    info=z.getinfo(path)
                    compiled=read_product_table(z,info)
                    if is_host_labels(path):checked_host_labels.add(path)
                    for key,x in rows.items():
                        expected=x['localizations'][lang]['stringUnit']['value']
                        if compiled.get(key)!=expected:raise ValueError(f'packaged translation mismatch: {path}: {key}')
                        count+=1
        # Also catch the source language and any additional installed locale.
        for info in z.infolist():
            if info.filename not in checked_host_labels and is_host_labels(info.filename):
                read_product_table(z,info)
    print(f'PASS: compiled app + Activity tables contain {count} tested translation values; known first-party promotion fingerprints absent. Not a screenshot, network trace or device installation.')
if __name__=='__main__':verify(Path(sys.argv[1]))
