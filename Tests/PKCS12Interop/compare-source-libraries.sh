#!/usr/bin/env bash
# Same ORIGINAL synthetic inputs in both runs. No supplied P12, key, or
# external document/Keychain path is accepted. No library installation.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 3 && "$(uname -s)" == Linux ]]
old="$(cd "$1" && pwd -P)";new="$(cd "$2" && pwd -P)";out="$3"
[[ "$out" == /* && "$out" != "$PWD/"* && ! -e "$out" ]]
umask 077;tmp="$(mktemp -d)";trap 'rm -rf "$tmp"' EXIT
python3 -B Tests/PKCS12Interop/fixtures.py "$tmp/inputs"
base=SigningReviewKit/Sources/PublicSigningMetadata
cc -std=gnu11 -I"$new/include" Tests/PKCS12Interop/unpaired.c "$new/libcrypto.a" -lpthread -ldl -o "$tmp/unpaired";"$tmp/unpaired" "$tmp/inputs"
cc -std=gnu11 -I"$new/include" Tests/PKCS12Interop/unavailable.c "$new/libcrypto.a" -lpthread -ldl -o "$tmp/unavailable";"$tmp/unavailable" "$tmp/inputs"
for fixtureCase in baseline33 modern; do
    src="$new";[[ "$fixtureCase" == modern ]] || src="$old"
    d="$tmp/$fixtureCase";mkdir "$d"
    cc -O1 -std=gnu11 -I"$src/include" -I"$base/include" "$base/metadata.c" Tests/PKCS12Interop/inspect.c "$src/libcrypto.a" -lpthread -ldl -o "$d/inspect"
    env -u OPENSSL_PREFIX -u P9_FRAMEWORK P9_LIBCRYPTO_ROOT="$src" bash Tests/PKCS12Interop/build-native.sh "$d/native" "$PWD/Zsign/src/openssl.cpp"
    python3 -B Tests/PKCS12Interop/check.py "$tmp/inputs" "$d/inspect" "$d/native/test" "$fixtureCase" "$d/result.json"
done
python3 -B - "$tmp" "$out" <<'PYSUM'
import hashlib,json,pathlib,subprocess,sys
p=pathlib.Path(sys.argv[1]);r={'source':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),
 'sameGeneratedInputBytesChecked':True,'syntheticOnly':True,'AppleBuild':False,'physicalPhoneOrActualDeveloperSignTested':False,'versions':{}}
manifest=json.loads((p/'inputs/manifest.json').read_text())
for n,h in manifest['inputs'].items():assert hashlib.sha256((p/'inputs'/n).read_bytes()).hexdigest()==h
for label,version in (('baseline33','3.3.3'),('modern','3.6.5')):
    abi=subprocess.check_output([str(p/label/'inspect'),'version'],text=True).strip()
    assert abi.startswith('OpenSSL '+version+' '),abi
    result=json.loads((p/label/'result.json').read_text())
    r['versions'][version]={'runtime':abi,'admittedAndNativelyBound':[v['case'] for v in result['observations'] if v['nativeLoadedAndBound']],
      'correctlyDeclinedUnsupported':[v['case'] for v in result['observations'] if v['expectedProtectionUnsupported']],
      'negativeControls':result['negativeControls'],'optionalProviderLoads':sum(v['optionalProviderLoadAttempts'] for v in result['observations'])}
with open(sys.argv[2],'x') as f:json.dump(r,f,indent=2);f.write('\n')
PYSUM
