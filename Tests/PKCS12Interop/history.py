"""Optional two immutable PUBLIC test fixtures from the OpenSSL 3.6.5 source release.
No selected file, passphrase input, owner certificate, alternate provider or key output.
"""
import hashlib, pathlib, subprocess, sys
root=pathlib.Path(sys.argv[1]).resolve(strict=True); probe=pathlib.Path(sys.argv[2]).resolve(strict=True)
for f,h,expected in [
    ('v3-certs-RC2.p12','256b253deda40a5b7fdc25516675879ecba95e0a60baebda65c3cf0e820d846e',(-3,2,1|1024)),
    ('v3-certs-TDES.p12','0e8abdb7bb893639631bdde642b93036a51df8f754664664948223be9600cdcb',(-4,0,0))]:
    p=root/'test'/'certs'/f
    assert not p.is_symlink() and p.stat().st_size==1568 and hashlib.sha256(p.read_bytes()).hexdigest()==h
    # The upstream test recipe publishes the one exact password for these two fixtures.
    got=tuple(map(int,subprocess.check_output([probe,'untouched',p,'published-v3-certs-test','stage'],timeout=20).split()))
    assert got==expected,(f,got,expected)
    wrong=tuple(map(int,subprocess.check_output([probe,'untouched',p,'intentionally-wrong','stage'],timeout=20).split()))
    assert wrong==(-2,0,0),(f,wrong)
    print('PASS public upstream fixture',f,got)
