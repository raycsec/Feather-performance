# 身份测试前置：只准备一份已锁定的 iOS Simulator 框架

**解决的是工序阻塞，不是签名/OS 权限。** Keychain 与签前 UI 两个小型 Xcode 工程只依赖随本项目固定的 OpenSSL。原来它们先等待 P2 完整 Feather UI 工程的 `xcodebuild -resolvePackageDependencies`。现在在同一个原有 Intel Mac job、同一个候选上先执行下列步骤，之后才运行完整产品 IPA 来源核验、P2 的全图解析及原生 Files/P3/Activity 用例。

1. 检查本项目两份 `Package.resolved` 内的 GitHub 源、版本 `3.6.5000` 与提交 `0a6149bff4fb00921ce0ec1811f726b166638095`。只连接这个现有公开源，匿名 HTTPS over Git、无 token、全局 gitconfig/credential helper/用户钥匙串；不执行上游源码。网络/代理不可用时返回失败，不换镜像/分支或退回全仓拉取。
2. 在新的 Runner 临时目录取一个无 blob 的浅提交，仅展开 XCFramework 的 Info.plist 和 `ios-arm64_x86_64-simulator/OpenSSL.framework`。Git 不支持对象过滤即拒绝，不允许无声下载整个图；获取与展开合计 ≤200 秒，监控临时文件数及空间上限，超时终止自身进程组。有界诊断：网络/工具退出、错误 pin/路径/字节、平台不对均可区分。
3. 按预期原 Git 对象及 file mode 重查切片中每个文件，拒绝未跟踪插入、错字节和链接；两个小门在消费前各自离线再次核对，不跑完整 SwiftPM。真实 Apple CI 还须通过两架构的 `lipo` 及 `vtool` 的 iOS Simulator 平台检查。只链接/嵌入原始模拟器 framework；不构造“替代”框架或 Keychain 权限。
4. Keychain/Review 的通过、失败、拒绝分别留原有报告。小门无论是否通过，完整产品的原始下载、解析与原 UI 都按各自前置继续；不会称失败、等待或跳过是通过。没有新增 runner 或取消既有运行。

从同一已提交 checkout，在干净的标准 Intel Mac runner（没有同名输入/报告）：

```sh
python3 -B Tests/SimulatorProbeInputs/prepare.py \
  --destination "$RUNNER_TEMP/feather-p8-probe-spm" \
  --report "$RUNNER_TEMP/P8-probe-input.json"
```

当前 3.6.5000 的[独立 Linux 检查记录](linux-pinned-input-3.6.5000.json)：对固定 Git 提交的 150 份原件逐一核对；共 12,468,363 字节，模拟器通用二进制 SHA-256 为 `7d6af709638c46d07dfea779b0e842f83cf8fa64bf75b73700939a89c6847faf`。Linux 没有运行 Apple 代码。

以下是单独保留的 **旧版 3.3.3001** [真实公共依赖的 Linux 检查记录](linux-pinned-input.json)：共 146 个文件，展开占 11,102,665 字节；其中模拟器二进制 SHA-256 为 `035349f154952fac66c53783070e908f0ad473e1f3c96df6c8972ffc41e536f0`。由两种原生测试工程生成器分别读回同一物理框架，两个 Mach-O 切片都是 dylib / simulator。这次匿名取数约 9.52 秒，仅是该网络、该次运行，不证明 GitHub 速度、Apple 编译、实际 iOS Keychain 或 UI 测试。可在 Linux 重跑不需网络的 fail-closed 对照：`python3 -B -m unittest discover -s Tests/SimulatorProbeInputs -v`。
