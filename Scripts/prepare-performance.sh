#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
sub="$root/IDeviceKitten"
patch="$root/Patches/IDeviceKitten-bounded-transfer.patch"
expected=837cf1e14d4875771dd5ee1b754a4c86215c5db3
[ "$(git -C "$sub" rev-parse HEAD)" = "$expected" ] || { echo "Initialize the pinned IDeviceKitten submodule first." >&2; exit 1; }
path=Sources/IDeviceSwift/InstallationProxy/InstallationProxy.swift
if git -C "$sub" apply --reverse --check "$patch" 2>/dev/null; then
    # Ensure the full resulting file matches our pinned postimage, not just loose hunks.
    :
else
    git -C "$sub" diff --quiet -- "$path" || { echo "Refusing to overwrite local dependency edits." >&2; exit 1; }
    git -C "$sub" apply --check "$patch"
    git -C "$sub" apply "$patch"
fi
test "$(git -C "$sub" hash-object "$path")" = 58ea3ce8d068ebba0131d394876384af16b3e372 || { echo "Unexpected staged-transfer implementation" >&2; exit 1; }

path=Sources/IDeviceSwift/Heartbeat/Heartbeat.swift
patch="$root/Patches/IDeviceKitten-private-pairing.patch"
# A verified earlier, tool-produced path resolver can be upgraded, but never arbitrary local edits.
if [ "$(git -C "$sub" hash-object "$path")" = "63ffe9da845d76e0e556728d37ebb63fd8345f93" ] && git -C "$sub" diff --cached --quiet -- "$path"; then
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    mkdir -p "$tmp/$(dirname "$path")"
    git -C "$sub" show "HEAD:$path" > "$tmp/$path"
    (cd "$tmp" && git apply --no-index "$patch")
    test "$(git -C "$sub" hash-object "$tmp/$path")" = "61527f2688a9195f4f96c3cbfdbe1c4ee89c3841"
    cp "$tmp/$path" "$sub/$path"
fi
if ! git -C "$sub" apply --reverse --check "$patch" 2>/dev/null; then
    git -C "$sub" diff --quiet -- "$path" || { echo "Refusing to overwrite local pairing edits." >&2; exit 1; }
    git -C "$sub" apply --check "$patch"
    git -C "$sub" apply "$patch"
fi
test "$(git -C "$sub" hash-object "$path")" = 61527f2688a9195f4f96c3cbfdbe1c4ee89c3841 || { echo "Unexpected pairing resolver" >&2; exit 1; }

# Fixed normal-signing resource I/O adapter (not a submodule branch update).
sub="$root/Zsign"
patch="$root/Patches/Zsign-resource-stream.patch"
expected=c4ba9da4283031c07efa03bce42c4b8602d22e73
[ "$(git -C "$sub" rev-parse HEAD)" = "$expected" ] || { echo "Initialize the pinned Zsign submodule first." >&2; exit 1; }
images='4ca04cdfefd34a6f498434e19ce9bde50bbba3e0 src/bundle.cpp
9185972489c6ba158b73b3f22cd229a50bfe9302 src/bundle.h
1191270bf8e00bcf112f6babc821759df16ba229 src/common/fs.cpp
d1dab14a67b810aa682ae3a23838cb90e2a9a0c4 src/common/fs.h
bb9b9459fa27adada9e61d3760e8615493d7bcbe src/common/sha.cpp
3b60a0fbf99e7e879b6538dd57da05f5c220cf84 src/common/sha.h
8ce9772aa1f02d648750a9302483b20ddb044fcd swift/zsign.hpp
8d830693f91d593b380037a4fc55e39d3891056d swift/zsign.mm'
check_images() {
    local mode="$1" post path want actual
    while read -r post path; do
        want="$post"
        if [ "$mode" = previous ] && [ "$path" = src/bundle.cpp ]; then want="ba3af9f3a21ddb5b456b49bc81fdc8f62e522ea5"; fi
        if [ "$mode" = before ]; then want="$(git -C "$sub" rev-parse "$expected:$path")" || return 1; fi
        actual="$(git -C "$sub" hash-object "$path")" || return 1
        [ "$actual" = "$want" ] || return 1
        git -C "$sub" diff --cached --quiet "$expected" -- "$path" || return 1
    done <<< "$images"
}
# The second adapter binds the public selection against the already loaded asset.
reviewpatch="$root/Patches/Zsign-reviewed-identity.patch"
reviewed='27cb6308e1c541e4e5d93b59596636afd0acc6cf src/openssl.cpp
8b71ba8453bfb1a25c87d7bcd60bf758e7a5dc15 src/openssl.h
833256c4255be71085cbdf0cda233531a2cb8c50 swift/zsign.hpp
6ae1375b5beac918bca9e171fedf30e3923c2338 swift/zsign.mm'
diagnostic_post() {
    case "$1" in
        src/bundle.cpp) echo d00db5460c2fabf43716fc4fdba5fbe27f4a3dcb ;;
        src/bundle.h) echo 3eaf3d2c8936423e30a1f6b3dd5f5d0e1da741a8 ;;
        swift/zsign.hpp) echo 2673c36c93e7716dea2e4d4a962cad089502a188 ;;
        swift/zsign.mm) echo 38361e51efceda359abcc2e125bb5878891f8fc5 ;;
        *) echo "$2" ;;
    esac
}
packaging_post() {
    case "$1" in
        src/bundle.cpp) echo 96313a06790c25b7dabde711e6731970b0b83ef5 ;;
        src/bundle.h) echo efef39929e5b3025657abdb5ac373f80b5a829ed ;;
        src/openssl.cpp) echo a288116074db19e8416ddf4e030cebff8ae0b798 ;;
        src/openssl.h) echo 9f9d07d4a513ba06a219f6a2876ab4c1ecbd210f ;;
        swift/zsign.mm) echo 52e630fb6f41552e46e63e1c3eef01d84e459817 ;;
        *) diagnostic_post "$1" "$2";;
    esac
}
# A scope on the same thread, not a global log setting. Unknown third-party
# edits must not be overwritten or accepted as a verified preparation.
private_post() {
    case "$1" in
        src/openssl.cpp) echo 5247a6ff8fa3fda84a8fb2c61546ffc371274d89 ;;
        swift/zsign.mm) echo 9da754736a514ca194117aa26aa5d7f4697d8593 ;;
        *) packaging_post "$1" "$2" ;;
    esac
}
private_extra() {
    local mode="$1" post path want
    while read -r post path; do
        want="$post"
        if [[ "$mode" == before ]]; then want="$(git -C "$sub" rev-parse "$expected:$path")" || return 1; fi
        [[ "$(git -C "$sub" hash-object "$path")" == "$want" ]] && git -C "$sub" diff --cached --quiet "$expected" -- "$path" || return 1
    done <<'PRIVATE_FILES'
8e2e38a3f82392dbedc4ea7ab7204062e695ec3a src/common/log.cpp
694ff37ed5230223847301ff3400410193219916 src/common/log.h
6f33ce04304d7aff844ebc50f9b9e771aace9f79 src/signing.cpp
PRIVATE_FILES
}
provider_policy_post() {
    if [[ "$1" == src/openssl.cpp ]]; then echo a009193eba96053c4b306d220216f85ee37f93a3; else private_post "$1" "$2"; fi
}
exact_policy_post() {
    if [[ "$1" == src/openssl.cpp ]];then echo be3888b674e762592992a805346691a3aefb8362;else provider_policy_post "$1" "$2";fi
}
certificate_safe_post() {
    case "$1" in
        src/openssl.cpp) echo 811029ad493c51f9f5352e799145d3e428c7b21e ;;
        swift/zsign.mm) echo 1096eda535abb5b5a7b3542006c403648d107a84 ;;
        *) exact_policy_post "$1" "$2" ;;
    esac
}
apply_certificate_safe() {
    git -C "$sub" apply --check "$root/Patches/Zsign-p12-certificate-safe.patch"
    git -C "$sub" apply "$root/Patches/Zsign-p12-certificate-safe.patch"
    complete_review certificate_safe && private_extra final && provider_util certificate_safe || {
        echo "Unexpected scoped certificate-safe adapter." >&2; return 1;
    }
}
apply_exact_pfx() {
    git -C "$sub" apply --check "$root/Patches/Zsign-p12-complete-input.patch"
    git -C "$sub" apply "$root/Patches/Zsign-p12-complete-input.patch"
    complete_review exact_pfx && private_extra final && provider_util exact || {
        echo "Unexpected complete PKCS#12 input adapter." >&2;return 1;
    }
    apply_certificate_safe
}
provider_util() {
    local h=082b6a4a7379caa41a758952fe3c3bda5dde98cc
    if [[ "$1" == certificate_safe ]];then h=b54ea131cec0f554bac2d25b2ad4b48eeb9d2de1;fi
    if [[ "$1" == exact ]];then h=f9b0e64fe9b5466b69b492e27ddafa032ecd7b93;fi
    if [[ "$1" == before ]];then h="$(git -C "$sub" rev-parse "$expected:swift/utils.mm")" || return 1; fi
    [[ "$(git -C "$sub" hash-object swift/utils.mm)" == "$h" ]] &&
        git -C "$sub" diff --cached --quiet "$expected" -- swift/utils.mm
}
apply_provider_policy() {
    git -C "$sub" apply --check "$root/Patches/Zsign-p12-provider-policy.patch"
    git -C "$sub" apply "$root/Patches/Zsign-p12-provider-policy.patch"
    complete_review policy && private_extra final && provider_util final || {
        echo "Unexpected PKCS#12 policy adapter." >&2;return 1;
    }
}
complete_review() {
    local hash path expected_hash
    while read -r hash path; do
        expected_hash="$hash"
        case "${1:-}" in
            diagnostic) expected_hash="$(diagnostic_post "$path" "$hash")" ;;
            certificate_safe) expected_hash="$(certificate_safe_post "$path" "$hash")" ;;
            exact_pfx) expected_hash="$(exact_policy_post "$path" "$hash")" ;;
            policy) expected_hash="$(provider_policy_post "$path" "$hash")" ;;
            private) expected_hash="$(private_post "$path" "$hash")" ;;
            packaging) expected_hash="$(packaging_post "$path" "$hash")" ;;
        esac
        case "$path" in swift/zsign.hpp|swift/zsign.mm) continue ;; esac
        [ "$(git -C "$sub" hash-object "$path")" = "$expected_hash" ] && git -C "$sub" diff --cached --quiet "$expected" -- "$path" || return 1
    done <<< "$images"
    while read -r hash path; do
        expected_hash="$hash"
        case "${1:-}" in
            diagnostic) expected_hash="$(diagnostic_post "$path" "$hash")" ;;
            certificate_safe) expected_hash="$(certificate_safe_post "$path" "$hash")" ;;
            exact_pfx) expected_hash="$(exact_policy_post "$path" "$hash")" ;;
            policy) expected_hash="$(provider_policy_post "$path" "$hash")" ;;
            private) expected_hash="$(private_post "$path" "$hash")" ;;
            packaging) expected_hash="$(packaging_post "$path" "$hash")" ;;
        esac
        [ "$(git -C "$sub" hash-object "$path")" = "$expected_hash" ] && git -C "$sub" diff --cached --quiet "$expected" -- "$path" || return 1
    done <<< "$reviewed"
}
if complete_review certificate_safe && private_extra final && provider_util certificate_safe;then exit 0;fi
if complete_review exact_pfx && private_extra final && provider_util exact;then apply_certificate_safe; exit 0;fi
if complete_review policy && private_extra final && provider_util final; then apply_exact_pfx;exit 0; fi
provider_util before || { echo "Unexpected credential utility edits; refusing to overwrite." >&2; exit 1; }
if complete_review private && private_extra final; then apply_provider_policy; apply_exact_pfx; exit 0; fi
private_extra before || { echo "Unexpected changes to the signer's logging files; preserving local edits." >&2; exit 1; }
if ! complete_review packaging; then
if ! complete_review diagnostic; then
if ! complete_review; then
    # Do not touch unstaged or staged changes to the two previously unpatched files.
    git -C "$sub" diff --quiet "$expected" -- src/openssl.cpp src/openssl.h &&
    git -C "$sub" diff --cached --quiet "$expected" -- src/openssl.cpp src/openssl.h || { echo "Unexpected signing-asset edits" >&2; exit 1; }
    # Upgrade only a fully verified v1 postimage (same working tree AND untouched index).
    if check_images previous; then
        sign_tmp=$(mktemp -d)
        # Preserve any earlier, independent dependency cleanup trap.
        (
            trap 'rm -rf "$sign_tmp"' EXIT
            git -C "$sub" archive "$expected" src swift | tar -x -C "$sign_tmp"
            (cd "$sign_tmp" && git apply --no-index "$patch")
            test "$(git -C "$sub" hash-object "$sign_tmp/src/bundle.cpp")" = "4ca04cdfefd34a6f498434e19ce9bde50bbba3e0"
            cp "$sign_tmp/src/bundle.cpp" "$sub/src/bundle.cpp"
        )
    fi
    if ! check_images after; then
        check_images before || { echo "Unexpected Zsign source; refusing mixed/local edits." >&2; exit 1; }
        git -C "$sub" apply --check "$patch"
        git -C "$sub" apply "$patch"
        check_images after || { echo "Unexpected Zsign resource adapter." >&2; exit 1; }
    fi

    git -C "$sub" apply --check "$reviewpatch"
    git -C "$sub" apply "$reviewpatch"
    complete_review || { echo "Unexpected identity review adapter." >&2; exit 1; }
fi
    diagpatch="$root/Patches/Zsign-reviewed-diagnostics.patch"
    git -C "$sub" apply --check "$diagpatch"
    git -C "$sub" apply "$diagpatch"
    complete_review diagnostic || { echo "Unexpected signing diagnostic adapter." >&2; exit 1; }
fi
packagepatch="$root/Patches/Zsign-reviewed-packaging.patch"
git -C "$sub" apply --check "$packagepatch"
git -C "$sub" apply "$packagepatch"
complete_review packaging || { echo "Unexpected reviewed profile packaging adapter." >&2; exit 1; }
fi
privacy_patch="$root/Patches/Zsign-reviewed-log-privacy.patch"
git -C "$sub" apply --check "$privacy_patch"
git -C "$sub" apply "$privacy_patch"
complete_review private && private_extra final || { echo "Unexpected reviewed diagnostic privacy implementation." >&2; exit 1; }
apply_provider_policy
apply_exact_pfx
