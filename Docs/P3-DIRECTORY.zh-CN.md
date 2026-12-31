# 已解包应用目录：持久导入与仅用一次
候选基线 `09c812a`，与 P2 的归档、CI、产物分别验收。用户示例中的 **20.89 GB 是界面所示的输入大小**；未访问该包、实际商业内容、用户证书或其他私人文件。只创建不可运行的自有小型 fixture 和合成数据。默认采用可落地的成品 IPA；另有默认关闭的[仅本地 OTA 虚拟 ZIP 路径](EXPERIMENTAL-VIRTUAL-OTA.md)，独立验收。

## 在 Files 选择一次
资料库 ➝ “+” ➝ “文件”中的 App 文件夹；单选 `.app` 包或含**唯一直接** `.app` 子项的目录（可选 `Payload`）。不递归猜选，也不把旧多选 IPA/ZIP 选择器改为目录授权。原生 picker 用 applicationBundle/package/folder，打开原位置，不要求复制。“忘记选择”只清除本地暂时的授权；不会删除文件。这一会话的最小书签**不写磁盘**，退出或重启需重选。

选择时检查，通过后释放资源。在明确按下导入或安装按钮时重新解析书签、重新取得作用域和 `NSFileCoordinator` 读租约，再核对根位置、逐项相对路径及原生身份元数据。过期、撤权、改名/移动或观测到修改即停止并需重选；不自动改用别的目录、持久备份或身份。工作中的 Files/provider 配合、挂载稳定性和 OS 撤权时机不是程序能保证的。卸载卷、删除或不配合协调的写者不等价于不可变的文件系统快照。

## 数据、权限与空间
| 选择 | Feather 读取/写入 | 完成后 |
|---|---|---|
| 导入资料库 | 文件描述符直接喂给分块 CAS；每块核验，重复内容复用。仅新增未复用的数据、清单、有限预览与数据库条目。无输入 IPA、ZIP 解包、整树复制。 | 资料库能脱离源目录；重复导入仍有独立条目与清单。沿用资料库已有“免重签候选/重新签名”流程。 |
| 仅用一次：保留既有签名 | 只读原始资料，结构检测仅表明“候选”。此核心版为传输创建任务私有 ZIP64 IPA，不入 CAS，不创建常规导入条目、也不复制整个可写目录。 | 配对/本地 OTA 使用稳定的本地成品。本地 IPA 生命周期独立于界面；配对结束、失败或 OTA 范围租约到期后回收。产物就绪≠交付系统≠系统安装成功≠可启动。 |
| 仅用一次：用我的身份签名 | 用户选择本人合法的身份及可用 profile；遵循正常的权限复核和同一材料绑定，确认后方可签名。在独立私有目录上逐文件尝试同卷 COW；成功的 clone 与复制的**逻辑字节**分别显示。不使用可写硬链接。 | 可执行文件嵌入签名、CodeResources、profile 及嵌套签名等真实改动由正常签名器写入私有树；不是把签名单独存旁车。逐成员从结果写 IPA，随后移除工作树；传输租约结束后移除 IPA。不会隐式新增“已签名”条目。 |
| 仅用一次：开启实验性本地 OTA | 现有签名原件只读，或仅使用已在独立树完成签名的结果；全长预读生成 CRC 与分块 SHA-256，按 HTTP Range 合成 STORE/ZIP64 字节，不额外写完整 IPA。 | 原件参与读取时必须保持连接；已签 COW 树保留到最后一个读操作结束。验证失败不发送失败块，不默默改用整包复制。配对模式不提供此选项。 |

COW 不等于零空间：目录、元数据、改写的代码页、新增封印和传输成品都可能占空间。跨卷/不支持 clone，默认不允许非零文件内容全拷。**只有用户先打开完整临时复制开关**才可在预算内退回普通复制；克隆失败并不代表可以偷偷写满卷。签名前对可执行文件重写留量，最终 IPA 在逐次真实输出时保留 64 MiB；压缩率不可预知，可能中途报空间不足并清理，不能承诺 20.89 GB 的最小固定可用空间。默认（物化）OTA 使用可固定的真实 IPA 文件描述符，配对安装接口需要本地文件；iOS 安装/提供商下载与水合的空间均独立于 Feather 的空间。只读表示 Feather 不向源写数据、标志或权限；文件系统自身可能更新读取时间。

仅接受可安全表示的布局；目前限制包括单根、64 层、100,000 项、有界路径/内存、可读目录与普通文件，拒绝软/硬链接、跨设备子树、别名冲突、控制字符和本阶段不能安全保留的元数据。**仅在冻结 P3（12b2f68）**，内部成员名限可移植 ASCII。P4 已实现[跨 CAS/ZIP 的受支持 Unicode 原名](../Tests/PortablePath/README.md)，保留既有字节、明确拒绝冲突；并非所有字节或字符都可接受。显式检查主/嵌套 app、appex、framework、可执行 bundle/plugin、dylib 的 Info、相对 executable 和支持的现代薄 arm64 头；不做架构切片/转换。资源包可无可执行文件。受保护或加密的 Mach-O、含保护标记目录和未知/歧义格式安全拒绝；例如以 FAT magic 开头的其他格式可能被拒绝，而不盲猜放行。没有绕过 DRM、签名、系统权限或自签安装检查。

## 已执行的主机证据
- 原生安全目录、真实跨卷、取消和源突变：`Tests/ExternalAppTree/run.sh`、`Tests/P3DirectoryReview`。宿主文件系统 FICLONE 不可用；23 B 跨卷，22 B 预算拒绝且没有输出，23 B 显式预算全量成功。源码包含 Darwin fclonefileat，但**没有 APFS 克隆成功实测**。
- [三次密集测试记录](../Tests/DirectoryMetrics/linux-dense.json)：只读源 100,862,896 B（96 MiB 自造密集资源，其中 32 MiB 为确定重复），成员 SHA-256 和 inode、权限、链接数、修改/状态变化时间前后一致。中位数：扫描 0.23 ms，直接写 IPA 2.534 s（38.0 MiB/s），独立逐成员读回约 0.148 s；冷 CAS 0.180 s、重复 CAS 0.227 s。直接落地 IPA 为 100,701,047 B；工作目录的采样分配块峰值为 100,704,256 B，冷 CAS 为 67,162,112 B，重复后整个 CAS 为 67,182,592 B，但第二次新增对象表示为 0。5 ms 采样、按 inode 去重的 st_blocks，不是 APFS 独占/系统全局峰值；三次同主机不是普适性能承诺。仅对普通文件关闭读回并删除输出的测试，不是设备传输租约实测。
- [20/30 GiB 稀疏 CAS](../Tests/Snapshots/test_external_app_capture.py)：全长读 21,474,836,865 B / 32,212,255,105 B；增强计量轮 28.924 s / 45.597 s。源稀疏文件实际分配 4,096 B；入库新增对象表示 1,048,964 B / 0，CAS 末态累计分配 2,220,032 B / 3,952,640 B。主机测试进程跨测试峰值 RSS 20,987,904 B，不是手机和单阶段峰值。
- [一次性 ZIP64](../Tests/P3DirectoryReview/test_direct_package.py)：对 20/30 GiB 零洞、嵌套头/尾标记，实际流式读取全部逻辑源、压缩，再独立解压到 EOF 验证 ZIP CRC。[独立增强计量轮](../Tests/P3DirectoryReview/HOST-EVIDENCE.md)：21,475,035,977 B ➝ 93,715,665 B（末态分配 93,716,480 B），46.547 s；32,212,454,217 B ➝ 140,570,093 B（末态分配 140,570,624 B），59.288 s。另有取消后无 .partial/成品、源突变拒绝发布、空间不足和签名后 staged 权限不泄漏到 ZIP 的测试。极可压缩的稀疏数据不代表稠密游戏、手机网速或签名安装时间。
- `Tests/ExternalAppPicker/test_program.py` 验证受支持的自造头、错误/受保护头拒绝；`Tests/ExternalAppWords/test_catalog.py` 验证32 条 ×16 种语言（含英语）。资料库旧 IPA/ZIP 行为与历史证据不改写。
- 原生 UI 和 Activity 使用普通 Job 进度：有分母的读取/打包/签名资源/已发字节才产生百分比；外部来源协调、等待用户、系统最终裁定没有可伪造的分母。系统后台配额可不给或被撤回；不重放签名确认，不持久恢复一次性书签，不主张锁屏后必能继续完成。

**虚拟路径单独验证：** [独立标准 HTTP/ZIP 测试和原始计量口径](../Tests/VirtualOTA/README.md)。Linux 上对 20 GiB + 123 字节稀疏成员全长预读约 27.90 秒；C 索引及验证缓冲 2,883,936 字节，未写完整 IPA。标准客户端对小包的完整 CRC/SHA 与大包的多个 64 位 Range 均通过；不等于 20 GiB 全量 HTTP 传输、Vapor/TLS、APFS 或 iOS 系统安装通过。若源或平台不支持，关闭该开关后重新选择创建实体临时 IPA。系统接收/安装仍需额外空间。

## 复现与剩余验收
在仓库根运行（MiniZip 必须是核过 SHA 的既有依赖，不要拿实际商业包作 fixture）：
```sh
bash Tests/ExternalAppTree/run.sh
python3 -B Tests/ExternalAppWords/test_catalog.py
python3 -B Tests/ExternalAppPicker/test_program.py
(cd Tests/P3DirectoryReview && MINIZIP_DIR=/path/to/Zip/minizip FEATHER_P3_FULL_SPARSE=1 python3 -B -m unittest -v)
(cd Tests/Snapshots && FEATHER_DIRECTORY_LARGE=1 python3 -B -m unittest -v test_external_app_capture)
MINIZIP_DIR=/path/to/Zip/minizip python3 -B Tests/DirectoryMetrics/measure.py
```
在有 Xcode 的机器运行 `bash Tests/ExternalAppPicker/test_macos.sh`（真实 Swift/C 程序接线测试），再编译**此候选**的通用未签设备产物并核主包/扩展 ID、签名状态、哈希。这些 Apple 构建与真机均未在本主机执行，本节点未触发任何 CI。
1. 用 [自有探针源码](../Tests/DeviceAcceptance/probe.m) 在可信 Mac 编译合法薄 arm64 测试 app，创建正确 Info/plist、版本、嵌套目标与适配的本人 profile。仅在设备上由所有者按系统授权操作；不要把测试的无效 header 当可安装程序。
2. 用本地 Files、外部只读盘与提供商分别测试直接点包及选父目录，手工再测空、多包、移动、撤权、拔盘、取消、重启、锁屏/后台回前台、有限剩余空间。监控 Feather 私有空间、提供商水合、系统安装空间三项，记录真实峰值；确认没有原件写操作、没有多余持久记录，核日志无书签/绝对路径/材料。
3. 对仅一次已签/自有重签路径分别测不同卷、有/无完整复制授权，记录实际 cloned/copy counters、Mach-O 与资源改动、成品尺寸、清理和设备安装接受/拒绝；单独确认应用启动、功能完整性。复核活动、0.1% 字节阶段、16 语种与辅助功能。无真机不宣称这些通过。

Apple 的 [Files 目录授权/书签说明](https://developer.apple.com/documentation/uikit/providing-access-to-directories) 与 [applicationBundle 类型](https://developer.apple.com/documentation/uniformtypeidentifiers/uttype-swift.struct/applicationbundle) 是系统接口依据，不等于本候选的真机验证。

本次新增需求编号另见[独立 P3 矩阵](REQUIREMENTS-P3.zh-CN.md)，不修改已冻结的历史基线。


如果提供商把真实 .app 列为可用“打开方式”，Feather 仅注册系统 application-bundle 类型的**备选查看器**并声明支持就地打开。收到文件 URL 后显示与内置选择器相同的只读审查；不自动保存、签名、安装，也不声明拥有所有普通文件夹。不是所有提供商都能就地提供 .app 或显示该菜单；这时请从应用内选择 .app 或其唯一父目录。提供商/系统可能自行同步或暂存，物理空间不能由 Feather 保证。

新增[5 GiB + 123 B 高熵实分配样本](../Tests/VirtualOTA/linux-dense5-full.json)：源实际占 5,368,717,312 B；封印全读 5.88 s，随后通过真实 loopback 两次完整读回：整份虚拟 ZIP 9.06 s，独立标准 ZIP 阅读器分 1,281 个范围分块读完并核 CRC/SHA 用 16.64 s。额外完整 IPA/ZIP 写盘为 0；索引及验证块 917,936 B，整个 Python/C 测试进程峰值 36,272 KiB。单次 Linux 测量，不是真机、Vapor/TLS、完整签安或 A/B；20/30 GiB 的实分配高熵资料仍待更大存储。

父目录作为来源时，旁边普通文件增删不会让完整应用误报变化：会在可取消的有界扫描中重新核对原根还是唯一的应用。选择的应用本身、访问模式或唯一性变化仍拒绝；不得把对单独文件名的支持说成兼容所有 Unicode 名称。两种安装表示均先检查嵌套签名候选结构，不以 OS 结果以外的信息宣称安装成功。
