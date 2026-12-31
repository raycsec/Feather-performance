# P10 开发记录：不要与已发布的 2.11.0 混为一谈

已发布的未签版本仍是 [P9](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-c73a2c9ae05a)。本页列出的 P10 变更尚未经过新的 iPhoneOS 编译或相同提交的原生 UI/真机安装验收。

| 现象或要求 | 目前能确认什么 |
|---|---|
| 现代 P12 配合描述文件提示“选择完整的描述文件” | 以同一自造 P12 和相同匿名字段类型的 CMS 对照，P9 和 P10 都能登记标准全字段模型，未复现该手机遇到的确切失败。在不访问用户材料的前提下，另复现四种兼容差异：省略辅助字段、嵌套 plist Data/Date 的 XML 和二进制格式、未提供 Platform。候选可读取这些资料；未声明 iOS 平台时不能以此确认签名，未知权限不会凭空获得。见[固定输入对照](build-evidence/p10/beaf6b9-profile-shape-ab-linux.json)。 |
| 报错怎样定位 | 将选择器输入、已暂存副本、封装指纹、CMS 结构、plist 字典以及必要字段分开。可只提供短错误码，例如 PROFILE-SOURCE-READ 或 PROFILE-STAGED-READ；不要上传私钥、口令、设备标识或描述文件内容。CMS 结构解析不等于已验证 Apple 信任/资格。用同一份私有快照完成模型登记，避免先后两次读不同内容。 |
| 密码正确但 P12 提示保护算法不可用 | 对合成正例和标准库公开历史测试样本，能够区分整体完整性已经验证、但内容保护不可读，或根本无法核验完整性。仅列有限的公开“声明的保护”标记，不将声明当成具体故障诊断。当前这些更改**没有添加**对原阅读器不支持的 RC2-40 旧包直接导入功能。独立 Apple API 控制只涵盖现代玩具身份和无私钥证书，尚未在 Apple 运行，不能据此保证旧格式。 |
| 在原页面换文件与重试 | 两个已选文件均可重选。更换 P12 会清前一份文件的输入口令，保留独立的配置和备注；同一步不能重复保存，旧界面迟到的回调不关闭新界面。能正常从原来源工具导出的身份可保留原件、使用现代受保护新副本并正常验证；[合成重新导出证明](../Tests/IdentityReexport/README.md)不是用户文件转换服务。 |
| 外部“打开方式”与分享 | 候选将外部系统文档打开限制到对应包类别，归档先确认再交真正入库。此项不是 Share Extension；系统分享菜单直达、外部提供器的行为及大包零复制没有通过实际 iOS 证明。详见[文档打开验收](../Tests/SystemDocumentOpen/README.md)。 |
| 原生模拟器 | P9 的本轮 Keychain XCTest 在安装独立测试程序时达到时限，两进程测试未执行。[原始失败阶段](build-evidence/p9-c73a2c9/Intel-Keychain-install-timeout.json)。P10 控制器仍只安装一次，单步上限调整为 180 秒，超时仍失败；没有据此把原结果改成通过。 |

**集成源 60663d7 的主机证据：** [六种受保护 PKCS#12、同代 CMS/身份文件和完整成员/校验负例](build-evidence/p10/60663d7-protected-profile-linux.json)，5 个 profile 正/受限案例、13 个拒绝案例、既有 SigningReview 和失败阶段测试通过。已核 6,795 个非英文条目、340 处字面调用；这是静态结构与真实 Linux 函数结果，不是 Apple 本机运行或用户真实证书测试。尚未发布 P10，未因这些工作改动已发标签或仓库 Fork 关系。


**同输入原版对照。** [16 组原版元数据读取与候选私库准入/重开](../Tests/UpstreamSigningCompatibility/evidence/p10-linux-stock-profile.json)：候选四项可准备，一项缺平台可保存但阻止签前，11 项无效拒绝。原版完整 iOS UI 未在此执行。[同一惰性 Mach-O 的两版底层 ad hoc 签名](../Tests/UpstreamSigningCompatibility/evidence/p10-linux-native-adhoc.json)证实两个依赖对有效控制均产生可独立验算的代码目录、缺可执行文件均拒绝；这不是 Apple 开发者签名或安装证明。

P9 已全部终态，参见 [P9 模拟器分项记录](build-evidence/p9-c73a2c9/terminal-simulator-observations.json)。P2 超时不等于没能入库，P3 与 Activity 也没有通过独立读回；P10 对应的正式 Apple 验收仍须另跑。
