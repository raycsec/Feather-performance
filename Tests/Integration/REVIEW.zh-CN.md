> 此为早期提交的评审记录，非当前运行状态。请以 [CURRENT_PROGRESS](../../CURRENT_PROGRESS.md) 和目标 SHA 的 Actions 为准。旧名 Feather-CI-no-profile 已由独立且真正未签名的 Feather-unsigned.ipa 验证目标取代。

# 独立验收记录（云 Linux 快照）

本记录区分运行过的测试、静态检查、已配置但尚未运行的 CI。操作均在独立分支
`work/performance-background` 的共享工作树进行。本轮 CI 定义来自 `57f1868`、
`7d44f25`；下表不是对未来变更的背书。

| 本轮观察 | 检查结果和边界 |
| --- | --- |
| Linux / Swift 6.1.2 | 实际编译、执行 `Tests/Operations/run.sh`（作业准入、交接、冷启动、晚到回调与清扫）和 `Tests/Activity/run.sh`（进度、阶段时间、稳定速率与停滞抑制、公开显示内容脱敏）。不是 UIKit/WidgetKit 后台实测。 |
| Linux / 生产 Swift 与 C I/O | `Tests/ArchiveIO/run.sh` 真实 async 包装层和 C 读写、取消、权限、进度、校验与 ZIP64 偏移用例退出 0；混合成员小夹具两条 lane 均写入非零字节。另用原生读写器处理自制 app/appex 布局并由 Python ZIP/plist 独立复验通过。这里的布局夹具没有真实签名。 |
| 存储 | `Tests/Storage/test_extent_store.py` 第二轮 11 项，10 通过，仅 Apple codesign 专用项跳过。两个文件 worker，计数达到 65/65；Linux 原生 clone 命中为 0，测试用替代路径验证了内容一致性；不能把这写成 APFS 节省量。Core Data 启动防误删的 1 项是源码静态检查，不是真实迁移测试。 |
| 签名状态与包布局 | `Tests/SignaturePresence/test_presence.py` 7/7，测试的是格式候选、不是信任验证。`Tests/Integration/test_ipa.py` 5/5，含扩展缺签名目录、主包 ID 不匹配等反例。`Tests/Activity/verify.py` 的工程元数据检查通过。 |
| 固定子模块集成 | 在独立本地 clone 中，原 pin 的未打补丁版本被门禁拒绝；`Scripts/prepare-performance.sh` 首次及重复执行成功；人为扩大每次读取上限的反例被门禁拒绝。已逐段比对原配对连接与最终系统安装调用，不变。检查到签名引擎原生回调不可为 nil，业务调用已显式传入。此项是源码契约，不是设备上传峰值或签名成功的证明。 |
| CI 定义 | YAML 与各 shell 步骤解析通过；标准公开仓库 runner、只读 contents、无账号密钥；未运行或跳过不等于绿灯。 |

**待验（不得报告通过）：**

1. 新增 `Tests/OTATransport/run.sh` 的实际 Range/取消/清理测试、最终业务集成与所有后续提交须在最终快照复跑。工作流把该入口设为必需，不会因文件缺失而静默跳过。
2. 公开、获授权的独立仓库上真实执行完整工作流，记录 *run URL、commit SHA、两个 job 的结论*。本记录未取得 Xcode 编译或 GitHub Actions 运行结果；Ubuntu 的 Swift 语法检查不能替代它们。
3. macOS/APFS 的原生共享、Apple codesign 对未签/ad-hoc/修改后夹具的拒绝/接受行为，及 Release 真实主程序、FeatherActivity.appex 的签名、权限、标识和打包往返，须有 CI 日志。未得到该结果前，不声明 IPA 已构建。即使成功，`Feather-CI-no-profile.ipa` 也不是设备已授权可安装包。
4. 手工执行 [设备验收清单](README.md#validation-boundaries)：iOS 16.0 降级、16.1+ 锁屏/灵动岛、iOS 26 后台授予/拒绝/到期、只读提供者、低空间、崩溃重启、用户取消、正常系统安装与拒绝。使用自己的样本和受信任设备；不上传证书、私钥或个人数据。OTA 完成传输只表示已交给系统，不表示安装成功。
5. 性能结论必须带环境和对照：合成稀疏档案的逻辑字节、实际落盘量、进程峰值、并行/串行和真机明显不同。没有同机同档同设置的真实基线，不承诺加速倍数。
