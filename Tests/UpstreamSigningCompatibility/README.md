# 签名兼容性差分 / Signing compatibility differential

比较对象是实际 Git 对象：原版 [Feather `dcd33d8`](https://github.com/claration/Feather/tree/dcd33d8483120d6c59cf20add4993e9920c39226)，与本次测试的分支生产代码。两者均锁定 [Zsign `c4ba9da`](https://github.com/khcrysalis/Zsign-Package/tree/c4ba9da4283031c07efa03bce42c4b8602d22e73)；后者额外应用本仓已记录的补丁。**不是把 P4、P5 或之前的 fork 当成原版，也没有证明所有合法 App 都已能重签。**

## 同一输入得到了什么结果？

[原始 12 组记录](linux-p7.json)给出每个自造输入树、元数据、新旧原生清点实现和实际二进制的 SHA-256。用同一份、不修改的 App 分别调用两版实际 `GetSignFolderInfo` 和 `GetObjectsToSign`；之后调用新分支真实 `ReviewTargets.review` 与 `ReviewedConcreteTarget`。所有读取前后检查文件树不变。不运行这些二进制，不持有开发者密钥。下表“覆盖”仅指说明性公开资料，不是已签发/可信的 Apple 描述文件。

| 自有夹具与范围 | 两版原生文件及目标发现 | 新版签前 / 原生声明限制 |
|---|---|---|
| 显式单一主 App；XML / 二进制 Info.plist；中文可执行文件名；主程序带普通 framework（四例） | 两边均找到相同 Mach-O，含独立编译的 framework 动态库 | 可进入准备；原生能识别对应的具体最小主目标。框架不是第二个需单独配置的 App。 |
| 同一主包，仅改变元数据：开发 `get-task-allow=true`、受限通配符、额外 APNs 授权（各一例） | 和显式单目标的输入树逐字节相同，发现结果不变 | ID 可覆盖，签前可准备，但当前原生声明路径拒绝，不会自动启用授权表中的能力。**这是尚未达到的合法兼容范围。** |
| 同一主 App + Widget：只授权主包、覆盖两者的通配、只授权插件（三例） | 两边均发现两目标与两可执行文件；不删除扩展 | 精确 ID 不覆盖的目标明确不匹配；通配可以覆盖两者，但不能据此推断当前引擎能正确生成两个目标各自的声明。 |
| 不相关命名空间；必需主可执行文件实际缺失（各一例） | 目标描述/枚举方法仍然返回有效元数据；后一例的二进制列表实际上为空 | 实际确认均被拒。不能把“原版成功枚举”当成有效签名或合法安装。 |

新版本拒绝没有选中身份的全部 12 例。普通显式单目标封装/错误链已有[独立门](../ReviewedProfilePackaging/README.zh-CN.md)；旧权益不可安全确认则保留原签或用原项目核实，见[签前确认](../SigningAppleConsent/README.zh-CN.md)。合法 **未签名** 输入无需补造一种“原签名”才能准备。声明、资料授权、身份、系统信任、设备资格和安装结果各是不同证据。对于签名范围确实合用、但现有后端无法产生真实目标具体权益的情形，应用作者可在 Xcode 的正式工程中逐目标选择所需合法能力和对应资料；这不是“手机端已经可以签”的结论。见 Apple [TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles) 及 [TN3161](https://developer.apple.com/documentation/technotes/tn3161-inside-code-signing-certificates)。

## 完整正例的验收方式 / Full lawful-signing acceptance

The free fixture comparison is **not** a run of either full iOS signer with a real developer identity, nor proof of trust, on-device installation, launch, or universal compatibility. A truthful end-to-end positive requires all of the following, on the holder's private test setup. Do not send credentials, profiles or private packages to contributors.

1. Use your own app and an eligible device. Record the exact source-input SHA-256, original Feather/fork commit, options and device/OS. Give each build a separate copy of identical input; do not normalize, delete or edit nested targets. Disable unrelated content changes for a default-path comparison.
2. Assign the same actual, valid authorized identity and profile(s) to corresponding targets in both runs. Record each application's **real returned result** and whether an output exists. Do not reinterpret a legacy success toast as installation: upstream `ZsignHandler.sign` does not use the Swift return value; upstream `SigningHandler.modify` moves/records output before checking the callback error. Conversely, an upstream failure is not proof that a standard Apple-signed app is invalid.
3. For each emitted output independently, verify the complete bundle and every nested code object using Apple's standard tools; compare per-target IDs, concrete signed entitlements, profiles, signing leaf, binary architectures/defined sections and non-signing resources to the intended values. Unsupported formats or unverifiable original claims are **unknown**, never assumed absent. Compare with Xcode's normal source-project export where appropriate.
4. Test the exact output SHA through the ordinary authorized device install and launch path on the same device under matching conditions. Report each result separately: absent artifact, integrity failure, profile/registration/update conflict, inability to install, inability to launch, or actual success. No remote forced install, security override or identity is offered here.

**Not proven:** genuine on-device stock/fork signing parity for a real Apple-issued identity; true multi-target/Wildcard entitlement production; preservation of opaque original claims; real install/launch. These are not counted as passes. A one-size-fits-all guarantee would be misleading.

## Reproduce the read-only differential

After checking out and preparing this fork's locked submodules normally, run from the repository root with a local Git repository containing the exact public upstream revision and a fresh output path **outside** the checkout:

```sh
bash Tests/UpstreamSigningCompatibility/run.sh /path/to/upstream-Feather /tmp/feather-compat-new.json
```

The script performs no network access. It reconstructs the pristine dependency source from the pinned local Git object, compiles both real readers independently, and compares synthetic trees without an installed app, private key, real profile, or signing attempt. Needs Python ≥3.11, C/C++, Swift, and OpenSSL. On Linux the inert arm64 executable/dylib are built using clang and ld64.lld, without Apple's iPhoneOS SDK; macOS uses Xcode's iPhoneOS SDK and libSystem. A Linux pass does not stand in for an Apple run. Current sample conditions and toolchain are saved in the JSON; not a throughput test.

### 可选：持有人本机已签输出只读比较 / Optional comparison of already-signed outputs

For a lawful end-to-end run you already performed on your own device, the following **optional macOS-only** witness can inspect the unmodified source folder and two already-signed outputs. It **does not** have a signer, install anything, read passwords/private keys, alter any input bundle or transmit the report. Real authorized outputs are not supplied by this test project.

```sh
python3 -B Tests/UpstreamSigningCompatibility/compare_authorized_outputs.py \
  --source /private/work/input/Sample.app \
  --upstream-output /private/work/stock/Sample.app \
  --fork-output /private/work/fork/Sample.app \
  --output /private/work/new-comparison.json
```

Use immutable, non-nested local copies under your control; links and special files are unsupported. The witness records **unpacked tree** digests (not IPA archive SHA-256), target inventory, code architectures and defined Mach-O section contents, normalized target plists, other non-signing resource contents/modes, the equality of embedded profile bytes per target, and whether both outputs' public leaf and readable signed declarations match per Mach-O image and architecture. It uses Apple's `codesign` to verify integrity and extracts only the existing **public** certificate into a temporary directory, never your keychain identity. Build provenance, privileged rights/authority, all non-section load-command semantics, online revocation, previous signed rights preservation, installation and launch are **not certified**. Signed inputs with opaque old claims still require independent preservation review. If output flags differ it is a diagnostic, not proof that either version installed or that the other failed. Do not compare a different release, team, capabilities or changing directory as if the inputs were identical.

私有实测条件和生产身份不具备时，应保留“未验证”，不提交任何证书、描述文件、私钥或用户应用。此工具只有一份最小化报告需要写入；公开提交的只是原创夹具的 6 项通用 I/O/结果判定测试。真正的 `codesign` + 已授权 iOS 输出完整比较尚未在此执行。正常比对 `0`、观察到差异 `1`、条件不可判定 `2`。如果末两者发生，保留原始包、按 App 和扩展核对，不据此关闭安全检查。

## P10 当前的真实本地差分（不是 Apple 开发者签名或真机）

在本地 Linux（原版 Git `dcd33d8` 与 P10 `649bbf54` 同一生产源码，后续 `999d516` 只修改独立平台探针）重新执行三组检查。所有输入都是新建的自有惰性控制，不执行二进制、不读取用户数据、不安装、不伪造 Apple 证书。

* [原版/P10 真正的依赖原生清点 12 项](evidence/p10-linux-original-inventory.json)复跑，与既有范围说明一致。新版本没选身份时全部拒绝确认。
* [实际依赖底层 ad hoc SignFolder](evidence/p10-linux-native-adhoc.json)：同一编译的惰性 arm64 控制、同字节输入分别进入原版及当前真实依赖，二者实际返回 true。独立解析签名结构、拒绝 CMS、重算 SHA-1/SHA-256 两个 CodeDirectory 的每个 code page 和 Info.plist/CodeResources 关联槽，均匹配；实际定义的 Mach-O sections 与测试文本原字节不变。两版实际缺主可执行文件均失败；当前 reviewed 路径无合法身份时失败。**ad hoc 是没有开发者身份的底层代码完整性对照，不是 Feather 的正常签名入口；不会改变、放松或代替其授权审核。** 不证明真实开发者 CMS、设备认可、最终文件安装或含扩展的签名。
* [原版描述文件元数据读取与 P10 真材料库差分](evidence/p10-linux-stock-profile.json)：将原版 3 个 Swift 原文件（CertificateReader、CertificateModel、AnyCodable）直接从确切 Git 对象编译，Linux 上只补 UIKit 的 Foundation import 和 OSLog 日志空壳，**不改原逻辑**。同一新造 CMS/PFX 原字节送两边，P10 调用生产私有存储、实际准入和通过 UUID 重开；成功项核原 PFX 与 CMS 未变，再核签前可用性。原版 metadata decoder 对完整资料可读，但薄元数据、带原生 Date/Data 的扩展字段 XML/Binary 不可读；对错证书成员、无效 DER、空 Team、错前缀、缺尾字节却仍能读出元数据。P10 四项正常资料重开和可准备、无 Platform 单独保存但不能确认（不补猜平台）、11 项无效资料拒绝。原版这里只核元数据，不等价 iOS 原版最终证书 UI 导入行为。自造签发者没有 Apple developer 权限。
* P10 保持 6 组现代身份 DER/BER/PBMAC1、5 组合法资料及 13 项独立拒绝的生产私库重开门，见 [PKCS12Interop](../PKCS12Interop/README.md)。没有旧 RC2 私钥迁移正例，也没有用户真实材料。

复跑只接受本地含原版指定 Git 对象的源码目录与新的报告文件，不接受用户 App、证书或口令：

```sh
bash Tests/UpstreamSigningCompatibility/sign_fixture.sh /local/upstream-feather /tmp/feather-p10-native.json
# Linux only (the original parser source is unchanged; platform logging/import stubs are explicit)
bash Tests/UpstreamSigningCompatibility/profile_fixture_diff.sh /local/upstream-feather /tmp/feather-p10-profile.json
```

[P10 的独立 Apple Security API 观测](../ApplePKCS12Observation/README.zh-CN.md)需实际 iOS simulator runner 单独运行；任何 Linux 成功不算 Apple 实测。
