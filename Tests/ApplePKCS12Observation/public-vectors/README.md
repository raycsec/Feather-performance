# Public OpenSSL 3.6.5 certificate-only test vectors

These are the only two historical PFX files allowed in this simulator-only observation. They are unmodified, 1,568-byte **certificate-only** regression inputs from [OpenSSL 3.6.5](https://github.com/openssl/openssl/tree/openssl-3.6.5/test/certs), not private keys, developer identities or provisioning profiles. The [upstream test recipe](https://github.com/openssl/openssl/blob/openssl-3.6.5/test/recipes/80-test_pkcs12.t) uses the published fixture password. The source and test artifacts retain [Apache License 2.0](LICENSE.txt), copyright The OpenSSL Project Authors.

| Original file | SHA-256 |
|---|---|
| [v3-certs-RC2.p12](https://github.com/openssl/openssl/blob/openssl-3.6.5/test/certs/v3-certs-RC2.p12) | `256b253deda40a5b7fdc25516675879ecba95e0a60baebda65c3cf0e820d846e` |
| [v3-certs-TDES.p12](https://github.com/openssl/openssl/blob/openssl-3.6.5/test/certs/v3-certs-TDES.p12) | `0e8abdb7bb893639631bdde642b93036a51df8f754664664948223be9600cdcb` |

The test controller rejects a missing, modified or redirected sample, copies only the exact approved bytes to its disposable simulator test host and calls Apple's documented API. It does not enable a legacy provider. These fixtures are **not** included in the Feather app. An OS error or a return without a signing identity is recorded as observed; neither proves that a historical private key was authenticated, migrated, paired or authorized to sign.
