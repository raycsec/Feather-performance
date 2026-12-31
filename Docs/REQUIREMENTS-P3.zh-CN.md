# Feather P3 增量需求 R31–R34

此表独立于 [P2基线](REQUIREMENTS-BASELINE.zh-CN.md) 和 [P2增量](REQUIREMENTS-P2.zh-CN.md)，不能修改前一代产品的历史验收结论。
| ID | 新的用户要求 | 本地证据 | 仍待验证 |
|---|---|---|---|
| R31 | Files 中直接选已解包 .app，持久导入 | 已接系统单选与受作用域保护的只读树、流式 CAS 和正式数据库；多层 Info/executable/受保护代码拒绝与快照回滚 | 真实 Apple Files/provider、通用设备产物、系统安装 |
| R32 | 仅一次引用外部目录，免入库、免重复解包 | 已接保留合法既有签名，或复核用户身份后在私有 COW 树签名；临时文件回退须明确授权，未使用硬链接 | APFS 实际 clone、设备签名/信任、启动与撤权/拔盘 |
| R33 | 看得见磁盘、速度、回收与回退 | 合成小包、实际跨卷、96 MiB 稠密与真实 20/30 GiB 稀疏全长 CAS/ZIP64 测量；成品 IPA 单独租约 | 不能用 Linux 稀疏/压缩收益代替 20.89 GB 实盘峰值、锁屏及系统安装；虚拟 OTA 另验 |
| R34 | 本地 OTA 一次性使用，不在 Feather 落地整份 IPA | 实验性、须明确打开。对实际原件或已签私有 COW 树创建有界 STORE/ZIP64 视图，系统普通 HTTP/HEAD/range/416，先封印、逐块验证读，再发送；源变/取消拒绝，不隐式转用磁盘。Linux 20 GiB + 123 B 稀疏全读耗时27.9 s，索引+单块2,883,936 B、额外归档文件0 B；真实 HTTP 标准客户端小包及分段/CRC/SHA通过。 | 非完整 20 GiB 的 HTTP 传输或设备安装；paired 仍需实体文件，跨卷重签可要求私有完整副本且必须授权，iOS 仍占安装所需空间。Vapor/TLS、签名授权、真机挂起/范围恢复另验。 |

详细结果、可复现命令与已知限制见 [P3 目录专项](P3-DIRECTORY.zh-CN.md)。

新增[5 GiB + 123 B 高熵实分配样本](../Tests/VirtualOTA/linux-dense5-full.json)：源实际占 5,368,717,312 B；封印全读 5.88 s，随后通过真实 loopback 两次完整读回：整份虚拟 ZIP 9.06 s，独立标准 ZIP 阅读器分 1,281 个范围分块读完并核 CRC/SHA 用 16.64 s。额外完整 IPA/ZIP 写盘为 0；索引及验证块 917,936 B，整个 Python/C 测试进程峰值 36,272 KiB。单次 Linux 测量，不是真机、Vapor/TLS、完整签安或 A/B；20/30 GiB 的实分配高熵资料仍待更大存储。

[独立审计（含 0555 只读根目录恢复复验）](P3-INDEPENDENT-0313bf3.zh-CN.md)。

新增设备目标门：[真实8af7229未签制品及源对照](build-evidence/8af7229-unsigned.json)已通过 iPhoneOS Release 编译、宿主/扩展/全部Mach-O/归档/编译多语言核验。该证据改变的是“有可测试设备包”，不改变真实手机/阅读源/签名信任与安装的未验收状态。
