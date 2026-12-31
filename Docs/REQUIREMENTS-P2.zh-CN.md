# Feather：第二阶段增量验收
范围：相对换包名的 `cfa3fc1`。完整需求/基线文件、测试和原始边界见[30项独立基线审计](REQUIREMENTS-BASELINE.zh-CN.md)。下表不改写旧结论。“已验证”只限指定的实测范围；“已实现未真机验收”、“部分实现”、“未实现”不能合计成通过率。

| 需求 | 状态与本阶段证据 | 仍缺什么 |
|---|---|---|
| R01 导入/免重签 | 部分实现。旧包两份 Files 收条实测，`Tests/SignaturePresence` 检结构。仅有合法可用的既有签名才走系统安装；本阶段不创造签名或豁免。 | 新包+合法 profile/证书实机直接安装。 |
| R02 大包 .app 定位 | 已验证（归档层）。`Tests/ArchiveIdentity`、`Tests/ArchiveDirect`、`Tests/ArchiveIO` 保留 ZIP64 边界、唯一根、路径安全、缺件/歧义拒绝。 | 不猜选多个主 app。 |
| R03 20/30 GB 全流程 | 部分实现。早期 20/30 GiB 稀疏完整读与本轮密集小样本是不同证据。 | 稠密包的实机签/安/速度、能耗和峰值。 |
| R04 外盘只读直接签 | 部分实现。Files 收条、只读 pin、`SigningRoutes.swift` 和 `Tests/SigningRoute`；可核验精确 generation 后再做私有签名副本。 | 物理热拔插、锁屏/重选、用户签名及安装。 |
| R05 按需读取 | 已验证（原生数据通路）。固定偏移/块读取；新 4 路写出在本机真实验证 4,295,032,833 字节的稀疏成员（ZIP64、读到 EOF、CRC/累积 SHA），输出 19,071,761 B；不等于稠密超大包。写出环有限容量，见 `Tests/Performance2/test_fragments.py`。 | 个别第三方解析器并无常量内存证明。 |
| R06 扩展内存 | 部分实现。保留 `Scripts/build-with-memory-capabilities.py` profile 联校与 `FMBAvailableBytes`。无授权自动保守运行。 | 真实获批 profile/精确匹配设备。 |
| R07 多签主体复用 | 已验证（对象层）。`FSSnapshotBlocks.h` 与 `Tests/Snapshots`：复用已验证 base/literal 块与 inode 检查；修改、截断及不同数据不能命中，仍核验整文件。 | 清单/元数据照占空间；不是任意多签只需一个签名文件。 |
| R08 导出才写 IPA | 部分实现。导入直接入库，导出/安装需要时临时物化；`FARStreamWriter.c` 新有序分片不需额外磁盘 spool，租约共享不变。 | 签名可写工作树、系统投递临时文件不能全部省掉。 |
| R09 全局去重与压缩 | 部分实现。对象编码保留原始 SHA/校验格式；`FSSnapshotCodec.h` 新选择性字面量编码、ZIP 内容探测；`Tests/SnapshotCodec` 与新独立解码测试。 | 任意来源/可编辑副本/日志/密钥不能一概硬链接。 |
| R10 合并与回收 | 部分实现。活动租约、终止安全回收和故障保留；OS 挂起不保证立刻清理。 | 实机崩溃、空间压力、前后台边界。 |
| R11 Files 可见缓存 | 部分实现。可重建公开预览可见；密钥、恢复票据、DB、只读源不公开。 | 新路径仅让明确匿名、同源且能安全清洗的图片归入公开缓存，2 个原生目录/外删/未知保护测试通过；Swift/ImageIO 与 Files 的真机流程待验。不能声称所有缓存都是可任意删除的公共文件。 |
| R12 分类与释放量 | 已验证（分类/统计函数）。`StorageFootprint.swift` 和 `Tests/SpaceSurvey`；按对象类型/归属与租约，不重复数同一 inode。 | APFS 实际可释放不等于数字估算。 |
| R13 多线程多任务 | 已验证（原生工作分配）。`FARWorkerGate.h`、`FARDeflatePool.h` 共享 FIFO 配额，按资源/成员形态限 1–6。`Tests/ArchiveIO` 与 `Tests/Performance2` 检 1/2/4/6、失败降级/取消、顺序/完整性。 | 不等于每个阶段都六线程；pinned 直接 CAS 不用旧双线程抽取。真实 A19 Pro 尚未测。 |
| R14 硬件/温控与背压 | 已实现未真机验收。Swift 用实时可用内存/温度/核数/电源；保留系统 SHA，`FARCRCBackend.h` 对支持的 ARMv8 指令做标准向量+同数据多次时间对照，未匹配或未胜出回退 libz。 | x86 不执行 ARM 路径；没有 GPU/ANE/NPU 或 A19 带宽提升的证据。 |
| R15 整体提升 50% | 部分实现。[固定八对](../Tests/Performance2/README.zh-CN.md)：本地 4 路原生指纹/入库/导出/独立校验最终实时限幅入口吞吐 +65.0%、耗时 −39.4%；冷入库慢约16%，导出 RSS 增约65%，并非真实签名安装。 | 全应用 A19 Pro 指标、所有负载统一达标与“业内最好”没有实证。[真机材料/操作单](../Tests/DeviceAcceptance/README.zh-CN.md)支持自行生成合法非稀疏 20/30 GiB fixture，不把生成能力算作已经测过。 |
| R16 下载/传输/安装速率 | 部分实现。字节确认后的速度与 ETA；OTA 64–512 KiB 有界反馈；16 MiB 真实 loopback 同 SHA，写调用 128→36，但中位墙钟 **27.834→28.732 ms**，没有证明发送更快。独立 HTTP/1.1 并发上限可至4，单下载不盲切。`Tests/OTATransport/adaptive-loopback.json`。 | 公网下载限速、锁屏续传和最终系统 install 不能用云端归档数据推断。 |
| R17 各阶段后台 | 部分实现。详见[逐阶段责任矩阵](BACKGROUND_EXECUTION.md)：系统下载、完整 receipt 后有限 BGProcessing、iOS 26 继续处理的实际 grant、前台恢复。 | iOS 可不给预算、收回许可、锁定数据；没有无限保活。 |
| R18 多安装 | 部分实现。独立准备/发送允许有界并发，系统最终操作明确串行及确认；不盲目重装。 | 无多台/实机测试，不保证多个系统安装器同时提交。 |
| R19 自动重试/断点 | 部分实现。临时网络故障有界 retry，已验证成员复用。BG 收件箱有 generation、签名恢复只引用精确封印与已提交 UUID；用户取消/不确定安装禁止盲重放。`Tests/DownloadInbox`、`Tests/SigningRoute`。 | 不可恢复任意压缩字节、不能自动越过签名确认或复活用户停止的工作。 |
| R20 实时活动/灵动岛 | 已实现未真机验收。`FeatherActivity`、`Tests/Activity` 核锁屏及各布局声明；等待系统授权与可更新预算。 | 物理锁屏、岛动态更新与可见性。 |
| R21 各界面进度 | 部分实现。签名审查独立 sheet 新挂全局原生进度条，任务可见；系统提示/授权无分母时显示阶段，不伪造 0.1%。`Tests/Activity/verify.py`。 | 全屏全语言切换/VoiceOver/真实 OS 界面无法注入。 |
| R22 有用明确报错 | 部分实现。裸 .ZIP 的安全本地相对路径/来源名纳入现有详细诊断；敏感路径或秘钥仍拒记录。`Tests/Diagnostics/main.swift`。 | 平台不提供的系统原因只报未知。 |
| R23 日志 25 MB | 已验证（日志模块）；可配置 25 MB 默认、按任务筛选/导出/清理。故障/超限/分享不泄密测试见 `Tests/Diagnostics`。 | 并非所有 OS 或签名器内部事件都有公开日志。 |
| R24 证书/权限 | 已验证（离线解析和对比）。`SigningReviewKit`、`Tests/SigningReview`；叶证书、team、目标与 profile 声明，不等于系统信任。 | 在线撤销、设备实际许可/系统决策待验。 |
| R25 原生/无 Emoji | 已验证（静态）。静态 UI 审计与 SF 图标；新署名用本地系统符号不自动抓头像。 | 全视觉/外部源所提供的第三方内容不属应用图标清理。 |
| R26 既有全部语言 | 已验证（新增字符串表、非设备布局）。5个专项表373项＋主目录204个功能键，共577项 ×15个非英语种=8,655格；[结构门与语言边界](../Tests/Localization/README.md)。 | 旧上游词条不在此次补译计数内；无母语人员全量复审、RTL 实机截断或 VoiceOver 完整验证。 |
| R27 去推广 | 已验证（应用自带 UI 源与锁定依赖静态范围）。`Tests/NoPromotions/verify.py`：删正式版捐赠卡、赞助图/自动网络请求、Patreon 推广按钮和自动读取15个 URL 的 Featured 区；保留用户主动源导入、导出、署名/许可/用户主动源功能保留；未发现所列常见广告 SDK。 | 不是设备网络抓包、也不改写用户源内容。 |
| R28 身份命名空间 | 已实现未真机验收。主包 `com.raysec.feather`、唯一自有扩展 `com.raysec.feather.activity`；已有项目无 App Group，不平添权限。新增静态收件箱任务 ID 由同一包名前缀派生，`Tests/Integration/test_release_identity.py`。 | 旧容器不自动迁移；验当前 P2 真产物，不借其他提交结论。 |
| R29 实时 Git/免费 CI | 部分实现。目标功能分支用可追溯提交，Mac/Ubuntu GitHub Actions 与独立包/哈希验证。 | 当前候选必须有自己的官方 run、实际产物；工作树或任务计划不算已发布。 |
| R30 稳定/易维护/全功能 | 部分实现。受限分片/租约、代次、持久恢复、故障用例与独立职责分离，`CURRENT_PROGRESS.md`、`HANDOFF.md`。 | 不保证零 bug；供电中断/安装/大外盘/完整真机多语言 UI 验收仍需合法物理设备。 |

**签发口径：** 每个 IPA 应分别检查实际产物哈希、签名状态、主/扩展 ID，记录 CI 各 job 是否真实执行。任何子测试通过都不能覆盖另一项跳过/失败；“部分实现”行不是绿色承诺。

后续目录输入/仅一次模式的增量需求 **R31–R33** 见 [追加矩阵](REQUIREMENTS-BASELINE.zh-CN.md#p3-追加不回填历史基线) 及 [P3 目录验收](P3-DIRECTORY.zh-CN.md)。分支、产物、设备证据独立，不追认成 P2 已验。
