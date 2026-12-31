# 同一身份、不同配置：签前范围与能力分开验收

本用例只在新临时目录生成合成资料；不接受用户 P12、描述文件、应用或钥匙串作为输入。两个 profile 使用相同临时开发者叶证书、团队和 App ID 前缀、相同的三个虚构设备、同名和同一有效期。两者由另一份非 Apple 的测试证书生成 CMS 容器，**不是** Apple 的授权。本用例不签署、安装或启动任何应用。

| 检查 | A：无关的精确 App ID，另声明四项高级能力 | B：覆盖自造主/扩展的受限通配，仅四项基础键 |
|---|---|---|
| 真实 P8 解析与“Authorized certificate”行 | 选中的同一测试叶确实在列表中，显示匹配 | 同左。换成封套签发者的合成身份则两份都不匹配；未选择身份都不能证明成员资格 |
| 配置允许的范围 | `TSTSEED001.org.example.other.only` | `TSTSEED001.org.example.testspace.*` |
| 主 `org.example.testspace.host` / 扩展 `…host.widget` | 两个均不匹配，不能确认准备 | 两个均匹配，可确认准备；不是已签成功 |
| 签前页“配置声明”列表 | 共 8 个键，包括增大内存上限、扩展虚拟地址空间、App Groups、开发推送；各有对应解释和值 | 共 4 个基础键；没有增加任何上述能力 |
| 单独提出以上四项假设请求，与此配置比较 | 单项声明匹配，**不会**让目标 App ID 从不匹配变成匹配 | 每项均未获该配置声明，不会从通配 ID 推断能力 |
| 应用实际权益／Apple 信任 | 两个真实编译的测试目标均无原签名；未推断它们请求以上四种能力。真实信任/吊销未知 | 同左；不能据此推断当前引擎能为多个目标最终签名或设备接受 |

完整结果见 [Linux 证据](example-linux.json)，含 P8 生产源码 SHA、自造二进制摘要及产品简中词表实现的四项说明。不包含任何私钥、口令、证书、设备编号或 profile 内容。调用 `PublicSigningInputs.inspect`、`ReviewTargets.review`、`ReviewClaims.compare`；测试的是 SwiftUI 签前页使用的模型与词表，不是屏幕截图。测试 checkout `6032876` 与 P8 设备构建 `43a57fc` 的上述生产源码和签前资源相同；这不代表两者所有文件相同。

复跑：在仓库根使用 Swift、Python 3、OpenSSL 及 clang/ld64.lld（macOS 使用 Xcode iPhoneOS SDK）；指定一个不存在、位于仓库外的报告路径：

```sh
bash Tests/ProfileScopeWitness/run.sh /tmp/new-p8-scope-report.json
```

Silent, local fixtures; no network, account data, phone signing, installation, or UI automation.
