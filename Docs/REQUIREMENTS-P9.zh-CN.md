# P9：把下载、直接入库与界面推广分开核实

P8 43a57fc 是对照源码；其 [GitHub 预发布](https://github.com/raycsec/Feather-performance/releases/tag/feather-unsigned-43a57fcf842c) 不含 P9 修复。所有对照只读项目自有的公开 unsigned IMUNavigator 4.2.4 (424) 两个构建和临时合成资料；不读取签名凭据，不改原下载文件。

| 验收项 | 已有可重复证据与边界 |
|---|---|
| STORE 直接入库 | 同一 36,883,655B，P8 读完指纹后 `FAR_INVALID_ARCHIVE`。P9 只识别经中央记录佐证、局部长度和边界明确的可选时间字段变体，转入现有严格 staging 路径，不把所有损坏包无条件回退。详见[诊断与完整还原](../Tests/ArchiveDirect/imu-424-compatibility.json)。这不是 30GB 零暂存证明，不捏造缺失时间。 |
| 普通包和源文件未变 | 25,397,096B 的普通 IPA 进入原本合法的回退；两种包装各有 47 项，逻辑 36,872,167 字节、31 个文件。两个原包均经实际 CAS 入库→还原并由独立读取核每个文件的长度、内容与 mode。未签包可导入不等于已获安装权限。 |
| URL 下载与失败归因 | 区分服务器已实际交付的长度、阶段进度和 ZIP 检查位置；0 个**导入重放**字节不能断言网络未取到原件。公开资产直链与 HTML 发布页面不是一个响应；亦不能从手机截图推断其 URL 或数据。公开两资产、回环 200/重定向/无已知长度/分块/完整 206、收件、实际 importer，以及 Files 和 HTML 对照分别记录。 |
| Sources 的求星提示 | P8 正式构建曾在来源页第六次访问时触发 GitHub Star 弹窗，先前只走设置/关于的验收没有覆盖。P9 删除该计数/弹窗和主动推广入口，保留 GPL/署名/任务相关链接及用户主动分享。[源码和 P8 实物审计](P9/PROMOTIONS.zh-CN.md)；真正的 P9 iOS Sources 往返/重启须看其独立 XCTest。 |
| 发布边界 | 正式 push 同 SHA 的 portable、通用 iPhoneOS 和随包验证必须通过，才发布未签名 IPA＋SHA256SUMS 为非 Latest 的 GitHub 预发布。不对尚未完成的模拟器/物理设备结果作通过结论，不公开个人签名版本。见[发布规则](maintenance/UNSIGNED-PRERELEASES.md)。 |
