# Offline provisioning compatibility review

`bash Tests/SigningReview/run.sh` (Linux C compiler, OpenSSL development headers/CLI, Swift; optional `OPENSSL_PREFIX` on Darwin). Creates temporary disposable fixture identities, fictitious CMS envelopes and inert Mach-O-shaped bytes in a private directory. No device connection, network service, developer account, real certificate, saved credentials, app signing, or installation. Fixtures and their keys are deleted at exit. Linux exercises the same production parser and comparator; Apple SDK compilation and UI presentation require separate Apple CI.

The selected leaf is taken from the PKCS#12 identity, not the first certificate in the profile. Only public metadata leaves the C parser. Profile parsing requires a complete CMS SignedData container with attached Data content; it does **not** authenticate the CMS signer, Apple's chain, signing policy or revocation. In particular, Apple's systems can use the DER-encoded profile rather than its explanatory plist. [Apple TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles). Trust, revocation, actual device eligibility and unsupported claims remain unknown. Default import/inspection do not perform network checks. An existing explicit legacy revocation lookup is separate.

Checks compare the selected certificate and declared profile dates, actual App IDs after requested identifier changes, and original explicit entitlement requests independently for each staged app/extension. Known mismatch blocks the native signer. Recognition is intentionally conservative (thin 64-bit XML claims only; DER-only, fat, unreadable and ambiguous grant forms require independent inspection). Original team-bound application identity is not falsely treated as a stale capability. No rewriting grants, creating profiles, dropping capabilities or weakening trust checks. User sees device count but never UDIDs, paths, PKCS#12 bytes, key or password in the report, job history or public activity.

**Two independent leases.** Preparation uses a bounded local I/O slot, then releases it while the private work directory is still leased. Human consent holds neither a staging nor a signing slot. Confirmation re-enters the single signing lane and checks the live saved record, the Keychain item, dates and both public fingerprints. The pinned native guard compares the already loaded X.509 leaf and **entire CMS envelope** before any signing attempt; changing paths after review cannot make a different loaded asset pass that guard. A final recheck precedes publication. No fingerprint of a private key, private-key export, user-managed copy or password journal is introduced. Revocation here means a known local deny flag, not a new online trust verdict.

The constrained-lane async regression holds two real consent continuations open, completes an independent third operation, replaces the selected profile, and confirms no stale/cancelled operation reaches its sink. A separate C++ probe initializes the real pinned native signing asset (ephemeral fixture identities only) and tests both substituted leaf and substituted CMS; it never calls the signer.

### P6：实际用于签前确认的主目标与扩展

- 正常签前 UI 的 **Bundle identifier** 和 **Authorized App ID** 现在在每个目标下并列展示。从原始、受绑定的 profile 读取 `Entitlements.application-identifier`；`Name`、用户自取昵称和 TeamIdentifier 不能给另一个包授权。App ID 前缀可以不同于 Team ID，使用 `ApplicationIdentifierPrefix` 验证；通配符须在末尾，按全部前置字符逐字匹配，并至少消费一个字符。显式主 ID 不自动包含子扩展；需要覆盖二者的配置，本签名路线未实现逐扩展选择多份配置。不会悄悄丢弃不兼容扩展或原有能力。
- 合法薄 Mach-O 的命令表、可执行段和文件范围经过有界检查，确实没有代码签名命令时显示 **Unsigned input**，不用再把“原先无需有签名”和“无法检查原权限”混在一起。未签输入不意味着请求了任何新授权；只在所选当前身份、profile 的授权成员、各目标包名都可核实且用户确认时继续。DER-only/多架构的原权益没有假装已读取；无法读出明确匹配的目标 ID、缺必备文件、或检查不到全部目标则不允许确认。原签名的缺失不代表缺可执行文件的目录也可以签。不能由本地审核证明设备授权、信任/撤销或所有 DER 策略，最终仍由真正签名和系统评估决定。
- 可编辑包名走**私有准备副本**，对子目标只按原包名及点分隔的子层级重映射，同词不同前缀的目标、已授权 App Group/Keychain 容器不会随着包名被无意改写。不会自动给新包 ID 创建授权或改写 profile。
- `ProfileMatrix.swift` 经与 UI 相同的生产审核和确认控制器，检查 6 组同昵称的本地合成 CMS，含通用/范围通配、显式主 ID、其他范围、不相符的 App ID 前缀、非法模式；主和扩展分开比对，另测尾星非空、名字中含控制符、组 ID 原样不变，以及文件缺失、损坏和撤销确认。Darwin 使用 Xcode 编译/链接自有空白 iOS arm64 程序（禁用链接器 ad-hoc 签名），Linux 如有 LLVM 则做同项目标；从不执行、安装、对外发送或签这些夹具。Linux 通过不能证明 iPhone 上使用用户实际身份或锁屏运行的结论。
- 官方参考：[TN3125：Provisioning Profiles](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)、[Apple App ID 匹配规则](https://developer.apple.com/library/archive/documentation/General/Conceptual/DevPedia-CocoaCore/AppID.html)、[何时使用通配 App ID](https://developer.apple.com/library/archive/qa/qa1713/_index.html)、[TN2415：Entitlements Troubleshooting](https://developer.apple.com/library/archive/technotes/tn2415/)。

### 后续独立候选：不透明的旧授权不能默默重签

**版本边界：** 以下是基于已冻结 P6 源码 `73483f7206c69fcae137006e74cdb74ae634d466` 的后续独立修复，不是该 SHA 设备包已经具备的能力。

库内签名通过 `FR.signPackageFile → SigningHandler.prepareReview → PreparedSignatureReview.ready`；一次性外部目录签名通过 `ExternalRun.start → ReviewTargets.review → report.permitsConfirmation`。两者都经过同一份逐目标审查，原先都没有单独验证“看不懂的旧授权可以完整保留”。现有原生签名器的输入绑定及输出 profile/封印检查不证明这一点。此改动不触及无重签安装、密码/签名算法、原生签名器和原 profile。

在同一个匹配的最小显式 profile、同一主目标、同一份合成 CMS/本地测试身份下，分别编译基线和候选的生产审核器，结果如下（非实机签名或安装）：

| 原输入 | P6 冻结版可进入确认 | 此后续候选可进入确认 |
|---|---:|---:|
| 已有签名结构，包含无法解释的非身份 XML 权益 | 是 | 否 |
| 已有签名结构，仅有 DER 权益槽，无可读 XML | 是 | 否 |
| 两个均为有效可执行段、且均无签名命令的切片 | 是 | 是（明确标未签） |
| 两个切片，只有第一个或只有最后一个含不可读的签名权益 | 是 | 否（两种次序均测） |

界面将“无法验证是否保留旧授权”与“已确定 profile 不匹配”分开。前者提示在 Xcode 原工程中核验；它不能通过确认按钮、回调中的误选或前后台切换取得重签授权。有证据的其他信息性未知（如本地未检查即时撤销）不一概视为原权益缺失。对现有签名的、可确证的旧具体身份值，仍允许正常提交以另一匹配身份重签的请求；不会把未知或畸形的非身份请求作为可静默删除的选项。主动拒绝/关闭优先按取消处理，受控临时副本由原有流程回收。**未验证真实设备上的旧签名信任、所有 DER 语义或真机安装**；仅表示测到候选是否合格进入下一步。
