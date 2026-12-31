# Feather 需求覆盖独立审计

**基线**：`cfa3fc10336332c81ca4975099cb34dc234d1d0f`（主包名迁移）。这是对 2026-12-31 01:35 起的 Feather 需求及 15:55、16:01 追加要求的核对；不含 Tide 的备份导入缺陷。本表不是对正在开发的 P2 候选的通过证书。路径相对于仓库根。

**结论：没有全部实现或验收。** 对用户最重要的未闭环是：A19 Pro 及以后真机、20/30 GB 稠密样本端到端性能目标、锁屏/断电/安装全链、所有缓存的 Files 可达性、全语种与逐屏覆盖，以及去广告。换包名不是性能改动。已明确测试过的子能力如下，不以 README 代替执行结果。

**等级**：**已验证** = 对该行限定命题有可追溯测试结果；**待验** = 看到了生产实现，但缺目标平台/场景验证；**部分** = 可指认覆盖边界或缺口；**未达** = 需求尚未满足或指标没有证据达标。历史设备包为 `0712d37`；新包名的设备包与 P2 结果各自验收，不能互借身份、性能或 UI 结果。

## 逐项追踪

| ID | 用户要求 | 基线状态与代码/测试依据 | 不能声称 / 下一项验收 |
|---|---|---|---|
| R01 | 导入未签名 IPA、ZIP；已签自动识别、可免重签 | **部分**。`Feather/Utilities/SignaturePresence/ImportInspection.swift`、`Backend/Library/LibrarySignatureEvidence.swift`、`Views/Library/LibraryCellView.swift`：按可执行文件签名痕迹、封印、profile 保守标记候选，未签条目提供签名；`Tests/SignaturePresence/test_presence.py` 本轮 7/7。旧包真实 Files 选取一份 ZIP 和未签 IPA，两份都已入库。 | 候选不等于证书链、设备适配、在线撤销状态有效；DER-only、无 profile 或未知结构不能一概标为可用。仍需用本人合法签名的独立输入在真机验证“不重签直接安装”。 |
| R02 | 超大包可靠寻址主 .app，错误明确 | **已验证（原生归档器）**。`Feather/Utilities/ArchiveIO/Stream/FARLayout.h`、`FARStreamPlanImpl.h`、`Identity/ArchiveImportIndex.swift`，`Tests/ArchiveIdentity`、`Tests/ArchiveIO/cloud-evidence.json`：ZIP64 偏移、65,537 中央目录条目、受限主根/Info、歧义/空间/格式等拒绝。 | 不应猜测多个主 app；非标准或超过资源上限的包明确拒绝。不是任意 IPA/ZIP 全兼容。 |
| R03 | 20/30 GB、几十 GB：从导入直到签名/安装/导出均优化 | **部分**。`Tests/ArchiveDirect/cloud-30g-evidence.json`：30 GiB STORE 合成成员完整 CRC+CAS 核验，输入物理 8 KiB；`Tests/Snapshots/linux-20gib-ext4.json`：20 GiB 稀疏重复数据实读；另有 4 GiB+ 往返/现实磁盘不足零产出。 | 未在 A19 Pro 实机跑完 20/30 GB 稠密、混合且不可压缩样本的签名和安装；稀疏文件不是同等手机吞吐证据。 |
| R04 | 外部只读存储直接导入、直接发起签名；源文件不能被改 | **部分**。`Utilities/ExternalDocuments/{ExternalDocument,ExternalDocumentRouter}.swift`（文件内容探测）、`Identity/ArchiveImportIndex.swift`（固定只读来源）、`Views/Library/SignFromFilesView.swift`（asCopy:false），`Backend/Routes/SigningRoutes.swift`。旧模拟器 Files 收条/只读源核对通过；可进入导入后签名路线。 | 签名必须写私有工作区，不是覆写只读外盘，也不是零临时空间；实体外盘、provider 断连/锁屏重选、真机导入→签名→安装未通过设备验收。 |
| R05 | 自适应流式/按需读取，支持大地址，不全读整包 | **已验证（已覆盖的原生路径）**。`ArchiveDirectCapture.swift`、`ArchiveIdentityNative.c`、`FARStreamWriter.c`、`Backend/Library/SnapshotProjection.swift`、`Tests/SnapshotProjection`、`Tests/ArchiveIO`：有限缓冲、ZIP64 和 FAT64 的独立 offset/read；仍按完整数据核验内容而不全量驻留内存。 | 非连续 DEFLATE 不支持任意偏移立即续作；兼容分支仍可暂存解包树。不能推广到每个第三方解析器的内存复杂度。 |
| R06 | 可申请扩展内存/虚拟寻址，按设备资源使用 | **部分**。`Scripts/build-with-memory-capabilities.py` 显式校验与签名 profile 匹配的两种 entitlement；`Utilities/ArchiveIO/FeatherMemoryBudget.{h,swift}` 用实际可用内存、热、低电量和告警调预算。本轮 `Tests/Memory/test_profiles.py` 5/5。 | 未签 IPA 没有签名授权，未向 Apple 实际申请，也无真机扩展内存授权或效果数据。64 位处理不依赖扩展 entitlement。 |
| R07 | 同一安装包主体只存一份，多签名只保存实际差量；“动态链接”是存储引用 | **已验证（库对象/基准）**。`Backend/Snapshots/FSSnapshot{Blocks,Tree,Transactions}.h`、`Backend/Storage/BundleExtents.c`；20 GiB 受控实验第二代只改 26 B，实际新增对象负载 26 B，**另有约 1.15 MB 的版本清单，不是整个库只增长 26 B**。本轮快照测试 15 通过、1 Darwin 专项跳过。 | 签名器可同时更改 Mach-O、profile、资源封印和 plist，不能只存一份独立小签名；分块边界、索引/小文件及多代数据有效性也会计空间。共享不是程序动态链接。 |
| R08 | 解包式存储、不反复解包，导出才生成完整 IPA；极低峰值 | **部分**。`Backend/Snapshots/BundleSnapshots.swift`、`Utilities/ArchiveIO/{SnapshotIPA,SharedSnapshotIPA}.swift`：常驻对象与清单；可用的 direct ZIP→CAS 无展开树；同版本同编码导出/传输瞬时归档复用。历史 12 请求、2 取消、10 共享 1 件临时 IPA，最后租约回收。 | 安装协议、需文件路径的调用方与签名可需要临时 IPA/可写树；不能承诺“绝不增加空间”。 |
| R09 | 导入、签名、缓存等所有存储内容去重，按实际内容决定压缩 | **部分**。`Backend/Snapshots/{FSSnapshotCodec,FSSnapshotImportCore}.h`、`Utilities/ArchiveIO/FARCompressionPolicy.h`：共享对象、自适应编码，数据与版本元数据分离；`Tests/SnapshotCodec/linux-results.jsonl`、`Tests/StorageAnalysis/native-export-linux.json` 有混合样本的读写、收益/耗时代价。 | 仅对可安全共享的对象/相同生成物；日志、钥匙、源文件、可写导出和租用的临时工作不做跨类别强行共享；无法证明全盘“无任何重复”。 |
| R10 | 减少并合并缓存，完成/中断/失败及时自动回收 | **部分**。`Backend/Operations/JobWorkspaceCleaner.swift`、`Backend/Storage/SpaceSurvey/WorkspaceUseLease.swift`、`Backend/Snapshots/FSSnapshotGarbage.h` 与 `SharedSnapshotIPA.swift`：按租约/引用、UUID归属及安全回收年龄；可共享或取消写入。 | 崩溃后等下一次有执行机会/宽限期；有用的检查点要保留，不能即时删。没有真机断电后所有分类峰值/回收时间的全流程报告。 |
| R11 | 所有缓存都能在 Files App 访问、应用内也能清理 | **部分**。`Views/Settings/Reset/{CacheManagementView,StorageMaintenanceView}.swift` 明示公开预览可从 Files 访问，网络图像/HTTP、过期工作区、孤儿和检查点提供分类控制；CAS 是持久资料，不是缓存。 | “所有缓存同一公开目录、可逐个删除”未实现：含私人或系统所有的缓存在私有位置；不能公开密钥、签名资料或活动中的可写对象。应列清单，区分可清理/暂不可清理和原因。 |
| R12 | 类似 Tide 的存储总览，识别缓存实际是什么、能释放多少 | **已验证（软件分类与统计）**。`StorageFootprint.swift`、`StorageDashboardView.swift`、`Tests/SpaceSurvey` 和旧 portable CI：对象、清单、旧资料、签名新增字节、工作区用途、租用、下载 inbox 等；拒绝将未知文件当垃圾，hard link 不双计。 | 分配块不等于删除后保证释放的 APFS 空间；APFS 克隆可分摊，缺实机抽样。实际用途/index/清单优先，非猜后缀。 |
| R13 | 多线程不同任务分配；可超 2 线程、面向 A19 Pro+ | **未达（新增“超过双线程”目标）**。基线 `FeatherMemoryBudget.h` 原生 worker 只取 1/2、`JobAdmission.swift` I/O/network 上限各 1/2，签名单通道，设备最终安装串行；direct CAS 产线路径仍单流。385 成员/402,650,554 B 的回退解包 1→2 worker 为 0.661→0.348 秒（约 1.90 倍吞吐）。 | 全应用可能有多个异步任务，不等于某条热线能超过 2，也不代表目标手机收益。P2 需动态 >2、安全退避、方向相同的端到端 A/B。 |
| R14 | 自适应硬件加速，兼顾温控、低电量、内存、磁盘及公平 | **部分**。`JobAdmission.swift` 受控并发、排队与短任务公平性，`FeatherMemoryBudget.swift` 实际运行时预算；`FeatherSnapshot.c`、`ArchiveIdentityNative.c` Apple 分支使用 CommonCrypto；CPU/IO流式，1,000 任务分配测试。 | 采用系统库不能证明必定走某个 SoC 指令/引擎、GPU offload 或更快。无 A19 Pro 实测、硬件变体对照或能耗证据；“全后台满载”不是可靠目标。 |
| R15 | 进一步算法优化；整流程至少提升 50%，业内最好 | **未达**。`Tests/Snapshots/linux-pinned-cold-ext4.json`：同一输入 90,088,211 B（137,367,259 B 逻辑内容，70 文件），三轮空库中位冷导入 2.890→1.938 s（−32.9%），临时峰值 226,988,032→89,374,720 B（−60.6%）；导入→导出→独立验证总耗时 6.491→6.488 s（约 −0.05%）。此口径不含真机签名/发送/安装。 | 不能把节省磁盘、局部加速或更换样本当整流程提升。另报耗时降低和吞吐提高：相同工作量 +50% 吞吐对应时间≤2/3，−50% 时间对应≥2倍吞吐。分别列目标是否达到；“业内最优”无比较依据。 |
| R16 | 下载、发送速率、解包、签名、安装全环节测速优化 | **部分**。`Backend/Observable/DownloadManager.swift` 系统 URLSession；`Backend/Server/OTAPayload.swift`、`Backend/Installer/InstallSession.swift` 与 pinned 适配：字节/发送背压、局部阶段耗时，socket 夹具；ArchiveIO 的单/双解包 A/B；`Tests/SigningResources/linux-fixture-results.json` 只量资源读取而非整签。 | 无真实 iPhone 网络下载/设备发送/签名/安装吞吐提升百分比；需要相同网络、包、签名和设备条件，不把 OS 确认等待误算为传输。 |
| R17 | 后台所有阶段、关闭界面、锁屏或系统挂起仍有状态 | **部分**。`Utilities/BackgroundTaskManager.swift` 和 `FeatherApp.swift`：iOS 26 前台发起 continued processing（授权可能被拒），否则短时 UIKit；下载系统守护；JobCenter 与安装 session 可越过页面生命周期。 | 退后台≠不限时执行；锁屏存储访问、强退/断电、配对、本地服务、安装确认、恢复须由 iOS 允许。无真机全矩阵验收。 |
| R18 | 后台多个同时安装、安装界面 Sending Payload 详细进度 | **部分**。`InstallSession.swift`、`Views/Library/Install/InstallProgressView.swift`、`JobAdmission.swift`：排队并发准备、可计量传输、按回执区分 handedOff/confirmed；受控最终设备安装通道一次一个。 | 不能承诺多系统安装同时成功或把 OTA 交付当已安装；关屏多作业、系统确认/撤销等没实机验收。 |
| R19 | 自动重试与断电/崩溃断点继续，不一律失败 | **部分**。`Backend/Transfers/{DownloadRetry,DownloadInbox}.swift`、`Backend/Operations/JobLedger.swift`、`FSSnapshotCheckpoint.h`；503/Retry-After→恢复 200；`Tests/ArchiveDirect/checkpoint-evidence.json`：SIGKILL 后已验证复用9,437,184 B，新解1,520,057 B，半成员重做，换源/损坏拒绝。 | 不是每个任意字节续作；签名同意不可持久重放，设备安装不可因未知结果自动重新提交；外盘不可用需重新挂载。 |
| R20 | 实时活动、灵动岛各状态与进度，包含后台错误/等待/结束 | **待验**。`Views/Jobs/JobLiveActivity.swift`、`SharedProgress`、`FeatherActivity` 与 `Tests/Activity/verify.py`：锁屏、展开/紧凑/最小、系统/自定义活动互斥、限流和终态；旧设备 IPA 包内确有 widget。 | 本轮静态 guard 通过；不等于实体锁屏所有格式/长时刷新、Activity 授权被拒和系统终止后展示恢复通过。系统活动不是后台保活机制。 |
| R21 | 各页统一原生进度条、精确到 0.1%，速度/ETA 可知时呈现 | **部分**。`Views/Jobs/{JobProgressViews,JobTimingView}.swift`、`Backend/Operations/ByteSampleGate.swift`、`SharedProgress`；主窗口和多数独立展示接入、相位换段与节流；有总量才显示分数，无总量显示阶段。 | 此版在 `SigningView.swift` 单独呈现的 `SignatureReviewSheet` 未挂全局条（非系统页）。未跑逐屏实际 UI/VoiceOver；系统 Files、权限与最终安装界面不能插入自有进度，10.0%格式也不代表物理测量误差≤0.1%。 |
| R22 | 清晰简洁、可行动的错误；每项任务可看详细原因和状态 | **部分**。`Backend/Diagnostics/{DiagnosticReason,DiagnosticLocal}.swift`、`Views/Jobs/JobIssueView.swift` 与 `Tests/Diagnostics`：结构化原因、可恢复性、关联操作；部分明确的损坏、空间、权限来源测试。 | 仍有 `ImportInspection.Failure` 多个故障共用“应包含一个应用”信息；旧外部 Open 用例提示通用错误且没确定根因；不能说全部错误均已精确解释。 |
| R23 | 完整本地日志、默认 25 MB 可调、查看导出与清理 | **已验证（有界日志子系统），部分（全细节）**。`Backend/Diagnostics/{DiagnosticRing,JobDiagnostics,DiagnosticLocal}.swift`、`Views/Settings/Diagnostics/DiagnosticsView.swift`；可选1/5/10/25/50/100十进制 MB、滚动、查询和有界导出；旧 CI 有 `Tests/Diagnostics`。 | 有上限就非永久保留所有事件。出于安全不记凭据/私钥/令牌；本版仅允许 .ipa/.tipa 命名的本地归档字段，对 .zip 会丢部分文件上下文，不能称“所有技术详情”。 |
| R24 | 更完整解析证书和描述文件：支持的权限、到期、兼容性 | **已验证（离线比较逻辑），待真机**。`Backend/SigningReview/{ProvisionReview,PublicSigningInputs,ReviewTargets}.swift`、`SigningReviewKit`、`Views/Signing/SignatureReviewView.swift`；按证书、profile、宿主/扩展分别显示签发者/序列号/指纹、有效期、设备数、授权/缺失/未知，旧 CI 有生成的一次性证书与 profile 夹具。 | 离线声明不代表 Apple 实时信任、撤销或可安装；DER-only/多 slice 等可能标未知。真实授权签名、扩展有效性和安装仍需设备。 |
| R25 | 原生 UI、非 Logo 图标全为扁平 SF Symbols、无 Emoji | **已验证（静态范围），待视觉验收**。`Tests/SystemUI/audit.swift` 扫描生产 Swift 与词条、Emoji presentation 与命名位图（仅品牌 Glyph 例外），界面采 SwiftUI/UIKit。重新检查这些目录未发现常见字面 Emoji 控件。 | 静态守门不验证所有运行时组合、外部仓库文字、远程用户提供的图像；不应修改用户提供内容，也不能把测试当作人工审美/无障碍验收。 |
| R26 | 保持多语言，新增进度、报错、日志和签名兼容 UI 也本地化 | **部分**。逐解析实际 xcstrings：`TaskProgress` 77/77 简中、`JobIssues` 154/154 简中、`SigningRoutes` 26/26 简中，源语可回退英文；`SigningReview` 85/85 简中，其他多个语种各只少量翻译。主词表有 477 条，467 条含简中本地化。 | 多语言基础存在，并非所有旧语种完整翻译所有新增界面；设备运行时语言、RTL、截断与 VoiceOver 须另外验收。 |
| R27 | 去掉应用内所有广告/主动推广；不破坏开源版权与第三方正常内容 | **未达（16:01追加）**。Release `SettingsView → SettingsDonationCellView` 含付费 Beta 捐助推广；`AboutView.swift` 主动请求 sponsors.claration.dev/sponsors.png；`SourceAppsView.swift` 展示 Visit Patreon。检查现有 SwiftPM 锁未发现常见广告 SDK 名称。 | 基线仍有推广。删除应用自带入口/相关请求，保留 LICENSE、作者/开源归属，区分外部目录的正常内容；移除后需静态依赖/URL审计、Release UI/网络证据。未发现常见 SDK 不保证没有任何跟踪。 |
| R28 | 包名改 com.raysec 开头，扩展/App Group 同步 | **已验证（源码）；本表不作为新 IPA 包体证明**。`Feather.xcconfig` 主包 `com.raysec.feather`、唯一自有组件 `com.raysec.feather.activity`；BGTask、UTI/URL type同步。生产工程无 App Group，不新增无用权限；原 feather:// 兼容。开发 team 后缀逻辑不改变发行 ID。 | 需新产物精确 ID/无签名/测试；用户先保留旧版，旧沙盒、钥匙串与任务不自动继承；并装旧/新可能争用相同 URL scheme。第三方应用、历史夹具不得改成新版身份。 |
| R29 | 最新上游、原分支实时 Git 推送、云端免费、6.2 Astra Ultra 子代理调度、编译后测 | **部分**。基线功能分支有可核 SHA；旧包 `0712d37` 的 Ubuntu、macOS iPhoneOS Release、无签结构门完成，并非只生成 ZIP。新身份源码和测试见本轮 diff；上游基点 `dcd33d8`，原包研发时的 fork，不能自动称今天绝对最新。 | Git 每次提交可追溯，不等于每一击键实时上传。需按每件新产物核对来源 SHA、Actions job、内容与测试。此模型/云进程历史用于流程管理，不作为产品验收证据。 |
| R30 | 可靠性、维护性、扩展性、兼容性、可交接；需“各种功能都跑通” | **部分**。显式职责划分（route/admission/ledger/store/probe/receipt/presentation）、固定适配器、CI 单元/原生/归档/设备/模拟器分层；有 CURRENT_PROGRESS/HANDOFF、许可证及 CI 原始 job。压力/故障夹具覆盖若干关键路径。 | 构建通过≠全功能通过；旧 Intel Files 两文件到库、但最后整场超时；ARM simulator 两次未获 runner；无 A19 Pro 真机。未证明兼容所有系统/文件和所有设备，无“业内最先进/零问题”保证。 |

## 端到端验收还缺什么

1. **同一新产物**：推送源码 SHA → Actions 的真实 arm64 Release → 下载该 run 的 IPA → 独立校验主包/扩展/UTI/后台标识、CRC、SHA、各可执行体无签名、无 profile → 报告该 SHA 的真实 UI、跳过、超时。不同提交/包不互作验收。
2. **性能**：用相同设备 OS、签名材料、相同源与输入字节、充电/热状态和网络；稠密 20/30 GB、重复/不可压缩/碎文件分别覆盖，冷热分开、多轮交错。记录各环节及总耗时、峰值驻留/临时/持久空间、产出完整性；开始/结束口径固定，系统确认等待单列。硬件不足或出现热降频时报告观察，不外推。
3. **后台/外盘/物理安装**：同一真机对前后台切换、锁屏、系统拒绝/超时、强退重启、USB 撤走/重连、空间不足、并行准备及最终安装确认各跑一次，核对不重复安装、旧版本安全与可操作的恢复说明。
4. **界面与缓存**：逐自有独立展示检查全局进度/其他任务可见、各终态与中英及其他目标语言；列出每个可重建目录的 Files 可见性/应用清理/自动回收时机/活跃保护。检查无内置广告或赞助图自动拉取，保护合法署名。
5. 如确实无法取得硬件或授权签名，只交付“云端通过到哪一步”，不将整条标为完成。

## 证据边界与可复查入口

- 旧包：[官方设备构建](https://github.com/raycsec/Feather-performance/actions/runs/52827007544)，见 `Docs/build-evidence/0712d370-unsigned.json`；原 IPA SHA-256 `570fdfcb1d43cdd1fb21022a042c156453697df36027226a094e344d217fbb01`。此 run 的设备子任务成功，整个 workflow 并非全绿。
- UI：[原生系统 Files 复验](https://github.com/raycsec/Feather-performance/actions/runs/52859331404)，见 `Docs/build-evidence/0712d370-ui-outcomes.json`；小 ZIP 与旧 IPA 两个真实收条/清单/数据库行均匹配，小 ZIP 重开可见，最终“双包重开”未取得成功断言，11 分钟超时。此前外部 Open 及 host 握手未过，不能把它们算成功。
- 可携重跑（cfa3fc1，Linux；独立审计不改工作树）：身份 4/4、归档结构 8 通过 1 平台限定跳过、输入种子1/1、profile 配置 5/5、签名痕迹 7/7、快照 15 通过 1 Darwin 限定跳过、Activity 源/本地化契约通过；独立两种 team 的 Debug/Release 身份矩阵与用途/来源分类通过。本次容器缺 swiftc、完整 Zsign 子模块，因此原生 Swift 相关测试与证书适配组在本次审计没有重跑成功，不能填成新通过。
- 证据层级固定：源码和工具开关 < 运行中的合成 Linux 夹具 < 同 SHA CI 包体/模拟器 < 有合法签名的目标真机。每个结果只在自己的范围内有效。

### P3 追加（不回填历史基线）
| ID | 新的用户要求 | 本地证据 | 仍待验证 |
|---|---|---|---|
| R31 | Files 中直接选已解包 .app，持久导入 | 已接系统单选与受作用域保护的只读树、流式 CAS 和正式数据库；多层 Info/executable/受保护代码拒绝与快照回滚 | 真实 Apple Files/provider、通用设备产物、系统安装 |
| R32 | 仅一次引用外部目录，免入库、免重复解包 | 已接保留合法既有签名，或复核用户身份后在私有 COW 树签名；临时文件回退须明确授权，未使用硬链接 | APFS 实际 clone、设备签名/信任、启动与撤权/拔盘 |
| R33 | 看得见磁盘、速度、回收与回退 | 合成小包、实际跨卷、96 MiB 稠密与真实 20/30 GiB 稀疏全长 CAS/ZIP64 测量；成品 IPA 单独租约 | 不能用 Linux 稀疏/压缩收益代替 20.89 GB 实盘峰值、锁屏及系统安装；虚拟 OTA 另验 |

详细结果、可复现命令与已知限制见 [P3 目录专项](P3-DIRECTORY.zh-CN.md)。
