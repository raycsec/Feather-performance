# P3 的后台、实时活动和阶段进度到底覆盖到哪

**核对对象：** 已发 P3 `8af72291ba38856310d33eb3785828a10ec53184`；另列 P4 `e5654d2b1e1e546bccd9120a3f69048118041e32` 的增量。结论不是“全部做好”。**原生系统能力已接入，部分数据链已经实跑，实体手机锁屏、岛上显示、后台授权及真实签装未验。** 系统提示/文件选择器不是 Feather 自己的界面。

| 用户正在做什么 | P3 实际接线与可见状态 | 恢复/平台上限与实证 |
|---|---|---|
| 下载/网络错误 | `DownloadManager` 的系统后台 URLSession→JobCenter/ledger；已知实长显示已收/总量、阶段百分比，暂时网络错误的等待/重试有单独阶段。P3 无可靠总量时保留实测字节，不显示虚假百分比，速度及ETA也常无。P4把实测速率与ETA分离，并合并高频UI投递。 | 系统可在宿主挂起时传输，重连原任务/代次；有限的暂时性GET重试，非任意错误自动重来。收完文件→私有收件箱先持久化再交给导入。真实daemon唤醒、强退、锁屏覆盖待手机。 |
| 选择已解包 .app／再打开源 | 系统 Files 必须先由人选。P3 的 `ExternalAppFolderView.choose/run` 先 `pick/reopen`；安全扫描期间只有本页“正在准备”指示，可手动取消。只有随后才新建正式导入／签名／安装任务。 | **缺口：该预盘点不进全局任务/活动，没有逐项计数或专属后台授权。** 源改动/撤权要求再选；一次性书签不在重启后偷偷恢复。相应功能门为 native directory + 单独 Files UI，不是实际锁屏验证。 |
| IPA 指纹、解包、去重入库／验库 | `FR.runImport` 对源指纹、已入库快照整体验证、直接流入CAS、兼容解包、压缩写库均接真实字节进度；保存数据库、部分结构/Info/签名判断只有阶段而无可诚实报告的总量。目录入库也显示实际读入字节，原生结构筛查和部分树校验未细分进度。 | 完整受核验成员可断点复用；当前未完成压缩成员可能重来，源/代次改变就不能继续。已下载收件箱获准可用 BGProcessing；已中断或撤销不能当作授权盲重启。数据层实际 C/Swift 大小样本和取消已测。 |
| 自有身份签名、封印 | `FR.signPackageFile/ExternalRun.start` 的可写准备、主资源读取、产物快照/打包按真实字节；签名前审核、等待确认、签名器收尾/部分原生调用和最终提交只有阶段。**不是从0到100的一根“全签名进度”**。 | 用户确认和合法身份/配置不可代替。流程可在系统给时间时继续；出错有原因/下一步。恢复仅使用已核实的输入／已提交精确产物，未完成的原生签名不得从任意字节重放。设备证书、锁屏签名、真机启动未验。 |
| 导出/发送 | `InstallSession` 走实际快照打包、可测的导出/复制字节；OTA按实际成功写入及区间覆盖计，配对发送计量与后续安装状态分开。有明确分母时按**当前阶段**显示一位小数，未知分母/系统等候不造数。 | P3本地服务器/配对操作需宿主获运行时间，不能靠 Live Activity 使进程一直在线。P3慢包存在固定租期限制，P4才调整有限、分阶段租期。C/Swift/标准客户端和本地socket已测，不等于iPhone TLS/锁屏实测。 |
| 系统安装 | OTA 先等前台系统确认；完整交付只记“已交给系统”，不宣称系统安装成功。配对路径显示设备**真实返回**的进度／结果（返回的百分比不一定有0.1%原始精度），没回执不称完成。 | 多任务可并行准备/传输，最终设备安装调用有串行门。状态不明确时不自动再签／重装。没有真实设备的安装完成、启动或长时锁屏测量。 |
| 锁屏、灵动岛、多任务 | 主机 `AppDelegate→JobLiveActivity.start→Activity.request/update/end`，扩展 `ActivityConfiguration` 有锁屏、展开（leading/trailing/bottom）、紧凑两侧、最小图标/环。自有活动**一条主任务＋其他合格数**，不是每项各开一岛。字节更新最多约每2秒，切阶段/结束不受该节流；iOS 16.2+ 有 stale 显示。 | P3实际未签 IPA 已验证扩展、Live Activities声明和编译词表；真正系统展示还取决于设备型号、合法签名、授权、系统预算。P3 在 iOS26 **请求被接受、实际回调尚未到达**就排除自有显示，有显示空窗风险。最后终态会立即撤下，不是常驻失败/完成卡；历史记录保留。未验证实体锁屏/岛逐状态像素或更新频率。 |
| 高性能、后台时间 | 阶段用不同有界工作配额，部分解包/快照导出 1–6 路；低电、内存/热压力可降额。iOS26 前台用户动作请求 BGContinuedProcessingTask；获准、仅请求、降为有限 UIKit 时间与无许可分别记录。预先允许的下载收件箱独立支持 BGProcessing。 | 不支持“任意阶段关屏后一直运行”或给导入的App开后台。不用后台音频等保活。受控归档测试不含真实签装/系统耗时；全机A19 Pro以及硬件加速收益未量化。 |
| 失败、取消、中断、重试 | JobLedger/JobCenter区分 running、succeeded、handedOff、failed、cancelled、interrupted；等待下载重试/用户确认/工作槽是正在运行作业的阶段。相同任务/代次的迟到回调不能把中断覆盖成成功；错误详情留 App 内，不泄露到锁屏。 | 已获真实系统回执、可继续的被验证字节、重新授权和未知结果必须分开。人工取消后不自动重建作业。真实屏幕关闭/恢复、首次解锁、文件提供商撤权和越过系统权限的事不能由组件测试证明。 |

**证据层次**：

- [P3 实际未签 iPhoneOS 制品与核验](../build-evidence/8af7229-unsigned.json)；[P2 正式 Release 在 iOS 26.2 模拟器的真实 Files 导入与重启](../build-evidence/e2c061d-intel-files.json)。后者证实 App 的一个操作链，**不是 P3 的锁屏/灵动岛或物理后台证明**。
- 源码：`SharedProgress/TaskPresentation.swift`、`FeatherActivity/FeatherActivity.swift`、`Feather/Views/Jobs/JobLiveActivity.swift`、`Feather/Utilities/BackgroundTaskManager.swift`、`Feather/Utilities/InboxProcessingScheduler.swift`、`Feather/Utilities/FR.swift`、`Feather/Backend/Installer/InstallSession.swift`、`Feather/Backend/ExternalRun/ExternalRun.swift`。请切到对应具体提交，不跨版本引用。展示向用户格式化为 0.1%，不提高数据源本身的分辨率。
- 已跑的原生/主机组件包括 [Activity 状态、样本约束和导航检查](../../Tests/Activity)、[字节投递](../../Tests/ByteReporting)、[收件箱恢复](../../Tests/DownloadInbox)、[归档断点](../../Tests/ArchiveDirect)、[发送/取消](../../Tests/OTATransport)；P4 32组选定命令见[独立主机报告](../../Tests/Performance4/linux-gates-87703d5.json)。这些既不请求真机授权也不能证明岛真的亮起。P4 的新进度与性能不能倒算为 P3 已发布功能。
- [逐阶段后台责任、Apple 接口及手机验收清单](../BACKGROUND_EXECUTION.md)。物理验收需同时记录设备/iOS、锁屏/回前台时刻、实际 grant/expiration、活动出现与撤下、源完整性及最后回执，而不是只截一张主界面或看到进度条。
