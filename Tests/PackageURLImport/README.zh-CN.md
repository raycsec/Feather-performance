# 从链接导入：入口、完整收件与真实应用

- 资料库的「从 URL 导入」接受直接指向下载内容的 HTTP/HTTPS 地址，可没有扩展名、可有签名查询、可由服务器重定向。首尾空白会修剪；GitHub 的 release 网页不是 IPA，不能替用户猜多个资产中的哪一个。请复制 **Assets → 对应 .ipa 的文件链接**，不要复制 release 页网址。普通 source App 的 GET/历史版本/版本更新也使用同一个系统下载服务。
- 自有外部链接可用 `feather://install/https://…` 或 `feather://install?url=…`（后一种按一个查询项编码）。一个正常冷启动最多暂存一次「显示确认」的内存意图，库打开失败时丢弃；用户须在前台确认才下载。下载/导入并不等于设备安装。不会将完整签名查询显示在确认弹窗或写入结果。
- 相同源条目的两个不同版本/地址不会仅因 UI 行相同而借用错误的在途任务。

## P8 基线实测

[完整机器可读记录](p8-public-linux.json)。真实公开 IMUNavigator 4.2.4 (424) release 的两条资产直链经 **无凭据的 Foundation URLSession → GitHub 302 → 官方资产域 200 → 在真正临时文件回调调用生产 DownloadInbox.receive/claim**；后台 daemon 的 Apple 存活行为没有在 Linux 上复现或假设。普通包收件 25,397,096 B，STORE 包 36,883,655 B；SHA 均与公开资产一致。两条用户公开的原文件也做了同样的原生路由对照。测试区没有写入应用的真实资料库，也没有使用任何真实身份。

| P8 同一源字节 | 生产直接读取 | 后续验证 |
|---|---|---|
| 普通 `IMUNavigator_Unsigned.ipa` | 15，已定义的兼容路径 | 生产保守 reader 正常提取 36,872,167 逻辑字节；随后真正 capture、validate、restore CAS，31 个文件与 ZIP 全量独立 SHA 一致。 |
| `IMUNavigator_Feather_STORE.ipa` | 1，完整指纹后旧直接读取器判断 invalidArchive | 文件途径与实际网络收件相同；这不是「网络没下载」的证据，不作为通过，不能靠忽略所有错误回退。 |
| release 网页 | 200 `text/html`，非包 | P8 的生产 Inbox 在 ZIP 头检查时即拒绝，未进入 direct import；其 HTML 内容大小随网页更新。 |

本区域的公开 HTTPS 成功不能说明任何 iPhone 网络均可用。用户截图显示进入了新导入阶段，单凭「0 bytes」不能反推出 HTTP 没收到字节；也不能推断用户必定粘贴了网页。

## 重复验证

本机可独立编译输入解析及反例：`swiftc -parse-as-library Feather/Backend/Transfers/PackageDownloadAddress.swift Tests/PackageURLImport/Addresses.swift -o /tmp/url-input-test && /tmp/url-input-test`。可运行 `python3 -B -m unittest discover -s Tests/PackageURLImport -p 'test_*.py'` 审核 case 计数、收据及原文件完整性门。

公共网络验收（可选；固定两份本项目系列公开且获准使用的包；不包含上传、签名、安装、个人材料）：
```sh
MINIZIP_DIR=/path/to/pinned/Zip/minizip sh Tests/PackageURLImport/native-tools.sh /new/work/tools
python3 -B Tests/PackageURLImport/public_witness.py --tools /new/work/tools --result /new/work/result.json
```
需要 Swift、C、zlib/OpenSSL（Linux）。`--originals /path/to/official-download-folder` 另用完全相同的两份官方原件对照；只打开预设文件。仅核旧源码已知回归时使用 `--expect-p8`，正式候选验收不允许该选项。回环 HTTP 的不同状态/断续另由 DownloadInbox 套件验证。公共资产无法访问或更换内容时会退出不通过；不记录签名重定向查询。

真实 Apple 补充门：现有 Intel Release P2 UI build 成功后运行 `python3 -B Tests/PackageURLImport/apple_ui.py --derived "$RUNNER_TEMP/feather-p2-ui/derived" --result "$RUNNER_TEMP/P9-public-URL.json"`。它创建自己的新 iOS 26.2 模拟器，重用同一已编译 Release；从资料库实际输入公开的普通及 STORE 直链，两案各有独立无旧数据的测试应用，观察导入、进程重启后的实际库行，再独立查询相同 SHA/大小的导入收据、存储封印、SQLite 行与实际还原的31个文件。两份 ZIP 归档不同但所有应用内容相同；未重置沙盒或仅看到相同 bundle ID 不能通过。一项失败不跳过另一项。通过标准为两个 XCTest 都无跳过、所有字节均核对，仍不证明实体 iPhone 或签名安装。仅上传匿名 JSON，不上传输入、模拟器容器或 XCResult。未执行真实 Apple 步骤前不得称其已通过。

### P9 窄修验证

以 `84968c8` 的 ZIP 兼容修复及 `2bb8810` 的原生证据修复重编实际 native 实现，把上面**已实际下载且校验通过的两份响应体**和两份 SHA 相同的本地原件重新输入：[逐项记录](p9-verified-public-bytes.json)。两包各两种来源均走经校验的 15→兼容解包，CAS 保存/验证/还原后，31 个文件全量逐字节 SHA 比对通过。此对照没有改变任何 IMU/Feather 实物，没有替代正式 iOS Release 的资料库界面与持久化验收。

在同一 P9 原生候选上还重新发起了两次独立公开 HTTPS 请求，各自从真实 URLSession 回调产生一张可领取的完整收件，再逐一做相同的 CAS / 还原校验。[两份新收件和逐字节还原结果](p9-fresh-public-linux.json)均为 302→200、与官方 SHA/长度一致、31/31 文件一致。先前一次独立的合成宿主探针无结构化输出；没有把那次算为通过。为避免命令行 FoundationNetworking 的异步 libcurl 退出竞态，采集器显式等待 URLSession 完成失效回调；此为测试宿主生命周期，不是 iOS 产品权限或传输策略修改。

P9 运行 52994685113 的正式 URL 报告（工件 18351756630，外层 ZIP SHA-256 `5bb49e953fa57f23d23a5945c5be08c84ba797f17121bb99b25fc13e4bbababd`）两案都是 `TimeoutExpired`，没有下载作业证据。该结果既未证明实际下载开始，也未证明 ZIP 解析失败。P10 改进观察器：各案独立创建、清理模拟器，避免首案安装/卸载影响次案；安装等待有独立有界预算；超时记录具体步骤并仅保留受控 XCTest 进度标签。成功仍须实际 UI 测试及重启后的原始收据、SQLite、CAS 还原证据全部满足，清理失败也不能通过。Linux 中只验证了观察器判定逻辑，尚未产生新的真实 Apple 通过记录。
