"""Only ever reads the caller's freshly generated inert fixtures and this repository's public strings."""
import datetime, hashlib, json, os, pathlib, platform, plistlib, shutil, sys
P=pathlib.Path
tmp=P(sys.argv[2]); host='org.example.testspace.host';seed='TSTSEED001';team='TSTTEAM001'
if sys.argv[1]=='prepare':
    der=(tmp/'selected.der').read_bytes()
    (tmp/'expected-leaf.txt').write_text(hashlib.sha256(der).hexdigest().upper())
    now=datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    # Identical public leaf, date window, extra devices, display name and declared distribution class.
    meta={'Name':'Same synthetic name','TeamName':'Fixture team','TeamIdentifier':[team],'ApplicationIdentifierPrefix':[seed],
          'Platform':['iOS'],'CreationDate':now-datetime.timedelta(minutes=5),'ExpirationDate':now+datetime.timedelta(days=1),
          'ProvisionedDevices':['FAKE-ONE','FAKE-TWO','FAKE-THREE'],'DeveloperCertificates':[der]}
    base={'com.apple.developer.team-identifier':team,'get-task-allow':False,'keychain-access-groups':[seed+'.*']}
    advanced={'com.apple.developer.kernel.increased-memory-limit':True,'com.apple.developer.kernel.extended-virtual-addressing':True,
              'com.apple.security.application-groups':['group.org.example.fixture'],'aps-environment':'development'}
    for label,rule,delta in [('A','org.example.other.only',advanced),('B','org.example.testspace.*',{})]:
        p={**meta,'Entitlements':{**base,'application-identifier':seed+'.'+rule,**delta}}
        (tmp/(label+'.plist')).write_bytes(plistlib.dumps(p))
    for root,bid,kind in [(tmp/'Own.app',host,'APPL'),(tmp/'Own.app/PlugIns/Widget.appex',host+'.widget','XPC!')]:
        root.mkdir(parents=True)
        info={'CFBundleExecutable':'Own','CFBundleIdentifier':bid,'CFBundleVersion':'1','CFBundleShortVersionString':'1.0','CFBundlePackageType':kind}
        if kind=='XPC!':info['NSExtension']={'NSExtensionPointIdentifier':'com.apple.widgetkit-extension'}
        (root/'Info.plist').write_bytes(plistlib.dumps(info))
        shutil.copy2(tmp/'Own',root/'Own')
elif sys.argv[1]=='finish':
    obj=json.loads((tmp/'model.json').read_text())
    obj['host']=platform.system()+' '+platform.machine()
    binary=(tmp/'Own').read_bytes()
    assert all((tmp/x).read_bytes()==binary for x in ('Own.app/Own','Own.app/PlugIns/Widget.appex/Own'))
    obj['originalInertBinarySHA256']=hashlib.sha256(binary).hexdigest()
    obj['fixture']='Ephemeral privately generated synthetic non-Apple CMS and identities. No installed app or authenticated Apple permission.'
    catalog=json.loads(P('Feather/Resources/SigningReview.xcstrings').read_text())['strings']
    for row in obj['profiles']:
        for grant in row['advancedGrants']:
            if grant['declaredInProfile']:
                loc=catalog[grant['displayNote']]['localizations']['zh-Hans']['stringUnit']
                assert loc['state']=='translated' and loc['value'] and loc['value']!=grant['displayNote']
                grant['zhHansExplanationFromProductCatalog']=loc['value']
    with P(sys.argv[3]).open('x') as f:json.dump(obj,f,ensure_ascii=False,indent=2,sort_keys=True);f.write('\n')
    for r in obj['profiles']:print(r['profile'],r['scope'],r['selectedLeafMatchesDeveloperList'],len(r['keysVisibleInProfileDisclosure']),[x['targetScopeVerdict'] for x in r['targets']])
else:raise SystemExit(2)
