#!/usr/bin/env bash
# Own fixtures only; optional pinned Apple macOS sibling selected through xcframework Info.plist.
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# == 2 || $# == 3 ]] || { echo "Usage: $0 modern|baseline33 ABSOLUTE_FRESH_REPORT [RESOLVED_OpenSSL.xcframework]" >&2; exit 2; }
mode="$1";out="$2";fw="${3:-}";[[ "$mode" == modern || "$mode" == baseline33 ]]
[[ "$out" == /* && "$out" != "$PWD/"* && ! -e "$out" ]]
[[ "$(git -C Zsign rev-parse HEAD)" == c4ba9da4283031c07efa03bce42c4b8602d22e73 ]]
! grep -q 'OSSL_PROVIDER_load(NULL, "legacy")' Zsign/src/openssl.cpp
umask 077;tmp="$(mktemp -d)";trap 'rm -rf "$tmp"' EXIT
python3 -B Tests/PKCS12Interop/fixtures.py "$tmp/inputs"
[[ -s "$tmp/inputs/pbmac1-default-explicit.p12" ]] || { echo "Fixture generator needs modern PBMAC1 support; no weaker substitute." >&2;exit 1; }
ccflags=(); link=(-lcrypto)
if [[ -n "$fw" ]];then
    [[ "$(uname -s)" == Darwin && -f "$fw/Info.plist" && -z "${P9_LIBCRYPTO_ROOT:-}" ]]
    # Never test a Homebrew library in place of the framework the app selected.
    export P9_FRAMEWORK="$(python3 -B Tests/PKCS12Interop/select_framework.py "$fw")"
    [[ -n "${P9_EXPECT_BUNDLED_VERSION:-}" ]]
    mkdir "$tmp/headers";ln -s "$P9_FRAMEWORK/Headers" "$tmp/headers/openssl"
    export P9_FRAMEWORK_INCLUDES="$tmp/headers"
    ccflags+=("-I$P9_FRAMEWORK_INCLUDES" "-F$(dirname "$P9_FRAMEWORK")")
    link=("-F$(dirname "$P9_FRAMEWORK")" -framework OpenSSL "-Wl,-rpath,$(dirname "$P9_FRAMEWORK")")
elif [[ -n "${P9_LIBCRYPTO_ROOT:-}" ]];then
    ccflags+=("-I$P9_LIBCRYPTO_ROOT/include"); link=("$P9_LIBCRYPTO_ROOT/libcrypto.a" -lpthread -ldl)
elif [[ -n "${OPENSSL_PREFIX:-}" ]];then
    ccflags+=("-I$OPENSSL_PREFIX/include"); link=("-L$OPENSSL_PREFIX/lib" -lcrypto)
fi
base=SigningReviewKit/Sources/PublicSigningMetadata
cc -std=gnu11 -I"$base/include" "${ccflags[@]}" -c "$base/metadata.c" -o "$tmp/metadata.o"
cc -std=gnu11 -I"$base/include" "${ccflags[@]}" Tests/PKCS12Interop/inspect.c "$tmp/metadata.o" "${link[@]}" -o "$tmp/p"
cc -std=gnu11 "${ccflags[@]}" Tests/PKCS12Interop/unpaired.c "${link[@]}" -o "$tmp/unpaired";"$tmp/unpaired" "$tmp/inputs"
cc -std=gnu11 "${ccflags[@]}" Tests/PKCS12Interop/unavailable.c "${link[@]}" -o "$tmp/unavailable";"$tmp/unavailable" "$tmp/inputs"
if [[ -n "${P10_OPENSSL_TEST_SOURCE:-}" ]]; then
    python3 -B Tests/PKCS12Interop/history.py "$P10_OPENSSL_TEST_SOURCE" "$tmp/p"
fi
bash Tests/PKCS12Interop/build-native.sh "$tmp/native" "$PWD/Zsign/src/openssl.cpp"
mkdir "$tmp/mod";printf 'module PublicSigningMetadata { header "%s/include/PublicSigningMetadata.h" export * }\n' "$PWD/$base" > "$tmp/mod/module.modulemap"
swflags=()
if [[ -n "$fw" ]];then
    swflags+=("-F$(dirname "$P9_FRAMEWORK")");swlink=(-framework OpenSSL -Xlinker -rpath -Xlinker "$(dirname "$P9_FRAMEWORK")")
else
    swlink=("${link[@]}")
fi
swiftc -swift-version 5 -module-cache-path "$tmp/swift" -I "$tmp/mod" "${swflags[@]}" Feather/Backend/Operations/JobAdmission.swift \
    Feather/Backend/Security/PrivateMaterialStore.swift Feather/Backend/SigningReview/*.swift Feather/Utilities/AnyCodable.swift \
    Feather/Utilities/CertificateReader/{CertificateReader,Models/CertificateModel}.swift Tests/PKCS12Interop/reopen.swift \
    "$tmp/metadata.o" "${swlink[@]}" -o "$tmp/reopen"
"$tmp/reopen" "$tmp/inputs" "$mode"
python3 -B Tests/PKCS12Interop/check.py "$tmp/inputs" "$tmp/p" "$tmp/native/test" "$mode" "$tmp/result.json"
python3 -B - "$tmp/result.json" "$out" "$tmp/p" "$fw" <<'PY'
import json,os,pathlib,platform,subprocess,sys
src,dst,probe,framework=sys.argv[1:];d=json.load(open(src));v=subprocess.check_output([probe,'version'],text=True).strip()
d.update(source=subprocess.check_output(['git','rev-parse','HEAD'],text=True).strip(),host=platform.system()+' '+platform.machine(),library=v,
         generator=subprocess.check_output(['openssl','version'],text=True).strip(),bundleFramework=bool(framework),physicalIOS=False)
if framework:
    assert v.startswith('OpenSSL '+os.environ['P9_EXPECT_BUNDLED_VERSION']+' '), 'wrong loaded Apple framework version'
    lib=pathlib.Path(os.environ['P9_FRAMEWORK'])/'OpenSSL'
    observed=pathlib.Path(subprocess.check_output([probe,'loaded-library'],text=True).strip())
    assert observed.samefile(lib), 'unexpected loaded library'
    for name in (probe,str(pathlib.Path(probe).parent/'native/test'),str(pathlib.Path(probe).parent/'reopen')):
        deps=subprocess.check_output(['otool','-L',name],text=True)
        assert 'OpenSSL.framework/' in deps and 'libcrypto.' not in deps
    d['macOSFrameworkMatchesResolvedCheckout']=True
    with lib.open('rb') as srcFile:
        import hashlib
        d['macOSFrameworkSHA256']=hashlib.file_digest(srcFile,'sha256').hexdigest()
    d['scope']='Exact resolved package macOS sibling; not a physical iOS execution. iOS simulator observations are separate.'
elif d['expectedCapability']=='baseline33': assert v.startswith('OpenSSL 3.3.3 '),v
with open(dst,'x') as f:json.dump(d,f,indent=2);f.write('\n')
PY
