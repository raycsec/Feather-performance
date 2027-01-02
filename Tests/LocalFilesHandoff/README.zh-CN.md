## P13 本机 Files 验收边界

在固定 iPhone 17 / iOS 26.2 模拟器上，用独立辅助 App 的只读样本测试系统 Files 选中、点「打开」、每项反馈、单选复用及冷启动后的收据和数据库。模拟器不是实机、不是 iCloud、不是设备签名/安装测试。

第一次原生运行通过生产 Release 模拟器和 XCTest 编译，随后在首次安装独立辅助 App 的 simctl 客户端超时；该日志没有查询注册表，也没有真实 UIKit 回调记录，不能确认当时系统安装事务的结局或据此判断 Feather 已修复。

新诊断只改测试。bootstatus 后检查 simctl listapps 的实际注册表；仅使用新建的特定设备。若安装命令超时，先查询注册状态，不把超时当作已经失败或已经成功。仅当设备可响应且两次报告未注册时，至多重启该专用模拟器一次；重启后再查，只有确定仍未注册才容许第二次安装尝试。一次准入总预算 450 秒；明确安装错误、身份不匹配或注册表不可查都会失败。从系统返回的同一设备安装目录核对辅助 App 包标识、共享声明及可执行字节，通过系统启动后必须由该 App 写出本次唯一启动标记，才会开始外部文件验收。

结构化 JSON 逐阶段记录耗时、退出码或超时、注册状态和筛选后的错误域/数值；不上传设备应用清单、原始路径或截图。源码、编译、夹具入场均不能代替真正的 Files 前后持久化用例。

### 原生 Apple Silicon 对照

Intel 第二轮在任何安装请求之前，三次应用注册表查询均超时；辅助 App 未安装，XCTest 未启动。它不能说明 Feather 的导入回调成功或失败。

本次仅替换测试环境和调度顺序。[GitHub 标准公开仓运行器表](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)中的 `macos-26` 是标准 Apple Silicon 机型，并非 larger runner；[对应镜像清单](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md)列有 Xcode 26.3 和 iOS 26.2。脚本须在实际机器核对架构、Xcode 构建号、SDK、已安装且可用的 runtime 与设备类型，不自动切换版本、架构或下载 runtime。

先在同一全新 iPhone 17 模拟器安装独立 Files 来源，并核验其身份、共享声明、可执行文件与本次真实的启动标记；未通过就不编译产品。验证后暂停这台模拟器，以两个并发编译任务构建原始 Release 和独立 XCTest，减少 7 GB 宿主上模拟器与编译器竞争内存。再启动同一 UUID，不安装第二份辅助 App，重核注册、可执行文件和原数据容器，要求它用新随机数覆盖上一次启动标记。通过这两次身份核对才安装受测 App、执行原来的 Files 选取和重启后存储校验。仅发布受限结构化测试回执，不发布 IPA 或设备数据。这是模拟器门，不是 iPhone/iCloud 实机验证。

### 定向注册证据，而非全量枚举

上述 Intel/M1 两次已跑的准入在相同的全量 `simctl listapps` 三次超时后自行终止；尚未发起安装或 XCTest。日志没有系统日志或分阶段 RPC 响应，无法判定是 LaunchServices 未就绪、全量查询开销或其他宿主延迟。首轮的实际安装请求曾超时，且未读回结果，不能说当时也未安装。

最新探针仅用于新建的专属模拟器。助手包每次使用新随机 Bundle ID，展示名称和独立 Files 内容不变，避免替换其他安装。保存 `xcrun --find simctl` 的耗时并验证该二进制属于固定 Xcode；核实全球唯一设备 ID、运行时、名称、可用且 Booted。随后只提交 **一次** 安装。若客户端超时，不再安装，而是用精确 ID 的 `get_app_container … app` 核对身份字节；只有定向读操作超时才允许再查一次。明确错误、未知/缺失证据、错 ID、字节或容器不符全部失败。两次真实启动的随机回执、系统 Files 双选/打开、单选、重启后的只读原件/收据/数据库断言照旧；特定 App 已经成功安装/启动也不能代替产品验收。诊断不上传设备清单和原始路径。操作依据：[Apple 对 simctl、App 容器与启动的讲解](https://developer.apple.com/videos/play/wwdc2019/418/)。

### P14 定向启动证明与空间预算

此验收只改 CI，不改变用户的资料库、导入界面、证书和 IPA。先观察同次运行的正式
27.3 / 24C64 注册记录；Apple 下载命令已自动完成注册时不再要求存在导出 DMG 或再导入。
只在仍未注册且实际存在一份受控 Apple 导出时导入一次。创建专属设备后，两次真实
bootstatus（含编译后唤醒）均按其 UUID 查询 SIMULATOR_UDID、SIMULATOR_DEVICE_NAME、
SIMULATOR_RUNTIME_VERSION 和 SIMULATOR_RUNTIME_BUILD_VERSION。不再重复列举全部设备或
运行时；定向查询的任何缺项、超时或错误都是失败，不会用 SDK 或预期常量填空。
真实 XCResult 中的单个配置、设备 UUID、系统 build、iOS Simulator / arm64 与零跳过
均须吻合。原冷启动单文件确认退场、双选部分成功、单选、重启及外部只读源、数据库门不变。

未安装目标运行时仍要求四个相关位置的实际可用空间**分别至少 48 GiB**，不相加；已
安装和安装后至少 12 GiB。Tide 对相同运行时的一次外部观测是 45,373,468,672 B
降到 36,255,825,920 B；该差额 9,117,642,752 B 不是 Feather 的依赖解析、DerivedData
和原生验收工作盘峰值。Feather 既有 build_watch 只数对象与模块，归档热路径基准
和 IPA 大小也不是构建磁盘证据。因此没有拿该值直接降低本仓下载门槛。
在合格机器上才编译，覆盖准备依赖、拉取 SPM、双架构检查与 Release build-for-testing
的整个子进程，间隔约五秒记录四卷可用字节、最低样本和前后差；余量降至保留线以下时
只终止本次子进程组。该差额是整卷抽样，不是 Feather 独占量或瞬时精确峰值。不会
清理系统镜像、不提交运行时、不切到付费机器，也不因空间拒绝而自动重试。

### P14：CircleCI 预装运行时路径（勿重跑）
GitHub 验收 `53294456202` 的 Apple 主机四处实际余量均为 45,320,392,704 字节；
27.3 未预装，未达 48 GiB，下载/导入各 0 次。未运行产品测试，不是 Files 修复验证。
可选 CircleCI [官方 27.3 ARM 镜像清单](https://circle-macos-docs.s3.amazonaws.com/image-manifest/v20305/manifest.txt)
列出 Xcode 27C47 与 iOS 27.3；清单不是本次 runtime build 的证明。此路径明确禁下载、禁导入。
实际宿主必须是 Darwin arm64，真实 simctl 注册行为 27.3/24C64、四处空间均达 12 GiB；
编译阶段空间保留线、两次目标 boot 的实际运行时证明、独立合成文件与实际 Files/Open、
XCResult 和重启后 SQLite 全部沿用原门。没有 iCloud/实体设备验证，不会签名或发布 IPA。

**操作边界：**仅限定公开项目的 GitHub App pipeline；配置与 checkout 均选分支
`verify/feather-p14-circle273-postflight9`。先核组织仍为 Free、关闭超额/付费、计算及存储余量；只
手动 Trigger Pipeline 一次，传入 `p14_sha`（string，实际完整 commit）和 `p14_build`（integer，
本候选仅允许 job/build 编号 9，**不是** pipeline 编号）。不确认下一编号就不运行。
配置编译时要求 API 类型手动触发，配置 SHA、仓库/ref 及 checkout 精确绑定。无参数的 push、PR 或
定时器不运行 macOS 作业。重复的同参数作业编号不同，在首步、取项目代码前拒绝；
不要再次触发、点击 rerun 或更改编号。CircleCI 自身可在拒绝前分配机器，不声称拒绝成本为零。
只记录原生 CircleCI 的 project/pipeline/workflow/job UUID 与 build number，不伪造 GitHub 来源。
无 SSH 密钥安装，无项目/组织上下文及签名材料；从公开 Git 地址只读获取固定 SHA 和其固定子模块。

仅单台 `m4pro.medium`。原始验收的最坏情况可能超出 Free 的
[单作业 60 分钟上限](https://circleci.com/docs/reference/configuration-reference/#jobs)，
故从首次步骤计 50 分钟触发软截止，余下留给既有有界清理及输出；任何超时均不是通过。
另保留一份只含固定字段核对结果、无环境值的身份诊断文本；运行时和主测试两份 JSON 各 ≤256 KiB，不上传 runtime、xcresult 原件、应用包或日志树。
若余额、实际版本、空间或时间不满足，停在该门，不自动启动第二次任务。

首轮绑定检查误将 CircleCI 组织/项目展示名与 GitHub owner/repo 相比。官方[集成说明](https://discuss.circleci.com/t/50154)明确这两者属于不同命名空间；
Job 1 未提供逐项回执，不能断言它是该次唯一的失败条件。本轮分别核对 pipeline.git 的仓库名与真实 CIRCLE_PROJECT_ID。
第一步在 checkout 前保存非敏感的逐项检查结果，匿名获取仍仅限同一公开仓，校验 SHA 及直属父提交不变。

Job 2 已真实通过同源身份和精确 24C64 准入，但 portable 测试误把 `/var/…` 与 `/private/var/…` 的不同拼写当作不同工具。现在断言返回所选 SDK 的真实路径，独立真实目录别名覆盖正常工具、其他 SDK 及不可执行文件。实际工具选择器和产品测试不改。本轮另外保存 ≤2 KiB 的阶段收据，只记录阶段、状态和退出码，不是产品测试通过的证据；所有 JSON 总上限仍为 512 KiB。
Job 3 在真 27.3 上已通过工具链、两项 Swift 与全部 portable 检查，并收到一次独立来源 App 安装成功、安装包身份匹配及 launch 返回的 PID；25 秒内未观察到本次 nonce。未编译 Feather、未启动产品 UI，不能判定是 Files 回调出错。旧夹具未采用 scene 生命周期且忽略写入错误。[Apple 的 iOS 27 发布说明](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes)明确最新 SDK 要求 UIKit App 使用 scene 生命周期。新的 *独立测试 App* 注册 UIWindowSceneDelegate、在对应场景实际激活后创建/读取沙盒 Caches 目录并写入随机 nonce。运行器只观察已验证的独立容器内两个固定小文件，仅保留有限状态/错误码；对 launch 返回的 PID 仅用信号 0 观察有无，不查全系统进程或原始日志。PID、诊断文本、超时或猜测的退出原因都不能作为成功；同一容器、不同 nonce、同一设备二次启动、真实 Files UI 及持久化门保持不变。

Job 4 在 27.3/24C64 上已实际启动来源夹具并取得本轮 nonce。构建前读取双架构模拟器依赖时，旧的多参数 `lipo -verify_arch` 被当前 Xcode 拒绝；Feather 本身的 Files UI 尚未运行。Job 5 用 [LLVM 文档中的 `lipo -archs <单一文件>`](https://llvm.org/docs/CommandGuide/llvm-lipo.html) 直接读取两个原始二进制的架构，精确要求 arm64 和 x86_64 各一项，不接受缺少、额外或重复的架构。平台、依赖版本、设备、真实 UI 与持久化检查不变。

Job 5 的 Apple 模拟器构建已成功（282.73 秒）；同一台 27.3/24C64 ARM64 上，来源 App 在构建前后均返回正确的新 nonce。真实产品 XCTest 启动后停在 externalDownloadsMissing，尚未选文件或点击 Open。此结果既非签名/编译问题，也不足以证明真机上的 Open 回调已修好。旧程序是在来源 App 两次启动之后，才从 Mac 直接向其容器写入 Downloads；选择器也只根据通用的 Downloads 名称决定是否已进入正确来源。没有证据能认定其中之一是唯一根因。

Job 6 的独立测试源把合成输入作为不执行的密封资源，自己在首次 scene 激活时用 NSFileCoordinator 将只读样例发布到 Documents/Downloads，并发布独立的目录标记。后续启动只核对已存在的内容，不覆盖被修改的样例。Mac 在启动、本次冷选择之前和成功导入后分别验证原始样例的内容及权限。选择器仅进入明确的测试来源及标记目录；首次仍须真实点击 Open、系统退场、部分失败正确、再次导入、重启和原件/持久化核验。只有产品测试已失败在来源导航时，才另起同一设备的独立系统 Files 观察（不选择、不导入、不改原失败）；收据仅写已知控件可见性，不记录任意文件名。此步骤不提前打开 Files 来预热选择器、不使用坐标模仿成功、更不代替真机上其他供应商的验证。

**Job 6 实际结果**：构建耗时 284.17 秒；27.3 / 24C64 arm64；来源在两次启动均已发布并验证。Feather 的选择器可见来源 App，但进入后未见其 Downloads、目录标记或样例；随后同一设备上的独立 Apple「文件」也止步于同一目录。两边均复用整格默认点击，未排除测试命中格内空白（见 [Tide 的真实目录格说明](https://github.com/raycsec/Tide-iOS/blob/9e007563ef2e4acc61b3a30bb39d1339e3d97cd8/Tests/RecordImportControls.swift)），不能将其定为系统缺陷。两边均未导入；用户所说的“点 Open 后不收起”在此运行中并未测到。

**Job 7 候选：保留原门，加对照。** [Tide 的独立发布器](https://github.com/raycsec/Tide-iOS/blob/9e007563ef2e4acc61b3a30bb39d1339e3d97cd8/Tests/RecordImportSource/SourceApp.swift) 用系统“存储到文件”将文件夹复制到“我的 iPhone”普通目录；这不是打开其他 App 的 Documents 别名。本候选仍先跑原门。仅当同一次原门及独立「文件」都确认那个别名可见但无法进入，才在另一台全新的同版本模拟器上，通过真实的系统保存界面发布相同的只读样例，然后让已构建的同一 Feather 从自己的库界面冷启动选择器。不向产品传测试 URL，不写系统提供商内部目录。依旧要求一次 Open 后系统选择器确实退场、单选正确、混合批次有失败原因、再次导入和重新启动只有一条数据库记录，并核对外部原件前后不变。

对照结果单独存放在 ≤16 KiB 的 `P14-ordinary-provider.json`，所有收据合计仍 ≤512 KiB。**即使普通目录通过，只要原门失败，本作业仍失败，不生成或发布测试 IPA。** 如果两个来源都不通，须在受支持的其他原生环境或真实设备上分别复现来源导航和实际 Open；模拟器不能替代实体设备上的第三方提供商验收。

**Job 7 实际结果及 Job 8 变更：**Job 7 在编译前的 Python 单测对比路径字面值失败。macOS 的临时目录可写作 `/var/…`，规范解析结果为 `/private/var/…`；日志仅证明该项断言失败，未运行本次原生 Files 验收。Job 8 让这项测试按真实规范路径比较，在每个临时夹具中创建设备根上方的目录别名，显式验证两个拼写返回相同的原件身份及哈希。设备根内链接、哈希、权限、文件替换等拒绝断言以及所有原生产品门和独立对照保持不变。

**Job 8 真实结果与 Job 9 诊断：**主测试构建通过；独立来源的 App 专属目录仍无法在产品或系统「文件」中进入。另一台全新模拟器通过系统“存储到文件”发布到普通目录，真实 UI 完成第一次“打开”与退场、正坏混选、再次单选、重启并显示唯一一条记录。但主机收据止于 `source-and-db-postflight / exported-original-changed`，尚未运行独立的数据库和原件收据检查，不能发布。该错误不是字节变更证据：旧的短路条件将发布者、接收者的容器路径与已核验的外部原件快照共同映为同一个错误。直接 SHA/长度/权限不符另有 `sourceMismatch`。旧收据没有分项结果，不能反推第 8 轮的具体差异。

第 9 轮仅细分这个**测试报告**，不豁免任何条件，也不改产品。一旦容器路径不同，标明具体是发布者还是接收者，仍拒绝继续、明确原件复核尚未执行。容器一致时，照旧严格验证两个已知合成原件的无链接、只读、大小及 SHA-256，再精确比对整个快照；差异仅写来源角色和字段（目标、设备、inode、修改时间等），不记录路径、内容或任意文件名。哈希/权限失败仍拒绝。如果专属目录失败，即使普通目录全部通过，本作业依旧失败。实体设备复验应在**同一设备、同一系统和同一候选**，把两份合成文件分别放入普通本机目录与可确证的第三方来源目录；冷启动验证点 Open 后面板退场、正确计数、取消/重试及重启恢复，并用独立来源核对原件前后，不能用旧版本或只看选中代替。
