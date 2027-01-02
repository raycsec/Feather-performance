# Imported RC2-40 certificate safes

The normal OpenSSL parser is still first. The additional read path is for a
MAC-authenticated, nonempty-password PFX with **one RC2-40 encrypted certificate
safe and one separately shrouded private key**. The key bag must use 3-key 3DES
or PBES2/PBKDF2 with AES-CBC; it is opened under the app's ordinary provider
policy. The original MAC must verify in that same context. Exactly one
certificate must match the key; a supplied profile must still list that leaf.
No keys, passwords or files are posted to any service. Nothing is re-exported.

Only the certificate-safe decode uses a fresh, short-lived OpenSSL library
context. Feather neither sets a thread default nor adds a provider to the
caller's context. On Apple the provider search path in the fresh context is a
non-directory; an absent built-in implementation must fail, not load a module
from disk. Configured caller properties/nondefault contexts, missing MACs,
unpaired keys, ambiguous matches, and layouts outside the narrow envelope get
no special authorization. Additional work is bounded (1 MiB PFX, 1 KiB
password, 250,000 iterations per supported KDF, at most 64 certificates).
This targets the usual historic **certificate** protection; it is not generic
RC2 support for private keys, an Apple trust check, or a new export format.

[Original Apple framework package, fixed revision](https://github.com/krzyzanowskim/OpenSSL/tree/0a6149bff4fb00921ce0ec1811f726b166638095).
The iPhoneOS arm64 Mach-O (SHA-256
`9a20680c83cb62bdb2634091820a9d6d693d665d1099b4ade54b4cdf4f4d22d0`)
has both the legacy implementation and its “legacy” entry in the predefined
providers table. That is **binary inspection**; it is not device execution.
API references: [provider contexts](https://docs.openssl.org/3.6/man3/OSSL_PROVIDER/),
[PKCS12_parse](https://docs.openssl.org/3.6/man3/PKCS12_parse/).

Run `bash Tests/LegacyCertificateSafe/run.sh` on Linux with Swift and OpenSSL
3.5+ (including the packaged test-system legacy module), or on Darwin pass the
**resolved OpenSSL.xcframework** as the single argument. On either host use
OpenSSL 3 on PATH to generate the disposable fixtures. The generator takes no
identity arguments. The Swift test calls the production validation, private
store reopen, and signing review; the C++ test calls Zsign's actual asset
reader and digest binding, then uses that loaded key to sign inert bytes and
independently verifies using the fixture's known public leaf. It also checks
that the production CMS path rejects the synthetic issuer: no claim of Apple
code-signing, app installation, device or Keychain testing.

For the controlled Linux P10 comparison use
`bash Tests/LegacyCertificateSafe/compare.sh /absolute/unused/path/result.json`.
It recreates both pinned submodules and P10 preparation from local Git objects,
not a network checkout; both builds use the same test executable source, same
system library and same unchanged fixture PFX bytes. Only the four numeric
outcomes and tool provenance are written to the report.
