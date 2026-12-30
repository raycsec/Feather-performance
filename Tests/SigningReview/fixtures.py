import datetime, hashlib, plistlib, struct, sys
from pathlib import Path
t=Path(sys.argv[1])
(t/"expected-sha256").write_text(hashlib.sha256((t/"Selected.der").read_bytes()).hexdigest().upper())
now=datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
g={"application-identifier":"PREFIX1234.org.fixture.*","com.apple.developer.team-identifier":"TEAM123456",
   "keychain-access-groups":["PREFIX1234.*"],"get-task-allow":True,"aps-environment":"development"}
p={"CreationDate":now-datetime.timedelta(hours=1),"ExpirationDate":now+datetime.timedelta(days=1),
   "Platform":["iOS"],"ProvisionedDevices":["DO-NOT-DISPLAY-DEVICE"],"ApplicationIdentifierPrefix":["PREFIX1234"],
   "TeamIdentifier":["TEAM123456"],"Entitlements":g,"DeveloperCertificates":[(t/"Other.der").read_bytes(),(t/"Selected.der").read_bytes()]}
for k in ("live","expired","mismatch"):
    q=p.copy()
    if k=="expired": q["ExpirationDate"]=now-datetime.timedelta(hours=1)
    if k=="mismatch": q["DeveloperCertificates"]=[(t/"Other.der").read_bytes()]
    (t/(k+".plist")).write_bytes(plistlib.dumps(q))
# Inert shape-only byte arrays, no runnable code or valid signatures. Tests read metadata, never sign or install.
def make_bundle(root,bid,claims):
    root.mkdir(parents=True)
    (root/"Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":bid,"CFBundleExecutable":"Shape"}))
    xml=plistlib.dumps(claims)
    sl=struct.pack(">II",0xfade7171,8+len(xml))+xml
    sb=struct.pack(">IIIII",0xfade0cc0,20+len(sl),1,5,20)+sl
    mh=struct.pack("<IIIIIIII",0xfeedfacf,0,0,0,1,16,0,0)+struct.pack("<IIII",0x1d,16,48,len(sb))+sb
    (root/"Shape").write_bytes(mh)
app=t/"Own.app";make_bundle(app,"org.fixture.main",{"keychain-access-groups":["PREFIX1234.my-own-keychain"],"aps-environment":"development"})
make_bundle(app/"PlugIns"/"Widget.appex","org.alien.widget",{"com.apple.security.application-groups":["group.not-granted"],"test.unknown":"private-not-for-display"})
