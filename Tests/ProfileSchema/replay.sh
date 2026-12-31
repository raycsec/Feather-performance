#!/usr/bin/env bash
# Pinned prior public commit vs current checkout; no path accepting a credential.
set -euo pipefail
cd "$(dirname "$0")/../..";r="$PWD"
[[ "$(uname -s)" == Linux && $# == 2 ]]
lib="$(cd "$1" && pwd -P)"; out="$2"; [[ "$out" == /* && "$out" != "$r/"* && ! -e "$out" ]]
base=c73a2c9ae05a139b7a4a774b859a51dac8b4db28
umask 077;t="$(mktemp -d)";trap 'rm -rf "$t"' EXIT
mkdir "$t/old";files=(SigningReviewKit/Sources/PublicSigningMetadata Feather/Backend/Operations/JobAdmission.swift Feather/Backend/Security/PrivateMaterialStore.swift Feather/Backend/SigningReview Feather/Utilities/AnyCodable.swift Feather/Utilities/CertificateReader)
git archive "$base" "${files[@]}" | tar -x -C "$t/old"
python3 -B Tests/PKCS12Interop/fixtures.py "$t/inputs"
for label in old candidate; do
    root="$r"; [[ "$label" != old ]] || root="$t/old"
    d="$t/build-$label";mkdir -p "$d/module";src="$root/SigningReviewKit/Sources/PublicSigningMetadata"
    printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$src" >"$d/module/module.modulemap"
    cc -O1 -std=gnu11 -I"$lib/include" -I"$src/include" -c "$src/metadata.c" -o "$d/meta.o"
    swiftc -swift-version 5 -module-cache-path "$d/cache" -I "$d/module" "$root"/Feather/Backend/{Operations/JobAdmission.swift,Security/PrivateMaterialStore.swift} "$root"/Feather/Backend/SigningReview/*.swift "$root"/Feather/Utilities/{AnyCodable.swift,CertificateReader/CertificateReader.swift,CertificateReader/Models/CertificateModel.swift} Tests/ProfileSchema/main.swift "$d/meta.o" "$lib/libcrypto.a" -ldl -lpthread -o "$d/test"
    "$d/test" "$t/inputs" "$t/$label-result" >"$d/out"
done
python3 - "$t" "$out" "$base" <<'PY'
import json,sys,pathlib,subprocess
t=pathlib.Path(sys.argv[1]);cases={}
for label in ('old','candidate'):
    cases[label]=dict(i.split() for i in (t/f'build-{label}/out').read_text().splitlines())
names=['schema-full','schema-thin','schema-native','schema-native-binary','schema-no-platform']
assert set(cases['old'])==set(cases['candidate'])==set(names)
assert cases['old']=={n:'accepted' if n=='schema-full' else 'refused' for n in names}, cases
assert all(v=='accepted' for v in cases['candidate'].values()),cases
record={'baseline':sys.argv[3],'candidate':subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),
        'kind':'one original synthetic input generation and exact private staging/review/registration-model admission',
        'host':'Linux','appleIdentityOrDevice':False,'databaseRowCreated':False,'sourcePairAndLeafMembershipChecked':True,'cases':cases}
with open(sys.argv[2],'x') as f:json.dump(record,f,indent=2);f.write('\n')
print('PASS public P9 already accepts full anonymous schema; actual phone failure not localized by these inputs. Four independent compatibility differences confirmed.')
PY
