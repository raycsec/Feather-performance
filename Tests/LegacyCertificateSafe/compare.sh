#!/usr/bin/env bash
# Linux source comparison, same library and same generated original bytes on both sides.
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
cd "$root"
[[ $# == 1 && "$(uname -s)" == Linux && "$1" == /* && ! -e "$1" && "$1" != "$root/"* ]]
result="$1";baseline=b9ee57a767069e7d38091b296b7be0dc3cb230b3
umask 077; tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/p10" "$tmp/input"
git archive "$baseline" Patches Scripts/prepare-performance.sh SigningReviewKit | tar -x -C "$tmp/p10"
for sub in Zsign IDeviceKitten; do
    git clone --quiet --no-checkout "$root/$sub" "$tmp/p10/$sub"
    git -C "$tmp/p10/$sub" checkout --quiet --detach "$(git rev-parse "$baseline:$sub")"
done
bash "$tmp/p10/Scripts/prepare-performance.sh"
[[ "$(git -C "$tmp/p10/Zsign" hash-object src/openssl.cpp)" == be3888b674e762592992a805346691a3aefb8362 ]]
cd "$tmp/input"; python3 -B "$root/Tests/LegacyCertificateSafe/fixtures.py"
sha256sum old.p12 aes-key.p12 > "$tmp/input-hashes"
for side in p10 candidate;do
    code="$root"; [[ "$side" != p10 ]] || code="$tmp/p10"
    src="$code/Zsign/src"; base="$code/SigningReviewKit/Sources/PublicSigningMetadata"
    cc -std=gnu11 -I"$base/include" -c "$base/metadata.c" -o "$tmp/$side.o"
    "${CXX:-c++}" -O1 -std=c++17 -I"$src" -I"$src/common" -I"$base/include" "$root/Tests/LegacyCertificateSafe/compare.cpp" \
        "$tmp/$side.o" "$src/openssl.cpp" "$src"/common/{json,base64,fs,log,util}.cpp -lcrypto -o "$tmp/$side-probe"
    "$tmp/$side-probe" > "$tmp/$side.txt"
    sha256sum --status -c "$tmp/input-hashes"
done
python3 -B - "$tmp" "$result" "$baseline" "$root" <<'PY'
import json,pathlib,subprocess,sys
tmp,path,baseline,root=sys.argv[1:]
expected={'p10':[[-3,0,0,0],[-2,0,0,0]], 'candidate':[[1,1,1,1],[-2,0,0,0]]}
out={'scope':'Linux same-input synthetic interoperability; not Apple runtime, trust or install',
     'p10Commit':baseline,'nativeBaselinePreparedSourceBlob':'be3888b674e762592992a805346691a3aefb8362',
     'generatorAndSystemLibrary':subprocess.check_output(['openssl','version'],text=True).strip(),
     'inputPFXBytesUnmodified':True,'columns':['inspectionStatus','exactFixtureLeaf','nativeLoaded','nativeBinding'],
     'observations':{}}
out['candidateBlobs']={p:subprocess.check_output(['git','-C',root,'hash-object',p],text=True).strip() for p in
    ('SigningReviewKit/Sources/PublicSigningMetadata/metadata.c','SigningReviewKit/Sources/PublicSigningMetadata/PKCS12CertificateSafe.h','Zsign/src/openssl.cpp')}
for side,e in expected.items():
    rows=[list(map(int,r.split())) for r in (pathlib.Path(tmp)/(side+'.txt')).read_text().splitlines()]
    assert rows==e*2,(side,rows)
    out['observations'][side]={k:{'correct':rows[i*2],'wrong':rows[i*2+1]} for i,k in enumerate(('RC2-40 cert + 3DES key','RC2-40 cert + AES key'))}
with open(path,'x') as f: json.dump(out,f,indent=2);f.write('\n')
print('PASS: same original bytes, same host library. P10 refused both valid legacy certificate safes; candidate identified and natively loaded/bound both. Wrong passwords refused by both.')
PY
