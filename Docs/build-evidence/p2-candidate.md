# P2 功能候选边界（提交并非已发布实物）

以对应 Git 提交与其官方 Actions run 为准。只有同次 iPhoneOS device Release 和独立 IPA 校验成功才作为可交付未签包。测试控制器不签名、不启用设备信任、不发布商店/Release。CI 上的 old/new/extra UI、静态、Darwin native 与实体手机分开判定；某一级失败不能由另一级抵消。

- [基线30项](../REQUIREMENTS-BASELINE.zh-CN.md)、[增量矩阵](../REQUIREMENTS-P2.zh-CN.md)、[独立复核](../P2-INDEPENDENT-05733b6.zh-CN.md)。
- 同一受控输入，常规并发预算四个工作槽，生产实时让位通路的确切实测候选 39985d3；与本发布候选在已计时的归档/存储模块上应无差异。[八对原始记录](../../Tests/Performance2/linux-live-lease-roundtrip.json)。吞吐 +65.0%、耗时 −39.4%，包含指纹/导入/导出与独立数据校验，不含物理设备签名和系统安装。P95、慢的冷入库与增加的 RSS 都在报告中保留。
- 577 个新增功能键 × 15 种非英语本地化；静态值不能代替系统实际打包、RTL/真机验收。正式设备 IPA 另核宿主与实时活动已编译资源。
- 去除捐赠卡、赞助人远程图、Patreon 跳转、主动获取外部 Featured 仓库的内置区。仅用户选择/输入的源可触发相应操作，用户文件/作者署名/许可证保留。没有主张第三方订阅内容本身无宣传。
- 真机 20/30 GiB 数据生成器与有界 smoke 在 Tests/DeviceAcceptance；大样本须明确选择且通过空间预检，不在免费 CI 上制造几十 GiB 文件。至此没有物理 A19 Pro 或自由签名证书的测试证据。
