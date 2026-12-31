# Separate an identity-export issue from a wrong password

The released 2.11.0 message “a protection algorithm is unavailable under the current security settings” is **not a diagnosis of a particular algorithm or of a wrong password**. It does not establish that a file is damaged, that its source uses a particular legacy format, or that the user needs to unlock their device. Do not repeatedly re-enter a password, delete existing identities, replace a profile, or submit a private key/password to a support service because of this message.

If the identity already exists in its original trusted signing tool and is exportable, preserve the original file. Use the original tool or identity provider to export **the same certificate, private key and available chain** as a **new, password-protected** PKCS#12 file using current protection. Choose strong protection where the exporter offers it. Keep integrity authentication enabled. [Apple's guide to exporting Keychain items](https://support.apple.com/guide/keychain-access/import-and-export-keychain-items-kyca35961/mac) describes the GUI; it does not promise that every macOS version exports the same encryption format. A missing or non-exportable private key cannot be recovered from a certificate. Certification authorities generally do not hold the applicant's private key. Never print the key, produce an unencrypted PEM, silently switch providers or bypass a verification failure. Do not overwrite the original. For sensitive material use an approved local workflow, not an upload.

A protected re-export can use the same password, but is a new file with fresh salts. A distinct password at export is also possible; it is neither a credential reset for the original nor required for compatibility. Verify the new file authenticates and contains a paired private key, byte-identical public leaf/chain and the expected public key before relying on it. The existing valid provisioning profile may still be used **only** if it actually permits that certificate, application target and capabilities. Re-encoding cannot renew a certificate, make a system trust it, authorize an unlisted device, or expand a profile.

**中文：**这条提示只说明读取器遇到了当前不支持的保护方式，并没有判定密码错，也没有判定是哪一种算法。请保留原件，不必删除已导入的身份或描述文件。如果最初管理这份身份的可信工具仍能正常打开并允许导出，可在本地把相同证书、私钥和已有证书链另存为一份有密码的新 P12；保留完整性校验，并选择现代保护设置。不要输出明文私钥，也不要跳过原件认证。新 P12 经校验且公钥与证书一致后再选用。没有私钥、私钥不允许导出、证书过期或配置不匹配的问题不能靠重新封装解决；无法安全验证时不要转换。实际 app 导入、签名和系统安装须分别验证。

## What the synthetic test proves

This is intentionally **not a user-file converter**. It accepts no identity filename or password. It creates its own temporary identity and chain in memory and obtains two standard-library protected PKCS#12 encodings with PBES2/AES-256-CBC, PBKDF2-HMAC-SHA256 (200,000 rounds in the test), and a SHA-256 MAC. The compiled P9 reader parses both original byte strings, verifies integrity with its single built-in test password, and checks the certificate/private-key pair. The test also compares the leaf/chain DER and key's encoded public half, checks changed ciphertext/incorrect password rejection, and asserts the source did not change. No plaintext key or identity file is written; encrypted test bytes are passed by anonymous pipe. It doesn't emulate the real iOS Keychain, grant app entitlements, establish an arbitrary source can be imported or identify a real user's format. See [recorded result](linux-365.json) and the separately run [P9 Mac framework test](../../Docs/build-evidence/p9-c73a2c9/P9-P12-mac.json).

To repeat on Linux with the unmodified P9 source, the already authenticated OpenSSL 3.6.5 source/build from the ordinary focused test, Python cryptography and a C compiler:

```sh
tmp=$(mktemp -d)
src=SigningReviewKit/Sources/PublicSigningMetadata
# OPENSSL_BUILD is a locally verified 3.6.5 build, not an identity or credential.
cc -std=gnu11 -I"$src/include" -I"$OPENSSL_BUILD/include" "$src/metadata.c" \
  Tests/PKCS12Interop/inspect.c "$OPENSSL_BUILD/libcrypto.a" -lpthread -ldl \
  -o "$tmp/feather-synthetic-pfx-reader"
python3 -B Tests/IdentityReexport/synthetic_only.py "$tmp/feather-synthetic-pfx-reader"
```

Implementation references: [OpenSSL PKCS#12 utility](https://docs.openssl.org/3.6/man1/openssl-pkcs12/), [cryptography PKCS#12 serialization](https://cryptography.io/en/latest/hazmat/primitives/asymmetric/serialization/#pkcs12).


### Cancel and Save on the native certificate sheet

The first 2.12.0 attempt stopped in the portable URL policy; the [next run's generic iPhoneOS build](https://github.com/raycsec/Feather-performance/actions/runs/53033131077/job/164215758828) caught a different problem: applying a SwiftUI View modifier to toolbar content. The checked-in [NimbleViews control](../../NimbleKit/Sources/NimbleViews/Views/NBToolbarButton.swift) has a custom-action initializer with `isDisabled:`; its role-only initializer cannot take that flag. The sheet now supplies the same localized Cancel label, SF Symbol and cancellation placement through the real custom initializer. Admission is enforced again in the action, not just by appearance. A save in progress rejects both another Save and Cancel; one legitimate Cancel closes that presentation. Replacing the selected identity still resets the password, and a save error stays on the same sheet.

CI runs the real presentation state machine plus the wiring regression before the generic iPhoneOS compilation. These checks do not substitute for type-checking the app against SwiftUI/NimbleViews in Xcode, and neither proves what runs on a physical device. [Recorded checks](../../Docs/build-evidence/p10/certificate-toolbar-compatibility.json).
