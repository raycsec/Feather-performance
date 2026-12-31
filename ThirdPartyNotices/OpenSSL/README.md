# OpenSSL

Feather links the existing [OpenSSL Apple framework distributed by Marcin Krzyżanowski](https://github.com/krzyzanowskim/OpenSSL/tree/0a6149bff4fb00921ce0ec1811f726b166638095), package 3.6.5000. It contains [OpenSSL 3.6.5](https://github.com/openssl/openssl/tree/openssl-3.6.5), copyright The OpenSSL Project Authors. These components are not authored by this fork. The vendor's original [Apache License 2.0 notice](../../Feather/Resources/OpenSSL-Third-Party-License.txt) is included as an offline resource in the app. The application retains its own original license and notices.

The simulator-only certificate fixtures are unmodified from the same public OpenSSL 3.6.5 test distribution. See their [provenance, SHA-256 and Apache-2.0 license](../../Tests/ApplePKCS12Observation/public-vectors/README.md). They are not part of the shipping application, contain no private signing identity and provide no device authorization.
