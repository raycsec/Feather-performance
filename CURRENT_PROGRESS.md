# Feather Performance · 当前进度

## P11：2.12.1 修复候选

旧式 RC2-40 证书袋（不是弱化私钥保护）已用自产身份完成 P10/候选同输入对照。签名副本已用两份实际 IMUNavigator 4.2.3 (423) 原包按文件比对；复现并修正了将持久库访问错误、过期路由误判为坏包的路径。**用户真机本次报错的确切子阶段尚未确认。** Apple 构建、下载件和真机状态以对应运行或预发布记录为准，不能把主机测试当成发行。[源代码与本次证据](Docs/releases/2.12.1.md)。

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

[第四阶段性能与可靠性验收：R35–42](Docs/REQUIREMENTS-P4.zh-CN.md)。[两组独立8对与32个便携门](Tests/Performance4/README.zh-CN.md)：同一合成数据流程，较身份基准耗时−55.7%，较已发布 P2 **首轮耗时+8.1%**、导出 RSS −18.3%（同二进制另一组相反；[全部增量轮次含后续窄修和P95风险](Tests/Performance4/Isolation/README.zh-CN.md)），不能合并或外推到真机。逐项比较相同工作量、保留成绩不佳的候选和未实机项目；不同阶段的改善不可相加。

**P3 首轮 CI 边界：** [12b2f68 的 iPhoneOS 编译及独立 Mac 套件](https://github.com/raycsec/Feather-performance/actions/runs/52937898792/job/163898491528)通过。原生目录用例已实测同卷克隆 23 B、零复制，但测试随后试图在不区分大小写的卷同时创建 `original` 和 `ORIGINAL`，exclusive-create 断言退出 134，未生成 IPA。修复为在卷可表达两个名字时仍验证双项冲突，否则要求它们指向同一 inode且独占创建必拒；只有后续同 SHA 的制品方可交付。[首轮证据](Docs/build-evidence/12b2f68-ci-boundary.json)。

**P2 真实设备目标制品（不包含 P3/P4）：** [e2c061d 设备作业](https://github.com/raycsec/Feather-performance/actions/runs/52933470658/job/163883193555) 已成功，[原始未签 IPA 制品](https://github.com/raycsec/Feather-performance/actions/runs/52933470658/artifacts/18316799846) 内 IPA 本体 15,700,413 B、SHA-256 `010cdb91d1fda05b1044ee15892d6734a9c75fb5765125771d389121c1a9c428`。下载后复核 213 个成员 CRC、3 个 arm64 镜像均无 LC 签名、主/扩展标识正确及 9,825 个编译词表值（含扩展复用项）；[结果](Docs/build-evidence/e2c061d-unsigned.json)。当前未验物理设备签安、启动或后台；[Intel 模拟器/系统 Files 的独立证据](Docs/build-evidence/e2c061d-intel-files.json)已通过：iPhone 17/iOS26.2 Release，检查存储、About、选择 66,699 B 自造 ZIP、实际重启；只读文件、导入票据、完整代次与 SQLite 行匹配。另一 [ARM 模拟器](https://github.com/raycsec/Feather-performance/actions/runs/52933470658/job/163895581266) 因 GitHub 托管容量未分配而取消，0步骤。

[全流程 P4 独立深审、8 阶段基准与6项发现](Docs/P4-audit/FLOW-AUDIT.zh-CN.md)已建立。F1 与 F5 已通过独立小样，F2 目前只改善诊断；不把已列出的问题标成全部修复。

## 第三阶段：已解包 app 文件夹

请看 [Files 导入、一次性签名与安装模式](Docs/P3-DIRECTORY.zh-CN.md)、[R31–34 验收矩阵](Docs/REQUIREMENTS-P3.zh-CN.md)及[独立复核](Docs/P3-INDEPENDENT-0313bf3.zh-CN.md)。真实 5 GiB 密集源已做两次完整 HTTP/ZIP 回读，20/30 GiB 稀疏源已全长读取。三者均使用原创素材；不能替代 20/30 GiB 稠密真机、真实 Apple 安装及后台验收。本阶段不更改 P2 的性能对照与包体结论。

## 第二阶段：数据通路、后台与需求核查（设备产物另验）

- [原 30 项审计](Docs/REQUIREMENTS-BASELINE.zh-CN.md)按身份迁移源码冻结；[P2 逐项增量](Docs/REQUIREMENTS-P2.zh-CN.md)与[独立增量复核](Docs/P2-INDEPENDENT-05733b6.zh-CN.md)列实现、测试、限制和仍缺项。未全部验收。
- 固定两份 clean 源码、真实 90,088,211 B 密集 ZIP、70 文件/137,367,259 B 逻辑数据、8 对交错 Linux/ext4：[数据与复验](Tests/Performance2/README.zh-CN.md)。限定的“原件指纹→冷入库→验证元数据→导出→独立 ZIP/CRC/SHA 校验”最终实时让位入口中位 **5.775 → 3.501 秒**（吞吐 **+65.0%**、耗时 **−39.4%**，没有耗时减半）。[真机密集包验收工具与步骤](Tests/DeviceAcceptance/README.zh-CN.md)仅作待验工具。P95 6.412→6.104 秒；冷入库 1.581→1.836 秒，导出 RSS 6,470→10,684 KiB。端到端手机签名安装未测。
- 资源宽裕时大成员导出采用有界分片/有序组装，和复杂包 staged 解包共享 1–6 路 FIFO；普通直接 ZIP→CAS、系统下载和安装服务不是同一套工作线程。活跃内存、温度、吞吐与存储权衡见 [平台内存策略](Docs/Memory.md)。
- [后台矩阵](Docs/BACKGROUND_EXECUTION.md)：系统下载完成先保存受保护收据；前台或获准的后台处理只消费可验证的已授权项，停止后保留可明确恢复的来源。签名精确 generation/已提交产物可找回，系统模糊结果不会触发二次签名或重装。
- 删除 Release 捐助卡、远程赞助图和应用源 Patreon 推广按钮，以及“添加源”页会自动读取 15 个外部网址的内置推荐；保留合法署名、许可证及用户添加的源。进一步公开可安全清理的匿名来源缩略图，不公开鉴权 URL/恢复凭据。新功能 5 张表与主目录 204 个功能键共 577 项，已齐 15 个非英语种（含简中）的 8,655 格译文，原有英文为源语；不冒称所有历史上游文案都已翻译或完成母语/RTL 真机验收。
- [P2 正式候选 42e3fb3 的 CI](https://github.com/raycsec/Feather-performance/actions/runs/52931882628) 与身份版构建独立。首轮 Ubuntu 和独立 macOS native 门成功，测试小 app 的 lipo 参数次序错误使 Feather 正式编译被跳过，无 P2 IPA；[实际失败边界](Docs/build-evidence/42e3fb3-ci-boundary.json)。修正测试命令后仅以新候选结果为准。本地基准不代表新设备包已成功编译、也不替代 A19 Pro 真机验收；历史身份迁移与旧性能包证据见下。

## Raysec 包名迁移（已单独交付，非 P2 产物）

`cfa3fc1` 的 [同次设备构建](https://github.com/raycsec/Feather-performance/actions/runs/52927212122/job/163862049242) 成功。[未签名设备制品](https://github.com/raycsec/Feather-performance/actions/runs/52927212122/artifacts/18317095015)中 IPA 自身 15,107,238 B，SHA-256 `a23068b0cbfe8e4afef0f65cd1d2cea4c0aab9280069d68bb0187dcb000bd5b2`。实际包内主/扩展标识为 `com.raysec.feather` / `com.raysec.feather.activity`，128 项 CRC 通过、三份 arm64 Mach-O 均无签名 load command 和 profile。[设备包证据](Docs/build-evidence/cfa3fc1-unsigned.json)。交付时模拟器门尚未通过，真机安装未测。

新的设备 Release 目标为 `com.raysec.feather`；唯一自有扩展为 `com.raysec.feather.activity`。后台任务、下载会话、UTI、URL 类型名称和图像缓存随宿主身份解析。保留原 `feather://` 链接兼容；两版并装时请从目标应用的“文件”入口导入。当前实现不使用 App Group；没有为此次更名增加共享容器权限。

iOS 会将其视为新应用，不会自动继承旧版沙盒、钥匙串或后台任务。不要先卸载旧版；在旧版导出需要的文件，确认新版导入正常后再处置旧版。本人合法签名时需使用和新宿主/扩展匹配的描述文件。下方旧 SHA 和 UI 测试仅指旧包，新包以同提交设备 CI 实际产物为准。

**已取得并独立核验真正未签名的 arm64 iPhoneOS IPA。Intel 模拟器上，通过系统“文件”选择的小 ZIP 和这份完整设备 IPA 均已实际入库；小样本重启后仍可见。整个 Files 用例达 11 分钟上限，第二个包的最终重启界面未确认。ARM 模拟器两次未获机器，真机未测。**

[构建与完整日志](https://github.com/raycsec/Feather-performance/actions/runs/52827007544) · [GitHub Actions 制品](https://github.com/raycsec/Feather-performance/actions/runs/52827007544/artifacts/18274206600)（有保留期限、可能需要登录） · [本次验证报告](Docs/build-evidence/0712d370-unsigned.json)。源 `0712d370f740d69ec30161568021c45919ff496d`，Xcode 26.3 / iPhoneOS 26.2，包内版本/构建号为上游源码中的 2.10.0。IPA 自身 15,105,940 B、SHA-256 `570fdfcb1d43cdd1fb21022a042c156453697df36027226a094e344d217fbb01`。提取同次制品后独立检查 128 个成员 CRC、主程序/Widget 扩展/OpenSSL arm64、0 个签名 load command、0 个签名信封和 0 个 profile。该包不能直接安装到普通 iPhone；需要适合目标设备和扩展的合法签名。

以下是阶段性历史；较早记录中的“待编译/无 IPA”不是本次 0712d37 的状态。

- 上游：[claration/Feather](https://github.com/claration/Feather)，默认分支基线 `dcd33d8483120d6c59cf20add4993e9920c39226`；当时最新上游预制版 v2.10.1（`34fbda1`）。保留原项目及组件许可证。
- 开发：[独立 fork 功能分支](https://github.com/raycsec/Feather-performance/tree/work/performance-background)，持续分步提交。普通 WIP 不占用 Mac；只在标记 `[ci-ready]` 的功能分支提交运行完整 CI。
- [第一次正式运行](https://github.com/raycsec/Feather-performance/actions/runs/52808918520) 在 Linux 检出一处未处理系统返回值，未进入 Xcode。保留严格检查而修复。`7a4acac` 的[第二次正式运行](https://github.com/raycsec/Feather-performance/actions/runs/52809474250) 已通过 GitHub 实际 Linux portable 门，ARM macOS 步骤未启动：GitHub 明确报告 hosted runner 多次未领取，受 ARM 容量约束。没有产生 IPA。新工作流将设备编译及未签包核验放到公开仓库标准 Intel Mac，之后用独立 Apple Silicon 模拟器打开同次输出；均须以对应 SHA 的实际结果为准。

| 工程面 | 已实现 / 实际证据 | 限制 |
|---|---|---|
| 大包与外置盘 | Files open-in-place、受协调只读描述符、ZIP64、受控并行、CRC/SHA、取消与空间预检。4 GiB+ 完整往返；32 GiB+ 稀疏中央目录与65,537条记录；19 GiB 空闲时 30 GiB 输出显式拒绝 | 不将稀疏边界测试当作手机 30 GiB 连续写入 |
| 存储与多签 | 解包私有内容对象、每版本 manifest、跨路径完整 SHA 身份和精确差量；签名只写私有可写副本；相同原 IPA 并发 4 次、2 源路径只解包 1 次（生产 harness）。权威库不常驻 IPA，导出/协议必需临时包从已验对象流式写出 | 数十 GB 的真实输入仍须足够的必要工作空间；安全元数据不能无损处理时拒绝 |
| 背景与安装 | 系统后台 URLSession，持久作业账本，iOS 26 continued-processing / 较早系统有限后台时间；传包阶段的真实已发字节，配对最终设备调用串行，OTA 只记已交付系统 | iOS 可取消/挂起，强退不保证继续；未收到系统安装结果绝不报已安装 |
| 全局与单作业显示 | app 根/应用自有 sheet、安装卡片、任务历史、WidgetKit锁屏与灵动岛共用阶段；只在分母/采样有效时显示真实一位小数、速度和预计剩余 | 系统弹窗不覆盖；系统不报告的比例显示不确定进度 |
| 存储管理、日志 | Files 仅提供安全可重建预览；保护授权资料、跟踪工作区租约，物理与逻辑值独立，签名新增对象单列；结构化私有日志默认 25 MB 可调，过滤/分页/主动导出及清理 | 已获平台实际分配量和无法精确承诺的磁盘释放分别呈现；私密数据不入日志 |
| 按需加载与技术选型 | 分页 manifest 目录/按需小成员读取，默认无额外内存权限；有实际 headroom 和 CPU 条件才放宽有限预算。Adaptive 出包按内容识别，用 STORE 处理已压媒体；手动档可选 | 可选扩大内存/地址空间需有效开发团队描述文件与真机支持；不是 RAM 保证 |
| 验收 | 生产 Swift/C 测试、并发/抢占/断电/低空间/恶意路径/篡改/签名候选/分块还原及独立 ZIP/散列对照，见下 | Apple 平台及真机验证独立记录，未测试不标绿 |

### 复现与证据
- [大包原生测试](Tests/ArchiveIO/README.md)：385 个成员、约 403 MB 合成树的 8 轮交替对照中，单/双 worker 墙钟中位数 0.661/0.348 秒。结果仅适用于该样本和主机。
- [快照、精确去重](Tests/Snapshots) / [跨路径原归档身份](Tests/ArchiveIdentity) / [直接生成 IPA](Tests/SnapshotIPA)：12 GiB 重复零块合成版本只新增实际不同的头尾文字，非典型随机内容；测试保留完整还原/签名内容一致性。
- [存储策略和真实压缩对比](Docs/STORAGE_DESIGN_AND_BENCHMARKS.md)：严格区分目录读取和验证后 CAS 流式读取，压缩比与墙钟/CPU/内存一起报告。
- [CI 工作流](.github/workflows/feather-performance.yml) / [独立测试与设备边界](Tests/Integration/README.md)。正式测试仅用合成或明确获准材料。只读 CI 不发布、无个人签名证书、无付费运行器。

下步：确认实际 Xcode 产物与主应用、扩展、签名和摘要；对新增存储/诊断/后台交接再次冒烟。随后按设备清单复核 Files 外置盘、授权签名、锁屏与操作系统确认。

### 最新已集成并单独实测（尚需对应 SHA 的 Apple CI）

- 后台下载结束时，系统临时文件进入私有、有限容量的可恢复收件箱，立即交还系统回调，不等待解包。真实 HTTP → URLSession → 收件箱和三个进程终止点已验；解锁并回到前台后按原作业重新校对。显式取消不复跑，回执不可读时不误删。见 [恢复和真机步骤](Tests/DownloadInbox)。
- 设置中的 **导出 IPA 压缩** 与 **新增资料库存储方式** 各自独立；三种库策略都复用相同字节，设定不改写旧版本。75 轮 ext4 独立测量里：强重复 12 MiB → 96 KiB；普通文本在空间优先档省 80.47%，但首次写入和恢复均更慢；已压 PNG/随机素材不重压。见[数据/代价](Tests/SnapshotCodec)。存储管理也会汇总私有收件箱，既不读取文件内容也不提供破坏性清理。
- [20 GiB 逻辑样本](Tests/Snapshots/linux-20gib-ext4.json)：真实 ext4 上完整读取重复的稀疏文件，第二版本仅改 26 B，只新写 26 B 对象内容；完整物化所需容量超过卷剩余空间，写任何目标文件前就返回错误。不是 20 GiB 唯一资源吞吐测试。
- [正常签名的资源读取测试](Tests/SigningResources)：64 KiB 缓冲单遍获取格式原用的标准摘要。根目录普通资源有真实字节分母，其余签名子阶段保持不确定；多 GiB 字节核算和低内存读取已测，不把资源吞吐当整体签名速率。
- [进度回压](Tests/ByteReporting)：每个活动阶段只保留最新字节样本；正常运行最多每秒八次定时投递并在阶段边界交付最后的真值，避免冻结/忙碌主线程后积压大量任务。百万次回调、结束后迟到回调、实时部分样本已验。
- **首次导入已接直接流式入库**：符合预检的 ZIP/IPA 从固定只读文件描述符直接逐成员进入 CAS，验证 CRC/长度、结构、源身份后才发布，不落完整解包树。标准 Payload、可安全识别的旧布局、无序和隐式目录均有夹具。复杂无损兼容情况在发布前退回传统受限解包；坏 CRC、空间不足或源变化不会静默绕过。分清缺主 .app、多个候选、缺/损坏元数据，实际完整包导入无须先签名；没有合格候选不发起安装。参见 [真实直接入库](Tests/ArchiveDirect)、[按需签名结构投影](Tests/SnapshotProjection)。
- 同一非稀疏 IPA 90,088,211 B / 展开137,367,259 B / 70 个文件，3 轮交替的 [ext4 对照](Tests/Snapshots/linux-pinned-cold-ext4.json)：首入库中位 2.890 → 1.938 秒；工作区峰值 226,988,032 → 89,374,720 B。两路均从原件指纹至最终 IPA 独立 CRC、SHA、模式验证；包括导出的全链时间 6.491 → 6.488 秒，并非每环节都更快。另有 32,212,254,723 B 的真实读取/CRC/入库/全库复核；该专项源为稀疏零值高复用合成数据，绝非普通游戏包或手机性能保证。
- [同一冻结版本打包仅写一次](Tests/SnapshotIPA)、[导入→确认→签名的持久路线](Tests/SigningRoute)、[按证书/主应用/扩展核对授权](Tests/SigningReview) 已接；自动操作不替用户确认签名或重复系统安装。普通证书详情仅展示公开资料，离线不能证明 Apple 信任/当前撤销。

### 有界恢复与最终打包门

- 直接导入中，只有已经整成员 CRC 完成、且与**原件全内容 SHA、尺寸、布局、位置及规范元数据**一致的一个 8–512 MiB 成员可以封存。真实 SIGKILL 后用同一原件重新发起导入：9,437,184 B 的完整成员由 CAS 逐块独立复核后复用，剩余 1,520,057 B 正常解压；不同原件、半个成员、CRC/对象损坏、取消均有负例。不是任意字节续传，也不会在重启后擅自签名或安装。见[逐字节对照](Tests/ArchiveDirect/checkpoint-evidence.json)。
- 网络 503 与 Retry-After 在真实本机 HTTP + URLSession 回归中跨进程重开后收取 200 ZIP；超时/抖动、最多三次、原作业ID与代次、Code 401/403/412/TLS、取消、失效源分别处理。未对支持范围外的服务器拼接片段；用户主动退出和设备锁定依旧受 iOS 管理。
- 最终流程为：同一冻结 Git SHA 的 Ubuntu 便携测试 → 标准 Intel macOS 上用 Xcode 26.3 / iPhoneOS 26.2 SDK 交叉编译 arm64，核验并输出真正没有签名的 `Feather-unsigned.ipa`、sha256及报告 → 单独 Apple Silicon 模拟器取得同次制品，先校验 SHA 和 source_commit，然后作为**数据**导入，不安装/执行那个设备包。只有对应步骤真的运行通过，才报告 Apple 构建和 UI 通过。完整环节证据与真机边界见 [PIPELINE_ACCEPTANCE](Docs/PIPELINE_ACCEPTANCE.md)。

- [冻结提交 c7eba5e 的实际 CI](https://github.com/raycsec/Feather-performance/actions/runs/52815694327)：同 SHA 独立 Linux 干净树及 GitHub Ubuntu 验收通过。标准 Intel Mac 真实领取作业、确认 Xcode/SDK 并通过调度压力、进度通道、私有标记、签名路线、旧库迁移、原生 UI 静态检查。随后独立下载收件箱测试组无详细诊断退出 1；当时尚未进入应用编译，**没有发布 IPA**。下一次为该临时 HTTP 夹具增补可靠就绪与阶段诊断；先编译设备目标、再汇总所有独立 Mac 测试，任一必要检查失败仍不可上传产物。

- **03:00+08:00 实际运行中**：[同 SHA 设备构建与验收](https://github.com/raycsec/Feather-performance/actions/runs/52817192832)，冻结源 `ef1f7024d4b7e3bd7d50dd4a32962a80921cc1d9`。GitHub Ubuntu 通过；标准 Intel Mac 已通过 SDK 身份、解析项目锁定依赖，并开始为真实 generic iPhoneOS/arm64 编译 Release。**开始编译不等于编译通过**；此时还没有经核验的 IPA、模拟器通过或真机安装记录。此文档的后续提交不会更改该运行的冻结代码。

- [ef1f702 的 Apple 实际结果](https://github.com/raycsec/Feather-performance/actions/runs/52817192832/job/163495271792)：项目依赖解析成功，真正的 iPhoneOS 编译报告三个 SwiftUI 源位置的问题（两页的多变量 `@State`、诊断 ViewBuilder 内的 Void 表达式），未生成可验收产品。独立 Mac 测试中，真实收件箱 HTTP/跨进程回归现已通过；剩余一个失败的宿主测试来自严格 POSIX 头命名空间遮住 Darwin 原生 `O_NOFOLLOW`。修复方向是显式请求 Darwin 命名空间并强制真正的安全标志非零，不能去掉 no-follow。下一次冻结运行仍需核验整套，不沿用旧包。

- [d56beca 的 Mac 运行](https://github.com/raycsec/Feather-performance/actions/runs/52820847672/job/163508159189)：真正 arm64 iPhoneOS Release 已编译成功；所有独立 Darwin/签名结构/ZIP 往返测试完成。单独临时 ad-hoc 试验副本进入最后架构核验时，Apple `lipo -verify_arch` 将放在参数尾部的可执行文件路径误当架构名而退出，并非架构已被判不合格。将文件放在操作参数前并用实际自建 arm64 正例、x86_64 缺失负例保护；真正 unsigned 输出也用同一正确检查。上次未上传未经完整验证的产品。

### 同源模拟器补验（设备 IPA 不变）
- 原 ARM 模拟器作业两次均未取得托管机器：第一次与仅重试该作业的第二次都为零步骤，GitHub 明确注明 arm64 capacity。没有把排队、取消或 Linux 测试记作 ARM UI 通过。
- 另发起[标准 Intel 模拟器补充作业](https://github.com/raycsec/Feather-performance/actions/runs/52837457268)。验证配置来自 `4136e1f`，应用、项目、两个 XCTest、原始设备 IPA 与源 SHA 仍严格固定 `0712d37`，仅读取该已核验的公开 artifact ID 18274206600。该作业只构建模拟器应用，不重新产出或签名设备包；若成功，只上传四张约定的合成截图和验证报告。是否通过以该独立作业实际结论为准。

- 首次 Intel 补验已实际构建并启动模拟器应用，经过设置选择、重启和 Library 页面；打开合成只读 ZIP 后，应用发出“Cannot import this file”提示，系统测试默认点击 OK 后未出现库条目。45m31s 的作业失败、没有发布四张验证截图；第二个使用真实 IPA 的中文场景未执行。冻结源的生产识别器与导入/兼容回退在相同 66,699 B fixture 上通过本地逐字节复核；该结果不等于失败的 iOS 入口已通过。正对测试发送方可读文件/实际容器与真实提示分类作一次有界诊断，不改变已验证的设备 IPA。

### 最终设备包与 UI 结论（无继续运行的重试）

[唯一诊断复验](https://github.com/raycsec/Feather-performance/actions/runs/52846578113)确实编译了原应用的 Intel 模拟器版本和独立测试，未修改设备产物。两次主机夹具均在测试方法开始前报告 `FEATHER_FIXTURE host verification failed`。合成用例启动应用后等待初始握手 84.394 秒超时，没有发出经确认的文档打开；事后实测旧容器位置已无原件、实际活动容器有与预期尺寸和 SHA 完全相同的文件，但没有导入收条/事件。第二个中文真实 IPA 用例启动了应用，外层 68 分钟限制结束前没有运行结论。没有上传“通过”截图。[结构化两轮证据](Docs/build-evidence/0712d370-ui-outcomes.json)。

**不要把测试发送路径错误解释为已证实的生产导入缺陷，也不要声称端到端功能已通过。** 此次可交付的是顶部经过真实 Apple 构建/完整包体验证的未签 IPA，不能直接安装到普通 iPhone。后续可将固定样本打入独立 XCTest runner 的测试资源、从该发送方真实拥有的只读 URL 打开（不改产品），或走设备 Files 文档选择器，以小型合成包和原 0712d37 包核实“选中 → 识别 → 入库收条/目录”。真正设备的合法签名、系统安装确认、后台时间、外接介质与灵动岛仍需另行验收；不需要上传任何个人签名密钥。

### 系统 Files 用户入口：已证明的部分与未完成的断言
- [单项真实运行](https://github.com/raycsec/Feather-performance/actions/runs/52859331404/job/163636555462)，设备源仍为 `0712d37`，验证控制为 `567fc10`。原生选择器按文件名选择，而不是构造旧容器 URL。两件只读输入分别为 66,699 B 的小合成 ZIP、15,105,940 B 的真正未签 Feather 安装包。
- 作业日志实际出现 `small.receiptSealAndRowMatched` 和 `frozen.receiptSealAndRowMatched`。二者都要求活动容器里**原件大小、SHA-256、0444 只读模式未变**，正式导入收条的校验/版本匹配、真实 manifest 的完整 SHA 与 32 B seal 匹配、Core Data 中对应 bundleID 和版本 UUID 有唯一已入库记录。因此不是只看文件名或推测已经导入。
- `smallReopened` 说明小文件 UI 上可选“签名”、不能直接“安装”，且重新打开应用后条目还在。测试子进程达 660 秒上限而退出 124，没有 `bothReopened` 或通过报告，因此实际 IPA 的最终重启界面/两行联合断言未确认；**不能宣称这个用例或完整 UI 套件通过**。这个超时也不是应用导入耗时的基准。
- 不再自动重试。先前外部 `.open`、真实 iPhone 安装、锁屏后台/灵动岛与物理外置盘仍需分别验收。本结论不更改已可交付的未签设备包或其 SHA-256。
