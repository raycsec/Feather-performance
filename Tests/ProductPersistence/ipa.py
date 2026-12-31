"""Read the same-run unsigned product, verify both compiled models, then mount a synthetic SQLite using those very models."""
import argparse,hashlib,json,os,pathlib,plistlib,subprocess,sys,tempfile,zipfile
P=pathlib.Path
ROOT=P(__file__).resolve().parents[2]
MODELS='Payload/Feather.app/Feather.momd/'
def inspect(ipa,proof,sha,work):
    meta=json.loads(proof.read_text());size=ipa.stat().st_size
    with ipa.open('rb') as f:digest=hashlib.file_digest(f,'sha256').hexdigest()
    if not (meta['source_commit']==sha and meta['sha256']==digest and meta['ipa_bytes']==size and meta['signing']=='unsigned'):
        raise ValueError('Different or unverified product.')
    models=work/'Feather.momd';models.mkdir()
    with zipfile.ZipFile(ipa) as z:
        for n in ['Feather.mom','FeatherRetirement.mom','VersionInfo.plist']:
            items=[i for i in z.infolist() if i.filename==MODELS+n]
            if len(items)!=1 or not 0<items[0].file_size<=8*1024**2:raise ValueError('Missing/ambiguous compiled model member: '+n)
            (models/n).write_bytes(z.read(items[0]))
        # Xcode may ship optimized versions beside .mom. Exercise the same
        # default bundle lookup rather than silently throwing these files away.
        for n in ['Feather.omo','FeatherRetirement.omo']:
            items=[i for i in z.infolist() if i.filename==MODELS+n]
            if len(items)>1:raise ValueError('Ambiguous optimized model.')
            if items:
                if not 0<items[0].file_size<=8*1024**2:raise ValueError('Invalid optimized model member.')
                (models/n).write_bytes(z.read(items[0]))
    vi=plistlib.loads((models/'VersionInfo.plist').read_bytes())
    versions=vi['NSManagedObjectModel_VersionHashes'];old,new=versions['Feather'],versions['FeatherRetirement']
    baseline=json.loads((ROOT/'Tests/ProductPersistence/old-model.json').read_text())
    if vi['NSManagedObjectModel_CurrentVersionName']!='FeatherRetirement':raise ValueError('Wrong active model in built product.')
    if {k:v.hex() for k,v in old.items()}!=baseline['entityVersionHashes']:raise ValueError('Old bundled model differs from the verified prior product.')
    if set(new)!=set(old)|{'PendingCertificateCleanup'} or any(new[k]!=old[k] for k in old):raise ValueError('Unexpected model change in bundled product.')
    return models,digest
def main():
    p=argparse.ArgumentParser();p.add_argument('ipa',type=P);p.add_argument('--manifest',type=P,required=True);p.add_argument('--source',required=True);p.add_argument('--result',type=P,required=True);a=p.parse_args()
    if sys.platform!='darwin':raise SystemExit('Actual Mac Core Data required for this product gate.')
    checkout=subprocess.check_output(['git','-C',str(ROOT),'rev-parse','HEAD'],text=True).strip()
    if a.source!=checkout or os.getenv('GITHUB_SHA',checkout)!=checkout:raise SystemExit('Wrong checkout for product evidence.')
    if a.result.resolve().is_relative_to(ROOT) or a.result.exists():raise SystemExit('Fresh external report required')
    with tempfile.TemporaryDirectory(prefix='Feather-bundled-models-') as f:
        work=P(f);models,digest=inspect(a.ipa,a.manifest,a.source,work);(work/'fixtures').mkdir()
        subprocess.run(['bash','Tests/PersistencePreview/combined-macos.sh',str(work/'fixtures'),str(models)],cwd=ROOT,timeout=150,check=True)
    with a.result.open('x') as f:json.dump({'source':a.source,'sha256':digest,'host':'Mac Core Data with models from unsigned iPhoneOS IPA','activeModel':'FeatherRetirement','oldModelComparedAgainst': 'P4 e5654d2','combinedMigrationAndRetirementPassed':True,'physicalIOSVerified':False,'usesRealCredentials':False},f,indent=2);f.write('\n')
if __name__=='__main__':main()
