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
    mh=struct.pack("<IIIIIIII",0xfeedfacf,0x0100000c,0,2,1,16,0,0)+struct.pack("<IIII",0x1d,16,48,len(sb))+sb
    (root/"Shape").write_bytes(mh)
app=t/"Own.app";make_bundle(app,"org.fixture.main",{"keychain-access-groups":["PREFIX1234.my-own-keychain"],"aps-environment":"development"})
make_bundle(app/"PlugIns"/"Widget.appex","org.alien.widget",{"com.apple.security.application-groups":["group.not-granted"],"test.unknown":"private-not-for-display"})

# All specimens carry the same arbitrary display name. Only the actual grant may matter.
for name,grant,prefixes in (
    ("all","PREFIX1234.*",["PREFIX1234"]),
    ("scoped","PREFIX1234.com.raysec.*",["OLDSEED000","PREFIX1234"]),
    ("main-only","PREFIX1234.com.raysec.feather",["PREFIX1234"]),
    ("scoped-other","PREFIX1234.com.example.*",["PREFIX1234"]),
    ("bad-prefix","PREFIX1234.*",["TEAM123456"]),
    ("bad-pattern","PREFIX1234.com.*.feather",["PREFIX1234"])):
    ent=dict(g);ent["application-identifier"]=grant
    obj=dict(p,Name="Fixture named Wildcard",ApplicationIdentifierPrefix=prefixes,Entitlements=ent)
    (t/(name+".plist")).write_bytes(plistlib.dumps(obj))

# Use a known bounded thin-header specimen on every host and an actual toolchain-linked,
# never-run original program as an additional independent case whenever available.
app=t/"Unsigned.app"; ext=app/"PlugIns"/"Live.appex"
test_binary=struct.pack("<8I",0xfeedfacf,0x0100000c,0,2,1,72,0,0)+struct.pack("<II16sQQQQIIII",0x19,72,b"__TEXT",0x100000000,4096,0,104,5,5,0,0)
for folder,name in ((app,"com.raysec.feather"),(ext,"com.raysec.feather.activity")):
    folder.mkdir(parents=True)
    (folder/"Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":name,"CFBundleExecutable":"Own","CFBundleVersion":"1"}))
    (folder/"Own").write_bytes(test_binary)

# Metadata containers exercise classification, not execution or signature validation.
index = struct.pack(">7I",0xcafebabe,1,0x0100000c,0,4096,len(test_binary),12)
(t/"multi").write_bytes(index+b"\0"*(4096-len(index))+test_binary)
(t/"broken-index").write_bytes(index+b"\0"*100)
# A bounded signature container without classic XML is not established to be unsigned.
der=struct.pack(">II",0xfade7172,10)+b"\x31\x00"
sig=struct.pack(">IIIII",0xfade0cc0,20+len(der),1,7,20)+der
(t/"no-xml").write_bytes(struct.pack("<12I",0xfeedfacf,0x0100000c,0,2,1,16,0,0,0x1d,16,48,len(sig))+sig)

# Same minimal explicit profile and bundle ID in every case: refusal is caused by
# the original claims' evidence, not by a wildcard or a different target's ID.
grant={"application-identifier":"PREFIX1234.com.raysec.feather",
       "com.apple.developer.team-identifier":"TEAM123456","get-task-allow":False,
       "keychain-access-groups":["PREFIX1234.com.raysec.feather"]}
(t/"minimum.plist").write_bytes(plistlib.dumps(dict(p,Name="Fixture named Wildcard",Entitlements=grant)))
make_bundle(t/"Opaque.app","com.raysec.feather",{"org.example.unrecognized-feature":True})
# Two-index specimen, one slice with a signature container that carries no classic XML.
def family(fname, first, second):
    p2=bytearray(second); struct.pack_into("<I",p2,4,0x01000007)
    table=struct.pack(">12I",0xcafebabe,2,0x0100000c,0,4096,len(first),12,
                      0x01000007,0,8192,len(p2),12)
    (t/fname).write_bytes(table+b"\0"*(4096-len(table))+first+b"\0"*(4096-len(first))+p2)
family("all-unsigned", test_binary, test_binary)
family("opaque-first", (t/"no-xml").read_bytes(), test_binary)
family("opaque-last", test_binary, (t/"no-xml").read_bytes())

# No live identity: the CA and leaf here are generated above within this fixture.
for label,items in [
    ("chain-match", [(t/"Other.der").read_bytes(),(t/"chain.der").read_bytes()]),
    ("chain-ca-only",[(t/"Other.der").read_bytes()]),
    ("chain-bad-list",[(t/"chain.der").read_bytes(), b"invalid certificate"])
]:
    (t/(label+".plist")).write_bytes(plistlib.dumps(dict(p,DeveloperCertificates=items)))
