# 算了什么，又没算什么

[原始八对](linux-verified-roundtrip.json)；[事先固化协议](PROTOCOL.md)。比较 cfa3fc1 与 66c05fe，同一哈希的真实密集合成 ZIP（90,088,211 字节、70 个普通成员、137,367,259 逻辑字节），两边均走 direct CAS。每轮空 CAS、不同原生进程；OS 页缓存不清空，基线/候选顺序交错。候选显式注入 4 个可用 worker（不是云 Linux 获得了手机内存授权）。八次每一对都运行同一套 ZIP 目录/CRC/SHA-256/大小/权限独立核验。不能把 Linux 主机当作 A19 Pro，不能把指定墙钟数据当作最终设备安装速度。

| 中位数，另注明 P95 | 基线 | 候选 |
|---|---:|---:|
| 整个本地归档数据通路，秒 | 6.396 | 3.701 |
| 同口径 P95（8 轮 nearest-rank，非 SLA），秒 | 6.969 | 4.804 |
| 整个通路 CPU，秒（含采样器） | 7.404 | 5.463 |
| 指纹 + 冷入库，秒 | 1.723 | 1.539 |
| 直接从快照导出 IPA，秒 | 4.023 | 1.504 |
| 独立 Python 复验，秒 | 0.496 | 0.560 |
| 导出 native 峰值 RSS，KiB | 6,462 | 10,714 |
| 冷入库 native 峰值 RSS，KiB | 6,052 | 6,232 |
| 工作目录峰值，字节（不含输入） | 179,548,160 | 176,992,256 |
| 输出 IPA，字节 | 90,118,561 | 87,562,637 |

同输入的完整本地通路吞吐 **1.728 倍（+72.8%）**，耗时 **−42.1%**。满足这项固定数据通路吞吐提高 50% 的口径，不满足耗时减半；不包括 UI、网络、签名、系统安装和设备用户确认，**不代表整台手机上的使用全程提高了 50%**。内存上升是并行缓冲的成本；不能将体积下降外推给任意输入，也没有峰值 RSS 下降的宣称。独立复验在这次对比中变慢，未隐藏该阶段。

只放宽有充分资源的通路，不能简单把 A19 型号名等同于空闲资源。前台、核数、可用内存和温控限制由 `FeatherMemoryBudget` 推导，忙时用同一有界 FIFO 控制并行提取/导出。ZIP 默认选择仅作用于 `adaptive`；强制压缩档和低预算保留串行。每次最多六个工作缓冲，固定片段、在有序创建 ZIP 时合并 CRC，只有验证/同步完成才发布目标。小成员不进池；实际门槛是单个成员至少 512 KiB。若本机系统 libz 已经使用 SIMD/CRC 等加速，或自测失败/样本收益不稳定，不强行另用 ARM 指令。iPhoneOS 通用构建并不能证明实际选择哪个 backend。

可复现：准备协议要求的两个 clean worktree 和已核散列的 MiniZip 2.1.2，再运行：

```sh
python3 -B Tests/Performance2/measure.py --baseline /path/to/base --candidate /path/to/candidate \
  --minizip /path/to/Zip/minizip --work /path/to/bounded-empty-work --out result.json \
  --pairs 8 --groups 16 --workers 4
python3 -B Tests/Performance2/test_fragments.py
```

参考依据：[zlib 手册](https://zlib.net/manual.html)的 Z_SYNC_FLUSH 和流边界，[pigz 设计](https://zlib.net/pigz/pigz.pdf)的有序独立片段思路。实现保留标准 ZIP/Deflate，未引入新包格式或新外部运行时；没有用历史对照的稀疏数据代替这里的密集文件。


附：原生 C＋同一 MiniZip 的实际四路 ZIP64 测试使用 4,295,032,833 字节合成稀疏成员。独立读取到末尾，通过标准 ZIP CRC 和与原逻辑全长字节的 SHA-256 对比；唯一对象负载 1,048,584 B，IPA 19,071,761 B。此处不是稠密游戏安装苛刻场景；可用 FEATHER_LARGE_SNAPSHOT_TEST=1 bash Tests/SnapshotIPA/run.sh 复现。较小的集成故障测试覆盖 1/2/4/6（以及超上限截断）、错代、取消、低空间、对象破坏和已有目标不覆盖。