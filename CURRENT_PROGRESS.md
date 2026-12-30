# Feather Performance · 当前进度

**阶段：已集成开发分支，实际 GitHub Linux 验收通过一次；正在等 macOS 编译。尚未发布正式 IPA。** 这不是对真机后台运行、iPhone 安装或所有待提交改动的验收。

- 上游：[claration/Feather](https://github.com/claration/Feather)，默认分支基线 `dcd33d8483120d6c59cf20add4993e9920c39226`；当时最新上游预制版 v2.10.1（`34fbda1`）。保留原项目及组件许可证。
- 开发：[独立 fork 功能分支](https://github.com/raycsec/Feather-performance/tree/work/performance-background)，持续分步提交。普通 WIP 不占用 Mac；只在标记 `[ci-ready]` 的功能分支提交运行完整 CI。
- [第一次正式运行](https://github.com/raycsec/Feather-performance/actions/runs/52808918520) 在 Linux 检出一处未处理系统返回值，未进入 Xcode。保留严格检查而修复。`7a4acac` 的[第二次正式运行](https://github.com/raycsec/Feather-performance/actions/runs/52809474250) 已通过 GitHub 实际 Linux portable 门，iOS/macOS 门待完成。后续新提交须再验。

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
