# Feather Performance

**2.12.4 候选（P14，未发布）：** [修订系统 Files 交付、首次点打开的验收和精确 iOS 27.3 准入](Docs/releases/2.12.4.md)。尚未验证真机。

**2.12.3 候选（P13，尚未发布）：** [本地 Files 单选/多选、可见结果与外部只读文件专项验收](Docs/releases/2.12.3.md)。不代表用户真机已验证。

**2.12.2 候选（P12，尚未发布）：** [回收仅有收据而没有数据的下载暂存目录；两项真实链接及签名复核的验收边界](Docs/releases/2.12.2.md)。这项修复不代表已复现所有真机故障。

**2.12.1 修复候选（P11）：**[证书导入与签名副本的故障区别、实际测试输入及验证范围](Docs/releases/2.12.1.md)。

**2.12.0 测试预发布（P10）：** [下载未签名 IPA](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-696b789a2690/Feather-696b789a2690-unsigned.ipa) · [SHA256SUMS](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-696b789a2690/SHA256SUMS) · [发行说明](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-696b789a2690)。对应提交 `696b789a2690e49c1fb4a25fe2492a0f86d4656c`，16,243,713 字节，SHA-256：`ed4571f9534d85308fdef79182161669fcdd58efc37a3390def6e41ea7c11eff`。[本版变更与限制](Docs/releases/2.12.0.md)。主程序与实时活动扩展均为 2.12.0。这是未签名测试预发布，不是可直接安装的 App Store 正式版。

**P10 验收（2027-01-01）：** [正式工作流 #68](https://github.com/raycsec/Feather-performance/actions/runs/53037274324) 的便携测试、实际 iPhoneOS Release 构建、原生 macOS 签名前置及现代/BER PKCS12 合成夹具、生产 Core Data、两份 IMU 归档完整往返和包内模型迁移全部通过，随后完成未签名预发布。独立检查 256 个 ZIP CRC，确认三个 arm64 Mach-O 均无代码签名。[Intel iOS 26.2 模拟器](https://github.com/raycsec/Feather-performance/actions/runs/53037274324/job/164242696499) 中真实 Keychain 双进程、设置/来源归属、系统 Files 导入及重开，以及收据/封印/SQLite 核验全部通过。签名复核 UI 交互和两种公共 IMU URL 导入用例超时；目录测试因模拟器准备失败未运行；ActivityKit 因 xcodebuild 超过 2,400 秒未执行。ARM 模拟器无步骤取消。整体工作流结论为失败，而设备编译和经过校验的预发布成功。不能据此宣称全部 UI 路径、真机签名安装、后台运行和灵动岛已通过。

[P10 首次正式 CI](https://github.com/raycsec/Feather-performance/actions/runs/53031751395) 在构建 IPA 前终止。[Foundation 兼容性实测](Docs/build-evidence/p10/foundation-nul-compatibility.json) 记录了具体失败输入类别，以及修复后在两套 Swift 工具链上的结果。

[第二次构建](https://github.com/raycsec/Feather-performance/actions/runs/53033131077) 已通过完整便携门；随后通用 iPhoneOS 编译发现[证书页工具栏类型错误](Docs/build-evidence/p10/certificate-toolbar-compatibility.json)。

![Feather](.github/landing.png)

[English](README.md) · [下载测试构建](https://github.com/raycsec/Feather-performance/actions/workflows/feather-performance.yml?query=branch%3Awork%2Fperformance-background) · [各版本验收记录](Docs/build-evidence/)

Feather 用于管理自己拥有或获准签名的 iOS 应用。本分支重点优化大包入库、不同版本共享存储和 Files 导入导出；任务状态会区分“正在处理”“已交给系统”和“已完成”。主程序标识是 `com.raysec.feather`，实时活动扩展是 `com.raysec.feather.activity`。本分支与[上游正式版](https://github.com/claration/Feather/releases)不是同一份安装包。

**维护关系：**本项目由 [raycsec/Feather-performance](https://github.com/raycsec/Feather-performance/tree/work/performance-background) 独立维护版本、缺陷和预发布包。上游 Feather 作为原项目注明，并非此版本的维护方。GitHub 当前仍保留 fork 关联；本仓公开 Issues 尚未启用，请不要把此版本特有的问题提交给上游。

## 哪里下载未签名 IPA？

首选[本仓 GitHub Releases](https://github.com/raycsec/Feather-performance/releases) 中标为 **Pre-release** 的发行条目，同时下载 IPA 和 `SHA256SUMS`。[校验方法与发布规则](Docs/maintenance/UNSIGNED-PRERELEASES.md)。也可以从下方的 CI 工件取得未过期的同版安装包。

[2.11.0 变更与验收范围](Docs/releases/2.11.0.md)。实际出件请认 GitHub Releases 中对应的提交，源码更新不等于已出包。

**2.11.0 测试预发布（P9）：**[下载未签名 IPA](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-c73a2c9ae05a/Feather-c73a2c9ae05a-unsigned.ipa) · [SHA256SUMS](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-c73a2c9ae05a/SHA256SUMS) · [发行说明](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-c73a2c9ae05a)。16,203,196 字节，SHA-256：`23e58f459ee86b1c8c3fd1a1bbc2f144ae260ae1417022c003da24a44488ed69`。[构建和平台证据](Docs/build-evidence/p9-c73a2c9/P9-verified-build.json)。没有据此认定真机签安或系统分享菜单已通过。

**P9 模拟器最终结果：**Intel 设置/文件 UI 走到选择器后超时，但随后独立读回确认原文件、封印收据和数据库条目匹配；未证实完整重开 UI。目录预检超时，两条手输 URL 均无下载作业记录；实时活动测试在构建测试宿主时超时，尚未实际观察 ActivityKit。[对应运行、阶段及工件摘要](Docs/build-evidence/p9-c73a2c9/terminal-simulator-observations.json)。

**P8 公开预发布：**[发行说明](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-43a57fcf842c) · [未签名 IPA](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-43a57fcf842c/Feather-P8-identity-review-raysec-43a57fc-unsigned.ipa) · [SHA256SUMS](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-43a57fcf842c/SHA256SUMS)。对应源码 `43a57fc`，不是 Latest 或 App Store 正式版本。已知 P8 对 IMUNavigator 4.2.4（424）STORE 包的直接入库兼容性问题，见发行说明。

P8 签名身份排查：[43a57fc 设备构建](https://github.com/raycsec/Feather-performance/actions/runs/52980563398)，15,900,008 字节；[包体与 SHA-256](Docs/build-evidence/43a57fc-unsigned.json) · [手机已解锁却无法确认时，该区分哪些信息](Docs/REQUIREMENTS-P8.zh-CN.md)。

已核验的 P7：[设备构建 52972906280，提交 `754d559`](https://github.com/raycsec/Feather-performance/actions/runs/52972906280)，15,779,962 字节。[IPA 与校验](Docs/build-evidence/754d559-unsigned.json) · [使用 IPA 内模型实跑旧库迁移](Docs/build-evidence/754d559-ipa-model-migration.json)。

已核验的 P6：[第 52966695397 次构建，提交 `8f8f928`](https://github.com/raycsec/Feather-performance/actions/runs/52966695397)，**15,693,233 字节**，[SHA-256 与包体记录](Docs/build-evidence/8f8f928-unsigned.json)。主 App 与 Widget 完整保留。[Apple 对照报告](Docs/build-evidence/8f8f928-apple-signing-inputs.json)证明输入识别和签前判断，不证明实际设备已签名或安装。

1. 打开上面的**下载测试构建**，选择 `work/performance-background` 分支和所需提交。确认 **ios** 作业成功。只有源码更新、Linux 测试通过或设备编译成功，都不等于已出包。
2. 在该次运行的 **Artifacts** 区下载 **Feather-unsigned**，解开外层归档。在解出的目录执行 `shasum -a 256 -c Feather-unsigned.ipa.sha256`，并对照 `Feather-unsigned.verification.json` 内的提交与本次运行一致。
3. 下载可能需要登录 GitHub，制品有保留期限。可参考 [P4 实际设备构建记录](https://github.com/raycsec/Feather-performance/actions/runs/52947638417)及[对应摘要和包体检查](Docs/build-evidence/e5654d2-unsigned.json)。记录仍在不代表过期制品仍能下载。这是**未签名**测试包，不能在普通 iPhone 上点开即装；安装仍取决于有效签名、描述文件和设备资格。

[原版与本分支的签名兼容性对照：12 组相同的自造输入、已验证的结构差异、明确缺口，以及为什么不能拿工具返回成功当作真机授权签安](Tests/UpstreamSigningCompatibility/README.md)。

## 常用操作

| 目的 | 从哪里开始 |
|---|---|
| 添加证书和配置 | 在设置 → 证书中选受保护的 P12 和与之匹配的描述文件。出错时记录短阶段码即可；两边均可留在原页重新选择，换 P12 会清掉之前的口令。排查不需要把私钥或口令发给任何人。[分阶段说明与格式限制](Docs/P10-PROGRESS.zh-CN.md)。 |
| 接收其他 App 的文档 | 如果发送方系统文档菜单列出**用 Feather 打开**，核对来源后选导入；取消不会入库。这不是通用分享扩展，也不会自动签名安装。菜单没列出时可在 Feather 中从“文件”导入。[支持类型及验证边界](Tests/SystemDocumentOpen/README.md)。 |
| 保留到资料库 | **资料库 → 导入 → 从“文件”导入**，选择包含应用的 IPA、TIPA 或 ZIP。已解包的目录请选**“文件”中的 App 文件夹**，选 `.app` 本身，或仅含一个直接 `.app` 子目录的父目录。入库前核对界面显示的标识。 |
| 用一次，不另存完整输入包 | 归档选**从“文件”签名**；目录选 **App 文件夹 → 使用一次**。外接存储不能断开。程序不会修改只读源；跨卷不能克隆或安装协议要求完整 IPA 时仍须有空间存放临时输出。 |
| 保留原开发者签名 | 如界面提供，选**使用现有签名**，不必先重签。发现签名候选不代表证书可信、未吊销或适用于当前设备。需要独立的完整包时，从资料库导出 IPA。 |
| 看进度、定位错误或清理空间 | 进入**设置 → 任务 / 任务诊断 / 存储空间管理**。有实测分母时百分比显示一位小数，没有总量就不编造。日志默认额度 25 MB，可调。清理可重建缓存应使用存储管理，不要把私有库或签名材料当缓存删除。 |

不同版本可共享相同的文件或数据块；变动的部分另存。签名可能改变嵌套可执行文件和元数据，并不总是“加一个签名文件”。导出时重新组装完整 IPA。安全、可重建的缓存可以出现在“文件”中；权威资料库、凭据和任务收件不会作为公开缓存暴露。

## 签名与后台的边界

结构完整的未签 App 不要求有旧签名。描述文件昵称不是授权范围；须比较主程序和**每一个扩展**的 Bundle ID、请求的权益和配置允许的值。通配符表示授权范围，不应原样写为代码的具体权益。设备端引擎不能安全处理所有合法的多目标配置。不能确定某目标的权益如何保留或生成时，请用原项目在 Xcode 中分别为各目标签名；不应为通过检查而删除扩展或权限。[签前及收尾错误说明](Docs/REQUIREMENTS-P6.zh-CN.md) · [旧签权益未知时的后续候选保护](Docs/REQUIREMENTS-P7.zh-CN.md)。

下载可以交由系统后台处理；签名、解包等 CPU 任务能否继续取决于 iOS 实际给出的执行时间。实时活动只展示任务，不能保活。主动强退和系统回收进程不是一回事；交付给系统安装也不等于系统已成功安装。[后台机制](Docs/BACKGROUND_EXECUTION.md) · [锁屏与灵动岛已有证据、尚未验证的部分](Docs/activity-verification/P3-P4-STATUS.zh-CN.md)。

## 编译、测试与性能

已使用的正式设备构建环境为 macOS、Xcode 26.3 和 iPhoneOS 26.2 SDK。拉取本分支及固定版本的子模块，由 Makefile 准备依赖：

```sh
git clone --recurse-submodules --branch work/performance-background https://github.com/raycsec/Feather-performance.git
cd Feather-performance
make SIGNING=unsigned iphoneos
python3 -B Tests/Integration/verify_ipa.py --unsigned packages/Feather-unsigned.ipa
```

[GitHub Actions 工作流](.github/workflows/feather-performance.yml)还会执行原生组件测试、包体验证和独立模拟器作业。[性能报告](Tests/Performance4/README.zh-CN.md)用 90,088,211 字节的合成归档（逻辑 137,367,259 字节，70 个文件）测指纹、入库、导出和独立校验。与早期串行基线比较，中位耗时 3.4990 → 1.5510 秒，减少 55.7%。换成已并行的 P2 比较，首轮反而**慢了 8.05%**，重复试验有波动；[完整对照与尾延迟](Tests/Performance4/Isolation/README.zh-CN.md)保留了慢轮。这不是 A19 Pro 手机签名或系统安装耗时。20–30 GiB 稀疏夹具验证大尺寸边界，也不等于实机稠密大包测试。

## 致谢与许可证

上游是 [Samara（claration）维护的 Feather](https://github.com/claration/Feather)，本分支基于 [`dcd33d8`](https://github.com/claration/Feather/tree/dcd33d8483120d6c59cf20add4993e9920c39226)。感谢原项目贡献者，以及 [idevice](https://github.com/jkcoxson/idevice)、[backloop.dev](https://backloop.dev/)、[Vapor](https://github.com/vapor/vapor)、[Zsign](https://github.com/zhlynn/zsign)、[LiveContainer](https://github.com/LiveContainer/LiveContainer)、[Nuke](https://github.com/kean/Nuke)、[Asspp](https://github.com/Lakr233/Asspp) 和 [plistworker](https://github.com/palera1n/plistworker)。详见 [GPL-3.0 许可证](LICENSE)、[第三方声明](ThirdPartyNotices/)、[AltSourceKit](AltSourceKit/LICENSE)、[NimbleKit](NimbleKit/LICENSE) 及[贡献指南](.github/CONTRIBUTING.md)。
