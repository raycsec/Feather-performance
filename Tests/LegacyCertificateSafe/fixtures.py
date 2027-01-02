"""Local disposable fixture only. No owner materials or caller-supplied filenames/passwords."""
import datetime as dt
import hashlib
from pathlib import Path
import plistlib
import subprocess
import sys

def run(*args):
    return subprocess.run(["openssl", *args], check=True, capture_output=True)

def main():
    if len(sys.argv) != 1 or any(Path.cwd().iterdir()) or Path.cwd().stat().st_mode & 0o077:
        raise SystemExit("Require an empty, private scratch directory and no arguments")
    pw = 'fixture-passphrase-with-known-value'
    now = dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)
    for title in ('leaf', 'other'):
        run('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-sha256',
            '-subj', '/CN=Local test '+title, '-keyout', title+'.key', '-out', title+'.pem')
        der = run('x509', '-in', title+'.pem', '-outform', 'DER').stdout
        Path(title+'.der').write_bytes(der)
        profile = {'Name':'RC2 certificate safe fixture', 'UUID':'9062BD45-89A1-4AEE-AFF0-A61102E89BD3',
                   'TeamIdentifier':['TEAM000001'], 'ApplicationIdentifierPrefix':['PREFIX0001'],
                   'CreationDate':now-dt.timedelta(days=1), 'ExpirationDate':now+dt.timedelta(days=1),
                   'Platform':['iOS'], 'DeveloperCertificates':[der],
                   'Entitlements':{'application-identifier':'PREFIX0001.org.example.fixture','get-task-allow':False}}
        Path('profile.plist').write_bytes(plistlib.dumps(profile))
        run('cms','-sign','-nodetach','-binary','-in','profile.plist','-signer',title+'.pem','-inkey',title+'.key',
            '-outform','DER','-out',title+'.mobileprovision')
    base = ['pkcs12','-export','-legacy','-in','leaf.pem','-certfile','other.pem','-iter','2048','-certpbe','PBE-SHA1-RC2-40','-passout','pass:'+pw]
    for label,key,mac in [('old','PBE-SHA1-3DES','SHA1'), ('aes-key','AES-256-CBC','SHA256')]:
        run(*base,'-inkey','leaf.key','-keypbe',key,'-macalg',mac,'-out',label+'.p12')
        info = run('pkcs12','-info','-legacy','-noout','-in',label+'.p12','-passin','pass:'+pw).stderr.lower()
        assert b'pbeWithSHA1And40BitRC2-CBC'.lower() in info and b'shrouded keybag' in info
    run(*base,'-inkey','leaf.key','-keypbe','AES-256-CBC','-nomac','-out','missing-mac.p12')
    run(*base,'-nokeys','-out','cert-only.p12')
    run(*base,'-inkey','leaf.key','-keypbe','AES-256-CBC','-certfile','leaf.pem','-out','ambiguous.p12')
    data=Path('old.p12').read_bytes()
    Path('trailing.p12').write_bytes(data+b'not part of the pfx')
    # Flip a byte within the encrypted content (well inside the certificate safe).
    damaged=bytearray(data);damaged[len(damaged)//4] ^= 1;Path('damaged.p12').write_bytes(damaged)
    Path('leaf.sha256').write_text(hashlib.sha256(Path('leaf.der').read_bytes()).hexdigest().upper())
    for name in ('leaf.key', 'other.key'):
        Path(name).unlink()
if __name__=='__main__': main()
