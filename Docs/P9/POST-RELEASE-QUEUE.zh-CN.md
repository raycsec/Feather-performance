# P9 发行与后续工作分开

- P9 测试预发布的源代码是 `c73a2c9ae05a139b7a4a774b859a51dac8b4db28`，[GitHub Actions 52994685113](https://github.com/raycsec/Feather-performance/actions/runs/52994685113)。只有同源设备包、测试和公开资产各自核验过，才把对应一项记为成功。
- 补录 P7：正式 Intel 目录 XCTest 在 Files 浏览位置阶段未确认可点击的 **On My iPhone**，尚未到达目标父目录。见[该版独立日志](../build-evidence/754d559-intel-directory-markers.json)。该失败并不证明产品处理失败、系统拒绝授权或导入成功。
- 后续分享需求：需要系统 Files 的「打开方式」及系统分享入口，而不只是 Feather 内部的文件选择器、剪贴板 URL 或伪分享按钮。原生文档类型、可能独立的 Share Extension、共同容器授权及超大文件的只读生命周期须分开验证。不会在分享时自动签名/安装，不承诺无法证明的跨进程零复制或无限后台。正在独立查证，未列为 P9 已交付功能。
- 在 P9 发行与关键 CI 结束之前，不做仓库脱离操作。不以[合成备份演练](../maintenance/FORK-BACKUP-REHEARSAL.zh-CN.md)代替真实快照、离线还原与对 GitHub 托管资产的复核。

P7 Intel 的另一组 [ActivityKit 报告](../build-evidence/754d559-intel-activity/summary.json)：真实系统活动对象和两个新进程同一 URLSession daemon 代次恢复分别通过；6 MiB 读取只有有限执行窗口，系统持续 BG grant 不可用，状态 77。非真机锁屏/岛 UI 证明，不把整组当成全绿。
