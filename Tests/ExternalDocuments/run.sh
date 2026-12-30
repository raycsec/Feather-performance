#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
if [[ -z "${MINIZIP_DIR:-}" ]];then
 git clone -q --depth 1 --branch 2.1.2 https://github.com/marmelroy/Zip.git "$t/dependency"
 [[ "$(git -C "$t/dependency" rev-parse HEAD)" == 67fa55813b9e7b3b9acee9c0ae501def28746d76 ]]
 MINIZIP_DIR="$t/dependency/Zip/minizip"
fi
python3 -B - "$MINIZIP_DIR" <<'PY'
import hashlib,pathlib,sys
for line in pathlib.Path('Tests/ArchiveIO/minizip.sha256').read_text().splitlines():
    digest,name=line.split('  ',1);assert hashlib.sha256((pathlib.Path(sys.argv[1])/name).read_bytes()).hexdigest()==digest
PY
io=Feather/Utilities/ArchiveIO
pm="$PWD/SigningReviewKit/Sources/PublicSigningMetadata"
mkdir "$t/mod" "$t/input"
printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$pm" > "$t/mod/module.modulemap"
cflags=(); link=(-lcrypto)
if [[ -n "${OPENSSL_PREFIX:-}" ]];then cflags+=("-I$OPENSSL_PREFIX/include");link+=("-L$OPENSSL_PREFIX/lib");fi
cc -std=gnu11 -Wall -Wextra -Werror -O2 ${cflags[@]+"${cflags[@]}"} -I"$pm/include" -c "$pm/metadata.c" -o "$t/pm.o"
cc -std=gnu11 -Wall -Wextra -Werror -O2 -c "$io/FeatherArchiveIO.c" -o "$t/io.o"
cc -std=gnu11 -Wall -Wextra -Werror -O2 -c "$io/Identity/ArchiveIdentityNative.c" -o "$t/id.o"
for u in ioapi zip unzip;do cc -std=gnu11 -O2 -I"$MINIZIP_DIR/include" -c "$MINIZIP_DIR/$u.c" -o "$t/$u.o";done
python3 -B Tests/ExternalDocuments/fixtures.py "$t/input"
# Ephemeral, locally generated non-production identities; no network lookup or keychain.
openssl req -x509 -newkey rsa:2048 -keyout "$t/key" -out "$t/cert" -nodes -days 1 -subj /CN=Own-Test >/dev/null 2>&1
openssl x509 -in "$t/cert" -outform DER -out "$t/input/certificate"
openssl x509 -in "$t/cert" -pubkey -noout > "$t/input/pub"
openssl pkcs12 -export -inkey "$t/key" -in "$t/cert" -passout pass:disposable-test -out "$t/input/identity.ipa"
python3 -B - "$t/input" <<'PY_PROFILE'
import pathlib,plistlib,sys
d=pathlib.Path(sys.argv[1]);p=d/'profile.plist';pl=plistlib.loads(p.read_bytes())
pl.update(TeamIdentifier=['LOCALTEST'],DeveloperCertificates=[(d/'certificate').read_bytes()])
p.write_bytes(plistlib.dumps(pl))
PY_PROFILE
openssl cms -sign -binary -nodetach -in "$t/input/profile.plist" -signer "$t/cert" -inkey "$t/key" -outform DER -out "$t/input/profile"
target=(); if [[ "$(uname -s)" == Darwin ]];then target=(-target "$(uname -m)-apple-macosx13.0");fi
swiftc ${target[@]+"${target[@]}"} -swift-version 5 -parse-as-library -O -module-cache-path "$t/modules" \
 -I "$t/mod" -import-objc-header "$io/FeatherArchiveIO.h" "$io/FeatherArchiveIO.swift" "$io/FeatherMemoryBudget.swift" "$io/Identity/ArchiveImportIndex.swift" \
 Feather/Backend/SigningReview/*.swift Feather/Utilities/ExternalDocuments/ExternalDocument.swift Tests/ExternalDocuments/main.swift \
 "$t"/*.o -lz "${link[@]}" -o "$t/check"
"$t/check" "$t/input"
