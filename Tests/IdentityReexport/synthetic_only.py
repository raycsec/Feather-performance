"""Interoperability demonstration with self-created synthetic identities only.
The only argument is our compiled product reader; no identity/path/password input is accepted.
Original and new PKCS12 bytes stay in this process or anonymous pipes. Never serialize an unencrypted key.
"""
import hashlib,json,pathlib,subprocess,sys
from datetime import datetime,timezone,timedelta
from cryptography import x509
from cryptography.hazmat.primitives import hashes,serialization as s
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID
assert len(sys.argv)==2
reader=pathlib.Path(sys.argv[1]).resolve()
assert reader.is_file() and reader.name=='feather-synthetic-pfx-reader'
# This is the existing reader's own fixed, public fixture credential, never an owner's credential.
pw=b'fixture-passphrase-with-known-value'
def cert(label,issuer,subject_key,issuer_key,ca):
    now=datetime.now(timezone.utc)
    subj=x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,label)])
    return (x509.CertificateBuilder().subject_name(subj).issuer_name(issuer or subj)
        .public_key(subject_key.public_key()).serial_number(x509.random_serial_number())
        .not_valid_before(now-timedelta(days=1)).not_valid_after(now+timedelta(days=1))
        .add_extension(x509.BasicConstraints(ca=ca,path_length=None),critical=True)
        .sign(issuer_key,hashes.SHA256()))
def export(k,c,chain):
    policy=(s.PrivateFormat.PKCS12.encryption_builder().kdf_rounds(200000)
        .key_cert_algorithm(pkcs12.PBES.PBESv2SHA256AndAES256CBC)
        .hmac_hash(hashes.SHA256()).build(pw))
    return pkcs12.serialize_key_and_certificates(b'feather-local-fixture',k,c,chain,policy)
def validate(buf,which='correct'):
    words=subprocess.check_output([str(reader),'untouched','/dev/stdin',which],
        input=buf,timeout=20).decode('ascii').strip().split()
    assert len(words)==3
    return int(words[1]),words[2]
def spki(key):
    return key.public_bytes(s.Encoding.DER,s.PublicFormat.SubjectPublicKeyInfo)
def cert_der(c):return c.public_bytes(s.Encoding.DER)
ca_key=ec.generate_private_key(ec.SECP256R1());subject=ec.generate_private_key(ec.SECP256R1())
ca=cert('Generated fixture issuer',None,ca_key,ca_key,True)
leaf=cert('Generated fixture identity',ca.subject,subject,ca_key,False)
original=export(subject,leaf,[ca]);original_digest=hashlib.sha256(original).digest()
fingerprint=leaf.fingerprint(hashes.SHA256()).hex().upper()
assert validate(original)==(1,fingerprint) and validate(original,'intentionally-wrong')[0]!=1
# Refuse pre-authentication failure; do not use a weaker policy, guess alternatives or accept a missing MAC.
# For a real export the user must first authorize access to a source already known to authenticate safely.
k,c,chain=pkcs12.load_key_and_certificates(original,pw)
assert k is not None and c is not None and spki(k.public_key())==spki(c.public_key())
new=export(k,c,chain)
assert new!=original and hashlib.sha256(original).digest()==original_digest
assert validate(new)==(1,fingerprint) and validate(new,'intentionally-wrong')[0]!=1
k2,c2,chain2=pkcs12.load_key_and_certificates(new,pw)
assert cert_der(c2)==cert_der(leaf) and spki(k2.public_key())==spki(subject.public_key())
assert [cert_der(x) for x in chain2]==[cert_der(ca)]
corrupt=bytearray(new);corrupt[len(new)//2]^=1
assert validate(bytes(corrupt))[0]!=1
print(json.dumps({'test':'self-generated only; no user material or input accepted','exactReader':subprocess.check_output([reader,'version'],text=True).strip(),
    'sourceAndOutputMACAndPairAccepted':True,'certificateDERAndPublicKeyAndChainMatch':True,
    'bothRejectDifferentCredential':True,'tamperedOutputRejected':True,'sourceBytesUnchanged':True,
    'outputProfile':'PBES2 AES-256-CBC / PBKDF2-HMAC-SHA256, 200000 rounds, SHA-256 MAC',
    'wrotePrivateKeyOrIdentityToDisk':False,'profileOrDeviceAuthorizationTested':False},indent=2))
