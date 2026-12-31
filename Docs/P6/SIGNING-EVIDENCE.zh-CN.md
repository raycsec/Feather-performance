# 两个目标的签前证据：未签名不等于不可识别，名称不等于授权

**结论。** 在已发的 P4 2.10.0 上，用正式签前检查程序读取原始主程序和扩展：合成全局通配与覆盖两个目标的范围通配均得到两个匹配。显式主程序 ID 只匹配主程序，显式扩展 ID 只匹配扩展。五次测试配置名称完全相同；替换成其他命名空间，两行都显示“不兼容”。因此不能仅凭名称含“Wildcard”或报错截图断言是配置失效、签名器的某个具体错误，或所有通配符都不支持。程序未读取任何用户证书、配置描述文件或设备标识。

## 读了什么

| 项目 | 实际观察 |
|---|---|
| 自产 IPA | [精确构建](https://github.com/raycsec/Feather-performance/actions/runs/52947638417)，提交 `e5654d2`，产物 `18323209250`，15,611,224 字节，SHA-256 `f0e58c5b863d1f906a5180cc4450068d5521b4c4a374852dfc1feb767c28ff33`。本次复核整包校验和、222 项 ZIP CRC。|
| 主程序 | `com.raysec.feather`；`Feather` 是 24,067,720 B 的 arm64 可执行文件，49 个实际文件 section 通过边界检查和内容摘要。 |
| 扩展 | `com.raysec.feather.activity`；`FeatherActivity` 是 305,536 B 的 arm64 可执行文件，22 个实际文件 section。另有 1 个 arm64 OpenSSL 框架，不是第三个独立 App ID。 |
| 原签名 | 三个镜像均无原签名 load command，没有原签名封套和嵌入 profile，符合此项目对「未签名版本」的定义。两个可执行文件都在；不代表每个可能的运行依赖都已经真机验证。不能从没有原签名推断出原权益为空或推断拥有任何权限。 |
| 实时活动 | 包内声明 `NSSupportsLiveActivities=true` 和 WidgetKit 扩展。该版本本地 ActivityKit 请求使用 `pushType:nil`。这不是远程推送授权证明，也不应把没有远程推送授权等同于失去整个本地灵动岛。新增 APNs 远程更新是单独的能力和授权问题。[Apple：本地实时活动和推送有别](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)。|
| 身份与安装 | 使用虚构的公开元数据，不生成个人身份、不调用签名器。五组输入各自移除所选身份后，生产确认门均保持关闭。没有 Apple 开发者身份，没有授权覆盖/有效期/设备信任或可安装声明。|

[逐项实测 JSON](P4-source-witness.json) — Linux x86_64，Swift 6.0.3；来源归档固定为 P4，签前审查源基线为 `4b62399654a5a5b4bdf900d1173cc367c8a35515`。探针仅将该包的两个目标 Info.plist 和三个二进制的实际原字节复制到私有临时目录，在生产 `ReviewTargets.review` 入口检查，**不是**重签该包，也不是复现了用户私有配置的真实失败。例中 App ID Prefix 与 Team ID 有意不同。

## 哪种「不完整」能继续，哪种不能由本证据决定

- 对这份合法生成的未签名包，缺少**原签名**不会单独触发 App ID 冲突，并不是“坏包”；仍需正确配置覆盖**最终的每个** bundle ID。不要只匹配主程序或只检查配置的显示名。
- [Apple TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)：签名请求的权益与 profile 允许的权益是两回事；显示名称不是授权。不同目标可需要不同明确 ID/配置；不能把主程序的精确 ID 自动套给扩展。不了解的权益保持「未验证」，不应自动扩大、删掉或声称无影响。
- `Info.plist` 声明、签名内 entitlement、profile 授权、运行时的用户许可是不同证据；上述实验不证明任何人可无凭据签名、其他 App 能被安装、真正损坏的可执行文件能被修好。已签但读取不了权益也不能冒充「本来未签名」。
- 两张图可能来自不同的尝试：一个是签前逐目标决定，另一个是签名执行阶段的一般失败。本证据无法得出后者的底层原因；需要发生错误的本次任务给出的安全错误类别/相对目标/错误码，不需要交出私钥或口令。

## 复跑与 Apple 检查

在仓库根运行（只对本 fork 明确来源的同次构建 IPA 与 manifest；不要提供用户包）：

```sh
python3 -B Tests/SigningEvidence/witness.py /path/Feather-unsigned.ipa \
  --manifest /path/Feather-unsigned.verification.json \
  --source <精确40位Git提交> --output /tmp/feather-p6-fresh.json
```

需要 Python ≥3.11、Swift 编译器、C 编译器及 OpenSSL 开发工具。Apple 步骤可在**原有** iPhoneOS macOS 作业打包后运行同一命令，传 `--apple`；Homebrew 环境按原管线设置 `OPENSSL_PREFIX="$(brew --prefix openssl@3)"`。此时用 Apple `plutil` 检查真实 plist、`lipo` 验 arm64、`codesign --display` 对三个实际二进制明确返回未签名；另外编译我们自己的无行为 Mac 测试程序并使用**本地 ad-hoc**标记作非未签名对照，仅验证 Apple 自己能校验该对照，并确认未签名检查不会错误接收它。临时文件自动清理；不选 Keychain 证书，不签发布产物，不向设备安装任何东西。Linux 本次新探针未运行 `--apple`；P4 官方制品自身既有的 Apple “not signed at all”结果为[另一独立证据](../build-evidence/e5654d2-unsigned.json)。
