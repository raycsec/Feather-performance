# 下载了多少与导入了多少 / HTTP receipt versus import progress

“Download Failed · 0 bytes”不能单凭截图确定当时手机没下载到文件。P8 用同一个任务 ID 串起 URLSession 下载、原包指纹和导入重放；计数是**阶段内**的，转换时清零，原阶段字节数不单独显示在终态。若确实从下载收件进入“直接导入资料库”，它必须先收到大小至少 22 字节、开头是 PK 03 04 的普通文件，并符合可核的 HTTP 长度/范围。传输声明完整**不是** ZIP 内容有效。

P9 把 DownloadInbox 实测的收件长度与同一下载任务的 generation 绑定，分别在任务详情和恢复/终止日志保留“Received package bytes”。有采样就把重放计数放在该阶段名称后；无分母不填百分比，不拿原包大小当解压分母。旧记录没有收件长度就不回填。若底层确知 ZIP 失败位置，还显示记录类别、真实 64 位绝对偏移；底层没提供就不猜。安全相对成员名只在即时错误与本机详细日志保留，默认分享与任务持久日志不存文件名。

## 两个不可混淆的原件

两份包皆为公开 **IMUNavigator 4.2.4 (424)** 未签名原件；仅读取、收件、校验内容，未修改或执行二进制，未使用个人证书。

| 输入 | 字节 | SHA-256 |
|---|---:|---|
| IMUNavigator_Feather_STORE.ipa | 36,883,655 | 837b900c50d5a156c26153fa8a5e80fecc8d43d1ababf0096a91f75fe9325693 |
| IMUNavigator_Unsigned.ipa | 25,397,096 | b51195c466dcf541296588f90c1ceb680414fb6404c02a23e83ed3e562a70115 |

- [P8 对照](p8-official424-transport.json)：本地原件、200、302、307、无 Content-Length、HTTP/1.1 chunked、显式 Range: bytes=0- 后完整 206 及误标 text/html 的真实 ZIP 取到相同原字节，独立流式 SHA 匹配。P8 对 STORE 指纹已全读，重放前返回 FAR_INVALID_ARCHIVE（1），不是下载 0 字节。普通包返回 FAR_STREAM_FALLBACK（15）后，通过同一生产 fd 解包（0）；47 个条目均经标准 ZIP CRC 工具检查，31 个普通文件逐一复核实际解出字节。
- [P9 对照](p9-official424-transport.json)：同源同路，两包均为 15 → 0。错标 text/html 的合法 ZIP 仍通过；明确的 HTML 文档（合成 89B）在收件前就被拒，只有非包、声明为 HTML 且实有 HTML 文档头才提示直链。非 HTML 且非 ZIP 却标签为 HTML 的对照不误报为网页。真实 HTTP 成功但缺少最后 22 字节的 PK 对照按所声明的长度收件，仍由 ZIP 检查拒绝，与网络未完成不同。
- **未验证**：用户当时选了哪个 URL、真实服务器的数据、iOS 系统 Files UI、背景守护与设备安装。读取本地原件后与已收件落盘副本比较；测试用 Linux 真实临时 Foundation URLSession，不冒充 iOS background session。另有独立的 Files 与 iOS URL 界面门。

## 复跑 / Reproduction

Swift, C, Python ≥3.11, zlib, pinned MiniZip, and OpenSSL development headers on Linux. Does not fetch dependencies or use any real account. Inputs are read-only, shadow libraries/inbox files are removed after each case.

    export MINIZIP_DIR=/local/pinned/Zip/minizip
    bash Tests/TransferArchiveEvidence/run.sh /tmp/fresh-report.json
    bash Tests/TransferArchiveEvidence/run.sh /tmp/fresh-owned-report.json /path/to/one.ipa /path/to/two.ipa

With no package argument, the script builds its own inert ZIP and requires successful capture or staging plus independent file verification. For a historical comparison set both ARCHIVE_SOURCE_ROOT and TRANSFER_SOURCE_ROOT to the explicitly selected checkout(s), then pass --allow-observed-source-failure to record a baseline regression, not a success. Use only bounded development fixtures; there is no signing or trust result.
