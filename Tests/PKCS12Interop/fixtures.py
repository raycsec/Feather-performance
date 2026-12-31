"""Construct NEW, synthetic, strongly protected inputs only; never accept or convert a supplied identity."""
import hashlib, json, os, pathlib, plistlib, subprocess, sys, datetime
P=pathlib.Path
PW='fixture-passphrase-with-known-value'
def run(*args,input=None):
    return subprocess.run(['openssl',*args],input=input,check=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE).stdout

def tlv(v):
    """Read one definite, small structural field from our own freshly generated DER."""
    assert len(v)>=2
    n=v[1];k=2
    if n>=128:
        count=n-128;assert 0<count<=4 and len(v)>=2+count
        n=int.from_bytes(v[2:2+count],'big');k+=count
    assert n<=len(v)-k
    return v[0],v[k:k+n],v[k+n:]
def enc(tag,body):
    n=len(body);nb=n.to_bytes(max(1,(n.bit_length()+7)//8),'big')
    return bytes([tag])+ (bytes([n]) if n<128 else bytes([128+len(nb)])+nb)+body
def parts(body):
    result=[]
    while body:
        t,x,body=tlv(body);result.append((t,x))
    return result
def cat(parts_):return b''.join(enc(t,x) for t,x in parts_)

def create(root):
    root.mkdir(mode=0o700,parents=False,exist_ok=False)
    assert root.stat().st_mode & 0o077==0
    here=P.cwd()
    try:
        os.chdir(root)
        run('req','-x509','-newkey','rsa:3072','-nodes','-days','2','-sha256','-subj','/CN=Disjoint fixture signer','-keyout','issuer.key','-out','issuer.pem')
        run('req','-new','-newkey','rsa:2048','-nodes','-subj','/CN=Inert application identity','-keyout','leaf.key','-out','leaf.csr')
        run('x509','-req','-in','leaf.csr','-CA','issuer.pem','-CAkey','issuer.key','-set_serial','424242','-days','2','-sha256','-out','leaf.pem')
        cert=run('x509','-in','leaf.pem','-outform','DER');P('leaf.der').write_bytes(cert)
        now=datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
        profile={'Name':'Local functional fixture','AppIDName':'Test only','TeamName':'Local tests','TimeToLive':1,'UUID':'91AC9963-6611-448D-8412-7219ED1C9DC4','Version':1,'TeamIdentifier':['TEAM000001'],'ApplicationIdentifierPrefix':['PREFIX0001'],
                 'Platform':['iOS'],'CreationDate':now-datetime.timedelta(days=1),'ExpirationDate':now+datetime.timedelta(days=1),
                 'DeveloperCertificates':[cert],'Entitlements':{'application-identifier':'PREFIX0001.org.example.p9','get-task-allow':False}}
        P('profile.plist').write_bytes(plistlib.dumps(profile));run('cms','-sign','-binary','-nodetach','-in','profile.plist','-signer','issuer.pem','-inkey','issuer.key','-outform','DER','-out','profile.mobileprovision')
        other=dict(profile,DeveloperCertificates=[run('x509','-in','issuer.pem','-outform','DER')])
        P('mismatch.plist').write_bytes(plistlib.dumps(other))
        run('cms','-sign','-binary','-nodetach','-in','mismatch.plist','-signer','issuer.pem','-inkey','issuer.key','-outform','DER','-out','mismatch.mobileprovision')
        # Match a reported profile's *types and counts only*. All values and the
        # CMS signature are ours. The opaque DER sample is not an Apple attestation.
        full=dict(profile,IsXcodeManaged=False,PPQCheck=False,ProvisionedDevices=['test-device'],
                  Entitlements={'application-identifier':'PREFIX0001.org.example.p9',
                                'com.apple.developer.team-identifier':'TEAM000001',
                                'get-task-allow':False,'keychain-access-groups':['PREFIX0001.org.example.p9']})
        full['DER-Encoded-Profile']=b'opaque dummy digest-bound value'
        optional={'AppIDName','TeamName','TimeToLive','Version','Name'}
        thin={k:v for k,v in full.items() if k not in optional}
        nested=dict(full,Entitlements=dict(full['Entitlements'],**{'org.example.future':{'flag':False,'opaque':b'fixture bytes','stamp':now}}))
        def profile_case(name,body=None,fmt=plistlib.FMT_XML,raw=None):
            P('content.tmp').write_bytes(raw if raw is not None else plistlib.dumps(body,fmt=fmt))
            run('cms','-sign','-binary','-nodetach','-in','content.tmp','-signer','issuer.pem','-inkey','issuer.key','-outform','DER','-out',name+'.cms')
        for name,body in [('schema-full',full),('schema-thin',thin),('schema-native',nested),
                          ('schema-no-platform',{k:v for k,v in full.items() if k!='Platform'}),
                          ('schema-empty-team',dict(full,TeamIdentifier=[])),('schema-wrong-team-type',dict(full,TeamIdentifier='no coercion')),
                          ('schema-wrong-profile-member',dict(full,DeveloperCertificates=other['DeveloperCertificates'])),
                          ('schema-non-certificate',dict(full,DeveloperCertificates=[b'not a certificate'])),
                          ('schema-bad-dates',dict(full,ExpirationDate='not a native Date')),
                          ('schema-wrong-prefix',dict(full,ApplicationIdentifierPrefix=['OTHER'])),
                          ('schema-incorrect-grants',dict(full,Entitlements=[])),
                          ('schema-bad-ppq',dict(full,PPQCheck=1)),('schema-not-dictionary',['not a profile'])]:
            profile_case(name,body)
        profile_case('schema-native-binary',nested,fmt=plistlib.FMT_BINARY)
        profile_case('schema-not-plist',raw=b'not a plist at all')
        P('schema-truncated.cms').write_bytes(P('schema-full.cms').read_bytes()[:-1])
        # A purely empty synthetic PFX-shaped object with an unassigned, private
        # test OID and a dummy tag. It has no key or identity to expose or transform.
        content=enc(0x30,enc(6,bytes.fromhex('2a864886f70d010701'))+enc(0xa0,enc(4,b'\x30\x00')))
        unknown=enc(0x30,enc(6,bytes.fromhex('2b0601040183b20301'))+enc(5,b''))
        fake=enc(0x30,enc(0x30,unknown+enc(4,b'X'*32))+enc(4,b'S'*16)+enc(2,b'\x01\x86\xa0'))
        P('unknown-scheme.p12').write_bytes(enc(0x30,enc(2,b'\x03')+content+fake))
        std=['pkcs12','-export','-in','leaf.pem','-certfile','issuer.pem','-keypbe','AES-256-CBC','-certpbe','AES-256-CBC','-macalg','SHA256','-iter','100000','-passout','pass:'+PW]
        run(*std,'-inkey','leaf.key','-out','modern.p12')
        raw=P('modern.p12').read_bytes()
        tag,body,end=tlv(raw);assert tag==0x30 and not end
        fields=parts(body);assert len(fields)==3
        # Two ordinary BER length forms in the PUBLIC outer sequence only; no
        # protected bytes, MAC, certificate, salt or KDF parameter is rewritten.
        P('outer-ber.p12').write_bytes(b'\x30\x80'+body+b'\x00\x00')
        nb=len(body).to_bytes(4,'big');P('wide-ber.p12').write_bytes(b'\x30\x84'+nb+body)
        # A distinct, intentionally incomplete negative produced by the fixture
        # generator; never try opening or publishing it as a signing identity.
        run(*std,'-inkey','leaf.key','-nomac','-out','missing-integrity.p12')
        run(*std,'-nokeys','-out','cert-only.p12')
        corrupt=bytearray(raw);tag,macBody=fields[2];assert tag==0x30
        dig=parts(parts(macBody)[0][1]);assert dig[1][0]==4 and len(dig[1][1])==32
        offset=raw.index(dig[1][1]);assert raw.count(dig[1][1])==1;corrupt[offset]^=1
        P('damaged-mac.p12').write_bytes(corrupt)
        P('trailing.p12').write_bytes(raw+b'fixture-suffix')
        modernHelp=subprocess.run(['openssl','pkcs12','-help'],capture_output=True).stderr
        if b'-pbmac1_pbkdf2' in modernHelp:
            run(*std,'-inkey','leaf.key','-pbmac1_pbkdf2','-pbmac1_pbkdf2_md','SHA256','-out','pbmac1.p12')
            b=P('pbmac1.p12').read_bytes()
            _,whole,tail=tlv(b);outer=parts(whole);assert not tail and len(outer)==3
            mac=parts(outer[-1][1]);assert len(mac) in (2,3) and mac[0][0]==0x30
            alg=parts(parts(mac[0][1])[0][1]);assert alg[0]==(6,bytes.fromhex('2a864886f70d01050e')) and alg[1][0]==0x30
            # RFC 9579 §4: for PBMAC1 ONLY this historical outer field is
            # ignored; the actual PBKDF2 parameters INSIDE alg[1] are checked
            # below and remain unmodified. No weakening of the real work factor.
            kdf=parts(parts(alg[1][1])[0][1]);assert kdf[0]==(6,bytes.fromhex('2a864886f70d01050c'))
            params=parts(kdf[1][1]);assert params[1][0]==2 and int.from_bytes(params[1][1],'big')==100000
            P('pbmac1-default-omitted.p12').write_bytes(enc(0x30,cat(outer[:2])+enc(0x30,cat(mac[:2]))))
            P('pbmac1-default-explicit.p12').write_bytes(enc(0x30,cat(outer[:2])+enc(0x30,cat(mac[:2]+[(2,b'\x01')]))))
        manifest={'source':'fresh temporary fixture, not an owner identity','pwIterations':100000,'cipher':'AES-256-CBC/PBES2',
                  'leaf':hashlib.sha256(cert).hexdigest(),'inputs':{p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(P('.').glob('*.p12'))}}
        P('manifest.json').write_text(json.dumps(manifest))
    finally:os.chdir(here)
if __name__=='__main__':create(P(sys.argv[1]).resolve())
