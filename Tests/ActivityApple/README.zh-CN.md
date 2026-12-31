# 实时活动与灵动岛：能证明什么

本目录是**可选、独立、非发布产品**的 Apple 原生运行门。没有把模拟器结果写成实机视觉证据，也不因运行这个门授予应用额外后台时间。

- 主机实际回归：仓库根运行 `bash Tests/Activity/run.sh`。它调用实际选择策略、账本、进度/速率模型与最后状态投影（不是 ActivityKit），检查系统请求未交付、取得 grant、两任务切换、未知总量不得给百分比及 ETA、五个末态不延续原有运行速率/计时。另用 `python3 Tests/Activity/verify.py` 检查项目/布局接线；这只是静态检查。
- 在装有 Xcode、iOS 26.2 模拟器和相应架构依赖的 Mac，用干净源码、已初始化的精确子模块和该锁文件的既有 SPM checkout：`python3 -B Tests/ActivityApple/run.py --spm /path/to/resolved/spm --result /path/to/fresh-report.json`。新建本地临时 checkout 和**新模拟器**，只在其中给 Release App 加入测试驱动，调用实际 JobCenter、ActivityKit controller 和真实 OS 活动对象。先等前台，再观察可测的 25/200、两作业一张自有活动、等待重试无分母、原活动切换到未知长度任务、OS 结束后有中断末态且无虚假 100%。用合成任务，不触发真实下载、证书或安装。只有五个 OS 状态断言全部通过才输出通过报告；系统禁用、超时或构建失败不得记为成功。使用独立的临时项目，不改变真正的设备包。
- 上述 Apple 门**不等于**目测锁屏或灵动岛、真实 iPhone 锁定后的 CPU/网络执行、iOS 26 实际 continued-processing 授权、真实安装或 A19 Pro 性能；模拟器是否允许创建、立即同步或查看这些活动受系统决定。当前 Linux 仅能验证测试源码与非 Apple 部分，未产出模拟器通过报告。

## 已发布 P3 (8af7229)、正式 P4 候选 (e5654d2) 与本工位隔离差异

| 环节 | P3/P4 当前行为 | 后续隔离候选 / 边界 |
|---|---|---|
| 自有 ActivityKit 接线 | iOS 16.1+ 前台申请，一张自有活动选择一个进行中作业＋其他合格任务数；普通进度约每 2 秒最多更新一次；阶段变更和结束不受此限。iOS 16.2+ 设置 staleDate，变旧先显示“等待更新”，不伪造后台进度。 | 系统授权/预算不足或已被用户移除，仍以 App 内状态为准。没有远程推送保活。 |
| 锁屏与灵动岛 | 有锁屏布局，岛有扩展（leading/trailing/bottom）、紧凑（leading/trailing）、最小布局，SF 符号、确定/不确定进度、无过度暴露的阶段、速率时间摘要。 | 已确认代码、签入编译与模型；没有证明真实设备在锁屏/岛各状态的像素或调度情况。 |
| iOS 26 系统进度 | 系统接受 `.fail` 提交后即由自有 Activity 排除；真正系统 `BGContinuedProcessingTask` 交付后才能回写 title/subtitle 和 Foundation Progress。可用 grant/系统自带 UI 与自有 widget 不是同一层。 | 新候选分清“已提交”与“已交付”。自有视图仅等很短并可取消的 grant 交接缓冲，不无限等待未交付的请求；一旦实际 grant 到达，不重复显示同一作业。系统自身的呈现时间无法保证。 |
| 速度、ETA、百分数 | P3：分母和稳定真实采样同时存在才有速率/ETA；P4 将未知总量的实测速率与 ETA 分离。分母必须有效，0.1% 是单阶段格式，不是整条链预测。 | 等待授权、无分母检查或系统安装时没有额外虚构百分数。 |
| 结束/取消/中断 | P3/P4：App 账本分别记录成功、失败、取消、中断和“已交给系统”；自有活动立即结束，不保证用户能看到最后一帧；连续多个活动只展示当前主任务。 | 新候选只在**最后一个**自有作业结束时，把已脱敏明确末态交给系统，请求最多约 30 秒后移除；不继续工作/计时，不显示上阶段 100%，不保证 iOS 或用户保留这张卡。多作业之间仍优先展示正在进行的同伴，完整结果留在 App 任务历史。系统自有样式与保留时间由 iOS 决定。 |

## 真实设备验收（未测项目不可自动打勾）

使用合法签名、同一版本的专用测试机和自有测试资料。按 [设备样本与指标](../DeviceAcceptance/README.zh-CN.md) 先做小包，再做有足够存储的大包。记录 iOS、真机型号、是否启用实时活动、作业类型、真实阶段与产物结果。请分别检验：
1. 能用岛的物理 iPhone：锁屏卡、展开、紧凑双侧、最小、过期标识、两任务切换；无岛机只验锁屏。对比主机计数与界面数值。不能拿模拟器客户端编译图标或 SwiftUI preview 当实机。
2. 权限关闭、拒发、用户手动划掉、开始在前台后锁屏/回前台、iOS 26 系统 Stop、磁盘不可用/断网/恢复、短作业结束得比 grant 早。记录是否由系统接管、是否有限 UIKit 延时、是否只是系统下载继续；不把系统交付回执写成实际安装成功。
3. 成功、失败、取消、中断、仅交系统五类终止；失败后应能在 App 找到原因与下一步。未知总量有真实字节就显示计数；未取得四次稳定样本时不报速率，未知总量始终不报 ETA/百分比。多语言含一门 RTL；实测 VoiceOver 状态、标题截断，以及恰当的阶段结束时间。只提交去标识的小型测试记录，不公开设备ID、个人app、密钥、路径或凭据。

Apple 系统边界：[长任务](https://developer.apple.com/documentation/backgroundtasks/performing-long-running-tasks-on-ios-and-ipados)、[BGContinuedProcessingTask](https://developer.apple.com/documentation/backgroundtasks/bgcontinuedprocessingtask)、[Live Activities](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities)。这些 API 说明不能代替该版本的设备验收。


### 跨进程关联与数据边界（仅新候选）

从未签入私人映射的旧 P3/P4 升级，不会猜测哪个系统卡片属于哪个旧任务。新候选把 **ActivityKit 的活动 ID → 账本 UUID、原始创建时刻、当时下载代次** 放在应用私有 Application Support 的独立小型原子文件，不进 Files、备份、日志、任务名、Widget attributes/content 或任何网络请求；限一条当前关联，另外最多16个仅供抑制重复展示的 UUID，超限保守抑制至空闲。仅在主任务/代次/抑制状态变化时异步写入，正常字节通报不写盘。OS 卡的 ID 和任务 UUID 不是同一标识，不能互换或用文件名猜。

重启后只有旧卡仍活跃（或已标过期）、账本匹配同一 UUID+原始时刻，真实 background URLSession 枚举并重新连接唯一运行中的同代下载任务时，才复用同一张旧卡，再从原任务记录投影进度；原卡的数据不参与恢复作业或补造字节。OS 枚举最多等待约4秒执行时间，超时/不能确认/权限不明不复用旧卡，不声称系统已停止传输。旧卡消失可能因用户或系统，不据此编造“用户强退/取消”。其他旧 CPU/签名/安装不会因为活动映射而重放；已有明确终态可结束展示。私有文件锁住、损坏、版本不懂时保留文件，退回 App 内显示。真实重启/锁屏/权限撤销仍需上一节的实机验收；Linux 通过正式策略＋真实临时文件＋真实账本的恢复测试，**不是** iOS 后台守护进程已恢复的证据。


可在前面的真实 Apple 命令另加 `--relaunch-result /path/to/separate-reconnect-report.json`。测试仍只使用新模拟器，在 Mac 127.0.0.1 临时启动限量慢速 HTTP 响应，通过**原生产 DownloadManager 的 background URLSession**收取真实字节。第一次测试进程确认私有绑定与真实活动、记录仅在一次性沙盒中的对照后直接退出（不是用户强退）；第二个不同 PID 必须证实同一系统下载代次仍在、仍为同一 ActivityKit ID、真实字节继续前进，而后取消并观察 OS 末态。若 OS 不保留旧卡/传输或禁用活动，返回 77 或失败，不能用另一新卡/继续旧计数充当通过。报告不含实际 ID；不改 ATS/授权、不开保活，未执行此门不得声称真实守护续接成功。Apple 对[活动已移除](https://developer.apple.com/documentation/activitykit/activitystate/dismissed)的定义允许是人或系统；不能从缺失推断是用户强退。

映射的换主记录还要同步单文件与目录项后才允许重用同一卡；自有卡公开的非隐私创建时刻/下载类别也须一致。它们只是排除错误关联的交叉条件，绝不能代替 UUID+代次的私有绑定或真实系统任务证据。

后续正式 CI 仅复用同一标准 Intel runner 上**已完成**原 Files/XCResult/持久层证据之后的可丢弃模拟器 DerivedData，以减少重复编译依赖。不改原始设备 IPA；测试前后分别验证该 IPA 的同 SHA、字节数和 SHA-256，另要求插桩模拟器可执行文件确实重新构建。测试全部用新建模拟器和随机合成资料、无额外网络目标。若系统不让创建活动/不能保持 daemon 与原同代活动，返回 unavailable/红色未通过而不是新造一张活动；真正物理锁屏的视觉检查仍未验。


另设同次构建、独立重装一次性测试 App 的 `--grant-result` 正式门。iOS26前台明确发起一次有真实字节的测试任务，读完经独立校验的 6 MiB 合成文件（模拟慢源节奏），不强制、伪造或绕开 BGContinuedProcessingTask。只有实际收到系统任务、系统 Foundation Progress 与同一 JobCenter 发布计数一致、且无同任务自有活动重复时，才记 observed pass。系统仅准有限 UIKit、拒绝或申请未交付则记录观察到的实际模式及未验证状态；仅在前台观察到系统授权**不等于**锁屏后已成功执行或系统卡片可视验证。三项测试互不以“另一个没获准”为跳过理由，分别存报告；没有证明就不放绿。

网络夹具是仅127.0.0.1监听的合成试验，不为它放宽 App Transport Security、设系统代理或改信任库。[Apple 的本地网络/ATS 说明](https://developer.apple.com/documentation/bundleresources/information-property-list/nsapptransportsecurity/nsallowslocalnetworking)指出近年系统对数字 IP 有访问限制；系统若拒绝该试验的本地传输，该项记为未验证/失败，不能据占位进度宣称后台重连通过。真实用户会话还必须分别验证本人授权的常规 HTTPS 来源。
