# 仅观察：Apple 平台自己的 PKCS#12 导入 API

**不修改 Feather，不接用户文件，不开启旧 provider，不创建或转换旧弱保护的私钥，不作为系统或应用拒绝后的替换解密路径。** 无产品菜单、无自动 fallback，没有加入任何远端 CI。这里没有物理设备测试结果。

Apple 的 [SecPKCS12Import 文档](https://developer.apple.com/documentation/security/secpkcs12import(_:_:_:)) 将成功与解码、认证失败分开；认证失败既可能是输入口令错，也可能是数据损坏，不能仅从 OSStatus 断言具体人的密码错了。[Importing an Identity](https://developer.apple.com/documentation/security/importing-an-identity) 说明返回列表可能含身份对象与证书；macOS 默认成功路径可能把身份写入用户钥匙串。所以本探针**编译期禁止 macOS 与物理设备**，只能在脚本新建的 iOS 模拟器中运行，并在退出时删除自己的模拟器。我们不将 API 支持 PKCS#12 泛化成对每种历史保护组合、每个系统版本、签名资格、链信任或撤销的承诺。

### 输入与可报告范围

- 测试代码只创建一组临时 OpenSSL 3 RSA-2048 合成身份与随机已知口令；加密的 PFX 使用 PBES2、AES-256、PBKDF2/HMAC-SHA256、100,000 次迭代与 SHA-256 MAC。用于生成的临时私钥文件从创建起即加密，无明文私钥落盘。不会读取已有任何身份，也不会从系统获取、导出私钥。
- 对同一临时容器分别使用已知正确测试口令、一个测试预定义错误值，再用只改一个 MAC 字节的无效副本。只核查系统 OSStatus、是否返回 SecIdentity、以及该身份的**公共叶证书 DER** 是否等于刚生成的公开叶；不做签名、安装或信任评估。
- 附带的 [OpenSSL 3.3.3 标准测试根证书](https://github.com/openssl/openssl/blob/openssl-3.3.3/test/certs/root-cert.pem) **只有公钥证书**，文件 SHA-256 是 `5c347cba1665df551275dbde61a044ec138bed481040501ca49e6b6f5079f967`；来自 OpenSSL 项目，见其 [Apache-2.0 许可证](https://github.com/openssl/openssl/blob/openssl-3.3.3/LICENSE.txt) 及本库[第三方声明](../../ThirdPartyNotices/OpenSSL/README.md)。仅把此公开证书放入本次新建的现代受保护容器，期望不出现可用身份；成功但无身份和拒绝均按实际状态保存。未取与该公开证书配对的测试私钥。
- 在同供应商 `0a6149bff4fb00921ce0ec1811f726b166638095` 的 `Frameworks/OpenSSL.xcframework/ios-arm64` Git 树实查 152 个跟踪项，没有单独的 provider 动态模块，只有带 legacy 名称的两个诊断头文件；这不能证明内部支持任一算法，也不说明 Apple Security.framework 的行为。没有加载、启用或配置模块。**特定历史输入是否受系统原生支持：本次未测，未证明。**

### 可复核

```sh
python3 -B Tests/ApplePKCS12Observation/test_observe.py
# 在安装 Xcode、iPhone 17 / iOS 26.2 simulator、OpenSSL 3 的 Mac 上；输出文件须尚不存在。
python3 -B Tests/ApplePKCS12Observation/run.py --result "$TMPDIR/Feather-platform-p12.json"
```

Linux 本机的四项控制器测试含实际合成 PFX 生成/检查、正确口令/错口令/损坏 MAC、只含证书及报告时效；[本次执行记录](linux-unavailable.json) 为 not-run (77)，没有 Apple OSStatus。实际 Simulator 执行才记录系统传回的各个状态；即使未过门也保留已观测的数值，不把它表述为应用或真机验收。
