# 续接

## 当前交接：P11 / 2.12.1 候选

上次实际产物为 [P10 / 2.12.0](Docs/releases/2.12.0.md)；本次候选的[验收边界](Docs/releases/2.12.1.md)与该产物分开记录。重跑 `Tests/SigningCopy/run.sh` 及 `Tests/LegacyCertificateSafe/run.sh`（macOS 使用 Xcode 解析出的指定 OpenSSL.xcframework）。物理 iOS 上应分别观察导入身份、读取已保存身份、准备副本和真实授权签名，不要收集用户私钥、错误时不要建议删除唯一原件。

## P9：2.11.0 实际出件

**2.11.0 测试预发布（P9）：**[下载未签名 IPA](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-c73a2c9ae05a/Feather-c73a2c9ae05a-unsigned.ipa) · [SHA256SUMS](https://github.com/raycsec/Feather-performance/releases/download/feather-unsigned-c73a2c9ae05a/SHA256SUMS) · [发行说明](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-c73a2c9ae05a)。16,203,196 字节，SHA-256：`23e58f459ee86b1c8c3fd1a1bbc2f144ae260ae1417022c003da24a44488ed69`。[构建和平台证据](Docs/build-evidence/p9-c73a2c9/P9-verified-build.json)。没有据此认定真机签安或系统分享菜单已通过。

同一 Apple 构建另验两份公开 IMU 424 原件均还原 31 个文件；真实锁定的 macOS 框架 6 项合成身份成功且拒绝不完整认证；实际 IPA 内只有一个正确的 OpenSSL 3.6.5 框架。上述都不是手机上某一私人证书或所有链接的证明。系统模拟器各项另计。参见[后续检查与未验证范围](Docs/P9/POST-RELEASE-QUEUE.zh-CN.md)。

## P9 / 2.11.0：来源、下载与直接入库

P8 仍是[已公开的未签名 prerelease](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-43a57fcf842c)。P9 候选包含 STORE 可选时间元数据窄兼容、用户链接输入/字节证据分离，以及单一上游归属+离线许可证，详情见[需求与实测边界](Docs/REQUIREMENTS-P9.zh-CN.md)和[两个官方包从真实公网上取得后完整解包、CAS与恢复的主机记录](Docs/P9/host-two-public-IMU-restore.json)。P9 只有自己的正式构建验证通过后才作为新 GitHub prerelease，不能用这条源码进度代替出包。


## P8：已解锁但签名身份未核验

已产生 [43a57fc 正式未签名 IPA](Docs/build-evidence/43a57fc-unsigned.json)：15,900,008 字节，SHA-256 `818e56f5bb27dd80e2cb3fd98024cb30261bd9f84652345a5e69b21d09a9b073`，[设备编译及独立门](https://github.com/raycsec/Feather-performance/actions/runs/52980563398)。此包已包含此次诊断、匹配后重新核验/选择及严格恢复缺项。真实 iOS Security 与原生审核界面有专用模拟器步骤，要从对应工件分别取结果；产物存在本身不是实机签名或用户凭据可用的证明。

P7 已交付实际未签名设备 IPA，15,779,962 字节，SHA-256 `2a8f0a5f8ab7015c9e72db858a6563da3f989bb28c08f81173e54081d2d80379`；[制品与真实库模型门](Docs/build-evidence/754d559-unsigned.json)，[同次签名前置](Docs/build-evidence/754d559-apple-original-consent.json)。P8 单独处理此前 UI 在没有拿到可读叶证书时即提示解锁的问题：描述文件日期可读和离线吊销未知不会证明身份或锁态，必须区分可操作的真正阻断；没有访问用户私钥或真实描述文件。


## P7：已发布的 P6 与后续生产候选严格分开

P6 正式 iPhoneOS 工作流 [52966695397](https://github.com/raycsec/Feather-performance/actions/runs/52966695397) 生成了新的未签名 IPA：15,693,233 字节，SHA-256 `9454f37d008a3478507c2923696793f7de8b141e2608b1c67882b090ccc4e44b`。[出件证据](Docs/build-evidence/8f8f928-unsigned.json)和[实际未签名目标 + 授权范围只读验收](Docs/build-evidence/8f8f928-apple-signing-inputs.json)；不证明物理签安，也不将已有签名未知权益视为已保留。下一版的[产品安全/状态矩阵](Docs/REQUIREMENTS-P7.zh-CN.md)须另跑 Apple 上的实际生产文件、真实 SQLite 与随包模型和未签/含旧签对照。


## P6：签名兼容性与 P5 活动编译修复（正式候选）

后续候选：第二轮苹果主机已经验证标准 SDK 链接、正常错误分类与 8 项 profile 封装，但综合签前测试抛出 [Foundation 259](Docs/build-evidence/73483f7-apple-signing-review.json)，没有发布 IPA。下一轮先执行全部签名前置小门，再编译正式设备包。签名前从同一打开的文件句柄验证大小/代次，避免把替换前的 URL 缓存与替换后的字节混用；之前日志不能证明这是用户截图的原因。

P6 首次 [iPhoneOS 编译和专项夹具状态](Docs/build-evidence/14028da-apple-fixture-link.json)：正式 Release 与第一组原生门通过；一份独立测试用的未签名 arm64 空壳没链接 Apple 系统库，所以没有发布 IPA。下一候选只调整测试的标准 iPhoneOS SDK 链接、加强独立核对并分别报告签名套件；不改 App 或放宽安装/签名检查。


P4 是已验证的设备包。P5 的[真实 Apple 编译](Docs/build-evidence/4b62399-apple-compile-failure.json)因为 iOS 16.1 路径使用 iOS 16.2 的状态值而失败，并未出包；修复后保留不同版本的真实系统判定，本机进度测试通过，等待下一次 iPhoneOS 编译。P6 的[签名/错误验收矩阵](Docs/REQUIREMENTS-P6.zh-CN.md)区分可审的未签名输入、真正合格的单目标配置封装，以及需要 Xcode 逐目标签名的情形；未用真实身份证明用户的签名或安装。


**P4 性能版真实设备制品：** [e5654d2 构建](https://github.com/raycsec/Feather-performance/actions/runs/52947638417/job/163930739918)成功，[制品](https://github.com/raycsec/Feather-performance/actions/runs/52947638417/artifacts/18323209250)中 IPA 本体 15,611,224 B，SHA-256 `f0e58c5b863d1f906a5180cc4450068d5521b4c4a374852dfc1feb767c28ff33`。[独立验包](Docs/build-evidence/e5654d2-unsigned.json)：222 项 CRC、三个 arm64 都无签、0 个 profile、宿主/扩展身份、就地打开与 10,350 个编译多语言值；不再随附已退役的可选 DEB 或旧 SWCompression 资源。相对 P3 IPA 小 268,404 B，不等于同幅运行时提升。P4 不含后面 P5 的活动改动，持久层暂列隔离实验。

[P5 后台/进度专项与实证边界](Docs/REQUIREMENTS-P5.zh-CN.md)。证据分设备包、系统对象、模拟器 UI 和物理锁屏四层。

**P3 目录版真实制品：** [8af7229 设备 job](https://github.com/raycsec/Feather-performance/actions/runs/52942191490/job/163912532352) 已通过；[实际未签名 IPA 制品](https://github.com/raycsec/Feather-performance/actions/runs/52942191490/artifacts/18322756714)内 IPA 本体 15,879,628 B，SHA-256 `f5f348a3ec43406ea849aaa967b1b13a0d12aecda911d9f2cf387f3b72a3c2ed`。独立实际复核 229 项 ZIP CRC、三份 arm64 无签、0 个 profile；宿主 `com.raysec.feather` 和扩展 `.activity`，系统 application-bundle 备选查看器与就地打开声明，编译词表/Activity 中 10,335 个值。[证据](Docs/build-evidence/8af7229-unsigned.json)。这是 P3，不是以后 P4 的 Unicode/性能工作或真机安装验收；同次模拟器另验。

[第四阶段性能与可靠性验收：R35–42](Docs/REQUIREMENTS-P4.zh-CN.md)。逐项比较相同工作量、保留成绩不佳的候选和未实机项目；不同阶段的改善不可相加。

**P2 真实设备目标制品（不包含 P3/P4）：** [e2c061d 设备作业](https://github.com/raycsec/Feather-performance/actions/runs/52933470658/job/163883193555) 已成功，[原始未签 IPA 制品](https://github.com/raycsec/Feather-performance/actions/runs/52933470658/artifacts/18316799846) 内 IPA 本体 15,700,413 B、SHA-256 `010cdb91d1fda05b1044ee15892d6734a9c75fb5765125771d389121c1a9c428`。下载后复核 213 个成员 CRC、3 个 arm64 镜像均无 LC 签名、主/扩展标识正确及 9,825 个编译词表值（含扩展复用项）；[结果](Docs/build-evidence/e2c061d-unsigned.json)。当前未验物理设备签安、启动或后台；[Intel 模拟器/系统 Files 的独立证据](Docs/build-evidence/e2c061d-intel-files.json)已通过：iPhone 17/iOS26.2 Release，检查存储、About、选择 66,699 B 自造 ZIP、实际重启；只读文件、导入票据、完整代次与 SQLite 行匹配。另一 [ARM 模拟器](https://github.com/raycsec/Feather-performance/actions/runs/52933470658/job/163895581266) 因 GitHub 托管容量未分配而取消，0步骤。

**P3 接手入口：** [目录/一次性工作流](Docs/P3-DIRECTORY.zh-CN.md)、[R31–34 矩阵](Docs/REQUIREMENTS-P3.zh-CN.md)、[5 GiB 密集完整 HTTP 读回证据](Tests/VirtualOTA/linux-dense5-full.json)。默认源只读、非配对实验虚拟 OTA 须主动启用，scope/系统安装结果不可假定；请按当前精确 SHA 的设备 IPA 与独立 Files UI 作业取证。

**P2 接手入口：** 先核当前分支和精确源码、产物。读 [P2 逐项矩阵](Docs/REQUIREMENTS-P2.zh-CN.md)、[冻结对照协议及原始八对](Tests/Performance2/README.zh-CN.md)及[后台所有权](Docs/BACKGROUND_EXECUTION.md)。仅对受控 4-worker Linux 密集样本的本地数据流水作性能结论；不要把身份版本 cfa3fc1 的 IPA、模拟器或便携测试当作 P2 真实设备验收。签名意外中断后只消费受核验既有产物，平台写入保持租约和有限并发。

身份迁移阶段 `cfa3fc1` 已经有独立核验的 [未签设备包与哈希证据](Docs/build-evidence/cfa3fc1-unsigned.json)，实际 [设备 job](https://github.com/raycsec/Feather-performance/actions/runs/52927212122/job/163862049242) 成功、三份 arm64 无签名；**不是**上方 P2 的 CI 编译结果。`42e3fb3` [新候选另行构建](https://github.com/raycsec/Feather-performance/actions/runs/52931882628)，只按它自己的包体/回归证据签发。


## Raysec 包名迁移

新的设备 Release 目标为 `com.raysec.feather`；唯一自有扩展为 `com.raysec.feather.activity`。后台任务、下载会话、UTI、URL 类型名称和图像缓存随宿主身份解析。保留原 `feather://` 链接兼容；两版并装时请从目标应用的“文件”入口导入。当前实现不使用 App Group；没有为此次更名增加共享容器权限。

iOS 会将其视为新应用，不会自动继承旧版沙盒、钥匙串或后台任务。不要先卸载旧版；在旧版导出需要的文件，确认新版导入正常后再处置旧版。本人合法签名时需使用和新宿主/扩展匹配的描述文件。下方旧 SHA 和 UI 测试仅指旧包，新包以同提交设备 CI 实际产物为准。

1. 从 [功能分支](https://github.com/raycsec/Feather-performance/tree/work/performance-background) 的真实当前 HEAD 继续，阅读 CURRENT_PROGRESS.md、Actions 的相应提交记录与最近测试。
2. 使用 `git submodule update --init --recursive`、`bash Scripts/prepare-performance.sh`。该脚本只对固定上游子模块应用受检查的软件适配；不覆盖不明本地改动，不下载证书。
3. Linux/Apple 分平台的命令在 `.github/workflows/feather-performance.yml`；签名前检查 profile、App Group 和目标能力，不提供或上传钥匙。CI 产物必须按日志区分未授权 ad-hoc 结构核验和真实设备安装。
4. 所有新写入优先真实不可变 snapshot，旧库保持兼容。签名工作区/临时包不可当作确认安装。持久日志、用户文件、可回收缓存、权威对象分别管理，外置源始终只读。
5. **未完成**项目以 CURRENT_PROGRESS.md、对应 commit 的实际 macOS 作业与合规真机清单为准，绝不复用更老版本冒充当前。不要给上游创建 PR、写 main 或自动发正式版。

- 后台收件箱、独立库编码偏好和细粒度签名读数的入口/复现分别见 `Tests/DownloadInbox/`、`Tests/SnapshotCodec/`、`Tests/SigningResources/`、`Tests/ByteReporting/`。真机验证要记录系统版本、文件来源、外接介质及挂起/恢复事件。普通留档不包含证书、设备标识、URL 查询参数或私人文件。
- 特别跟踪第一次导入的瞬间空间：已导入的同一原件可以由精确身份复用，符合条件的新原件现可直接进入 CAS；兼容回退仍可能需要首轮解包工作区，不能把稳态去重误称峰值为零。

- [第二轮 CI 的 Mac](https://github.com/raycsec/Feather-performance/actions/runs/52809474250/job/163468002234) 没有获取 hosted runner，零 Apple 步骤执行。不要因此声明 Apple 构建失败在某一行，也不要把 Linux 通过声明为 IPA 已成品。最终工件名称是 `Feather-unsigned.ipa`；只接受同次 SHA/sha256/未签验证报告。

- 已核验的设备产物/归档源是 `0712d370f740d69ec30161568021c45919ff496d`，入口、IPA 自身 SHA-256 和验证报告见 CURRENT_PROGRESS.md 顶部。工程进度文档可能有后续提交，按报告中的 `source_commit` 核对制品，不能只看分支页的最新文档 SHA。iOS Simulator 和实体设备的验证情况分别检查。

- 最终设备产品真实存在、哈希与原生测试证据已确认。UI 细分状态见 [结构化记录](Docs/build-evidence/0712d370-ui-outcomes.json)：两次 ARM 未领取；初次 Intel 打开合成文件出现拒绝，诊断 Intel 因测试夹具主机验证/握手及 68 分钟限制未完成，没有绿色截图。不能将测试容器重分配推论为生产缺陷或 UI 成功。若再开发验收，先用测试发送者自己的稳定只读资源/用户原生 Files 选择并保留分类回执。

- 后续已实际跑了原生系统 Files 单项 `52859331404`：小 ZIP 与 0712d37 的真实设备 IPA 均有可核原件/收条/manifest seal/数据库唯一行；小样本重启仍见。最终两行 UI 联合断言受 660 秒上限未确认，不把失败的 job 改称通过。无额外自动重试。具体边界见 [记录](Docs/build-evidence/0712d370-ui-outcomes.json)。
