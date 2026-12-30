# 存储设计：什么时候值得多读一遍，什么时候不值得

结论：**对外导出仍用标准 IPA；内部用可验证、可恢复的对象或共享数据块；不要把两条路线混成同一种去重。** 旧包与新包“看起来是同一个 app”不是复用依据。要比较保存、安装和导出的实际账本，而非只看某个进度条的速度。

## 技术依据与生产对照

| 权威资料 | 在 Feather 中的应用 | 不能据此推出 |
| --- | --- | --- |
| [Apple：APFS 特性 / Clones](https://developer.apple.com/library/archive/documentation/FileManagement/Conceptual/APFS_Guide/Features/Features.html)、[WWDC19：Optimizing Storage in Your App](https://developer.apple.com/videos/play/wwdc2019/419/) | 在已完成、未发布的 staging 中，`BundleExtentStore.swift` + `BundleExtents.c` 先选择一个候选，建立独立 clone，核验实际字节、模式和受支持的元数据，再替换。不支持 clone、元数据不能安全还原或空间不足就保留原文件。单独 inode 可独立修改/删除；这是复用文件系统块，不是把一份可写文件硬链接给两个版本。 | 逻辑新文件尺寸、`st_blocks` 总和、clone 次数都不是 APFS 唯一占用/释放字节；同时删除多个引用者之前，释放量甚至可能为零。 |
| [OCI Image Spec v1.1.1：Content Descriptors](https://specs.opencontainers.org/image-spec/descriptor/?v=v1.1.1)、[Git 官方：Git Objects](https://git-scm.com/book/en/v2/Git-Internals-Git-Objects) | 内容身份、声明长度与“某个用户版本是否引用它”分开。私有 `FeatherSnapshot.c` 的设计是**以原始内容为身份的对象** + 每个版本的 manifest；物理表示不改变身份（例如后续独立 `FSSnapshotCodec.h` 的可选有界 zlib 表示）；反向恢复到私有 staging，再签/导出，展示投影不是真实 payload。公开预览 `PublicPreviewCache.swift` 则用私有 refs、摘要和重新读取核验，Files 中的文件名不是所有权。 | 官方规范并不要求本项目成为 OCI/Git 格式，内容摘要不等于 iOS 签名或设备授权。不要跨用户、跨隐私边界建立公共对象库。 |
| [Borg 1.4：Data structures and file formats](https://borgbackup.readthedocs.io/en/stable/internals/data-structures.html) | 指纹分块、跨版本复用与垃圾回收是三类成本。私有 snapshot 源码采用固定 1 MiB 块和有界同长差异 spans；全对象更便宜，就不存跨度描述。以对象/重建数据的实际内容复核，不按签名前后文件名决定“相同”。 | 不照搬全盘内容定义分块、全局滚动扫描、无界 delta 链。插入偏移造成块边界变化时，当前实现可能多存；这是节约 CPU、索引内存与恢复复杂度的代价。 |
| [PKWARE APPNOTE：§4.4.5 / §4.5.3，ZIP64](https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT)、[Apple Compression：zlib](https://developer.apple.com/documentation/compression/compression_zlib) | ZIP 压缩方法按**成员**记录：STORE=0，DEFLATE=8；ZIP64 解决长度、位置和计数，不会减少文件的实际字节。`FARWriteIPA` 保留层级、字节与可执行位。平台 Compression 的 zlib 编码档位固定，并非现有 0、1、默认、9 的无损替代接口。 | 不把 LZFSE 或其他专用数据流改后缀伪装成通用兼容 IPA。不因文件名是 .png 就假设内容真是 PNG，容器内有些数据仍可压缩。 |
| [Apple：os_proc_available_memory](https://developer.apple.com/documentation/os/os_proc_available_memory)、[WWDC22：Profile and optimize your game's memory](https://developer.apple.com/videos/play/wwdc2022/10106/) | `FeatherMemoryBudget.h/.swift` 在准入/分配时读**本进程**可用余量；不知道、低电、热或内存警告窗口走 1 lane / 64 KiB，否则达到本项目 512 MiB 门槛、至少两核才启用 2 lane / 256 KiB。读取结果不长期缓存。 | 512 MiB 是项目策略，不是 Apple 保证；不能按物理 RAM 或宣称的 entitlement 占满内存。临时 Linux 子进程 VmHWM ≠ iPhone 整体内存 footprint。 |

**路径与恢复边界。** 源树、签名后 staging、长期版本、临时导出 IPA 是不同对象。真实签名可能同时修改可执行文件、Info.plist、嵌套扩展和资源封印；不能仅备份签名字节。私有对象仓库的提交顺序应先完整写对象/manifest、校验、发布引用，再切应用 metadata；恢复与 GC 只能根据存活引用。公开预览的两个分类可引用同一个经过核验的图片：清一个分类不删另一个仍需的对象；正在生成的分类不清。Files 外部替换/删除只导致 miss，新/未知文件不能当垃圾删除。密钥、配对、未清洗媒体、下载 URL 均不属于公开预览。基准不读取用户库或个人文件。

## 非稀疏导出 A/B：已经压缩的内容是否再压一次？

在云 Linux 6.18.64 x86_64 上，C 编译 `-O2`、固定 Zip 2.1.2 MiniZip：素材由脚本从零生成，12 个有效的 512×512 RGB PNG（PNG 的 IDAT 已实际用 zlib 压缩），12 个带变化字段的 JSONL，以及两份虚构 app 布局元数据；没有真实 APP 或可运行载荷。26 个普通文件，逻辑 **18,794,452 B**，file blocks 合计 **18,857,984 B**，其中 PNG **9,447,024 B**。与极易压缩的全零填充/稀疏 ZIP64 上限测试不同。相同数据、交错顺序、每组选项三次；每次由独立 ZIP 解码器读取各成员并比较原始 SHA-256。未丢弃页缓存，未隔离其他任务、未测能耗。下列为三次中位数，不是跨设备速度承诺。

| 写入策略 | 墙钟 s | CPU s (user+sys) | 进程 VmHWM KiB | IPA 字节 | 输出阶段采样峰值/完成后块占用 B |
| --- | ---: | ---: | ---: | ---: | ---: |
| 原生 STORE 全包 | 0.0759 | 0.071297 | 1152 | 18,798,242 | 18,800,640 / 18,800,640 |
| 原生 DEFLATE 1 全包 | 0.5563 | 0.555375 | 1432 | 10,758,506 | 10,760,192 / 10,760,192 |
| 原生 DEFLATE 默认全包 | 0.4631 | 0.460637 | 1408 | 10,559,067 | 10,559,488 / 10,559,488 |
| 原生 DEFLATE 9 全包 | 0.9735 | 0.967105 | 1408 | 10,545,069 | 10,547,200 / 10,547,200 |
| **实验**：仅这批已知真实 PNG 用 STORE，其余 DEFLATE 1 | 0.0841 | 0.081959 | 1408 | 10,755,626 | 10,756,096 / 10,756,096 |

最后一行是对同一生产原生 writer 的**临时对照副本**，只改变成员的压缩方法选择；不是 Python 写包的计时，也不是已验证的产品默认。所有 15 个输出均还原且逐成员摘要相同。完成后仅额外保留一个输出；表中不含保持不动的源树、目录元数据/系统页缓存、benchmark 工具链。抽样间隔 5 ms，不能声称瞬时物理峰值恰好等于结果文件；临时写入阶段和发布目录硬链接按设备/inode 只计一次。多版本 CAS 落盘与导出临时包不可混算。

**选择。** 这份数据无需对真实 PNG 再次 DEFLATE：相比“全 1”，只少了 2,880 个 ZIP 字节，却省掉大量 CPU；而把文本也 STORE 会把输出提高约 8 MB。慢速网络、长期保留或很小的存储余量时，可花 CPU 换更小文件。这个小夹具上“默认”甚至比“1”墙钟短，说明不能凭一次档位排序承诺普适性能。若启用 Adaptive，应有独立第五项，不改已有用户保存的四个档位；只对少量字节能识别的格式选择 STORE，其他用 DEFLATE 1。不要全文件预压再猜，也不改变 ZIP 的字节级还原与签名语义。生产策略以最终源代码和对应回归为准。

## 验收，而不是猜测

1. **压缩正确性**：真格式换后缀、假 .png、超短/空文件；0/1/默认/9 和 Adaptive 的 ZIP 方法分别核验。解包后逐成员比较，再在 macOS 验真实主包和扩展的 codesign。上面 synthetic 数据不证明手机安装。
2. **持久空间**：分别报数据逻辑总量、独有对象、元数据/索引、可见源树及临时工作区、最终导出物；APFS 另记录可用空间变化/私有块，按相同版本组合删除和修改后复测。不要把两个分类的同一 blob 重复相加。
3. **热复用**：`Tests/PreviewCache/run.sh` 用真实生产 actor 核对同 key 命中不再运行 render、两个分类同字节只留一份、失效后重建、活跃租约拒绝清理、外部替换保护及两种崩溃窗口幂等。预览缓存不是任意 IPA 导出缓存；没有存活版本身份和策略/编码器版本组合键，就不要缓存成品包。保持成品仅省下一次打包，代价是长期额外占用接近整份 IPA，文件一旦有变化必须失效。
4. **并发与恢复**：`Tests/ArchiveIO/run.sh` 的多线程、CRC/取消/空间预检；`Tests/Storage/test_extent_store.py` 比对签名树/COW 隔离；私有 snapshot 的删除/GC 应单独跑其生产 harness 并在缺对象/坏 manifest/掉电、ENOSPC 后验证旧版本可恢复。只有已执行的测试可计入结论。
5. **Apple 侧门槛**：`[ci-ready]` 或指定分支手动调度仅是触发条件；核对仓库、head SHA、job 结论与 artifact，不能把 workflow YAML、Linux 编译或提交文字当作 Xcode 成功。iOS 真机仍需在自己帐号/设备上测试 APFS、授权 profile、安装/取消、后台到期并用 Instruments 测 footprint 与能耗。无证据时明确写「未验证」。

### 复现上述对照

使用自有 checkout 与已经解析的 Zip 2.1.2 的 `Zip/minizip` 目录；脚本核验源文件摘要，不联网、不读取用户 IPA。安装 Python 3.9+、C 编译器、zlib 与系统头文件，保留至少 150 MiB 空间。

```sh
python3 Tests/StorageAnalysis/export_bench.py --minizip /absolute/Zip/Zip/minizip > export-comparison.json
```

默认测实际生产 Adaptive（`-2`）；要复现上表较早的**实验**，加 `--baseline-experiment --source-root /path/to/bc2d07f-worktree`，只在临时目录中为已知 PNG 创建对照 writer，从不修改 checkout。早先测量的 writer 源文件 SHA-256 为 `eefc80387b1a4b440cb5995f732fe710a603e2801d03683e393be1f6fd099305`；记录源码和系统，避免把两个不同版本/主机关联成精确可重复的秒数。

第二次在恢复后的独立 Linux 工作区用上述脚本又跑 15 次（[逐次原始 JSON](../Tests/StorageAnalysis/native-export-linux.json)）。26 个输入总量和五种 IPA 的输出字节数与上表一致；墙钟、CPU 与 VmHWM 并不完全相同。两轮合计 30 次逐成员独立还原；仍不是生产 Adaptive 或 iPhone 的速度数据。

### 真实 Files 预览热路径

使用 Swift 6.1.2 的 `-O` 构建生产 `PublicPreviewCache` actor 与其 C 文件接口。以同一批 **12 张不同 PNG** 运行三次独立空目录：首次建 12 件、另一分类添加相同内容的 12 个引用、第一分类热命中、重启 actor 并热命中。每阶段均与源图片比较实际输出，热路径若调用 render 就直接令测试失败。云 Linux 墙钟中位数依次为 **0.088 / 0.073 / 0.042 / 0.032 秒**。第二分类不会抹除读文件和完整性核验的成本，但没有再落一套 PNG：两类 24 个 refs 仍只保留 12 个 blob（逻辑 9,447,024 B，已分配 9,486,336 B；不含私有索引和目录）。只清一类还剩 12 个，清掉第二类为 0，三轮一致。

复现：`bash Tests/StorageAnalysis/preview_bench.sh`；[逐次 JSON](../Tests/StorageAnalysis/preview-linux.json)。这测的是已生成、无元数据的 PNG 搬运/命中，**没有** UIKit 解码、重采样，也没有清 OS 页缓存。计时含结果字节比较，不含导入素材/工具链；不要把其倍率套用到完整 UI、缓存其他数据或测得的 iPhone 能耗。

## 生产 Adaptive：目录与 CAS 直出分别实测

`34fb837` / `cdfe50a` 已将有界头部判断接入目录写出及快照写出（不是上表的实验实现）。`-2` 新选项只改变每个 ZIP 成员使用 STORE 还是 DEFLATE 1；现有四种显式选择保留。识别已知格式头是压缩成本提示，不是媒体真实性验证；错误提示最多影响大小/耗时，不能改变解包字节。只有 CAS 路径预先捕获一次；下面计时**不含捕获**，真实 `FARWriteSnapshotIPA` 持读租约、直接写临时目标并在校验成功后发布，没有物化一棵临时 .app。目录路径使用实际 `FARWriteIPA`。两种情况下都以独立 ZIP 解码器验证 26 个成员、方法与源 SHA-256；不同 ZIP 容器字节数并不表示 payload 不同。

| 写出路径 | 档位 | 墙钟 s | CPU s | 进程 VmHWM KiB | IPA B | 输出采样峰值/最终分配 B（本轮二者相同） |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 目录 | STORE | 0.0769 | 0.071246 | 1036 | 18,798,242 | 18,800,640 |
| 目录 | 1 | 0.5158 | 0.513885 | 1432 | 10,758,506 | 10,760,192 |
| 目录 | 默认 | 0.6588 | 0.649038 | 1444 | 10,559,067 | 10,559,488 |
| 目录 | 9 | 1.2013 | 1.187830 | 1464 | 10,545,069 | 10,547,200 |
| 目录 | Adaptive | 0.1043 | 0.091086 | 1428 | 10,755,626 | 10,756,096 |
| 快照直出 | STORE | 0.0813 | 0.078390 | 3968 | 18,798,728 | 18,800,640 |
| 快照直出 | 1 | 0.4199 | 0.416472 | 4352 | 10,758,992 | 10,760,192 |
| 快照直出 | 默认 | 0.6983 | 0.690908 | 4352 | 10,559,553 | 10,563,584 |
| 快照直出 | 9 | 1.2798 | 1.276690 | 4352 | 10,545,555 | 10,547,200 |
| 快照直出 | Adaptive | 0.2344 | 0.229688 | 4352 | 10,756,112 | 10,760,192 |

每档三次、交错顺序、普通（非稀疏）18,794,452 B 输入。直接导出并非所有 CPU 路径都比读普通目录快：快照还对对象/字节流做核验；节省的是完整中间副本和长期重复版本。表中容量不含已存在的输入树与 CAS，不用来推断“实际释放了某某 MB”。[目录版本原始数据](../Tests/StorageAnalysis/production-directory-linux.json)、[快照直出原始数据](../Tests/StorageAnalysis/production-snapshot-linux.json)。在两种 writer 上另各跑五个档位，共 10 个输出：12 张真 PNG 改成 `.opaque`，12 份 JSONL 冒用 `.png`。真实 Adaptive 仍对前者 STORE、后者 DEFLATE，每个成员摘要一致（[逐次数据](../Tests/StorageAnalysis/production-misnamed-linux.json)）。这不是 iOS SDK 构建或手机测量。

```sh
python3 Tests/StorageAnalysis/export_bench.py --adaptive-value -2 --minizip /absolute/Zip/Zip/minizip
python3 Tests/StorageAnalysis/export_bench.py --cas --adaptive-value -2 --minizip /absolute/Zip/Zip/minizip
# 在以上任意一路增加 --disguise-extensions --repetitions 1，重做后缀反例
```
