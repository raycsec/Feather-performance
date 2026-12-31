# iOS 已存签名口令与可核验证书：真实平台对照

本门针对“设备已解锁，为什么还提示解锁并禁止确认”这个问题。设备受保护数据可用、当前所选条目的 Keychain 访问、口令能否打开 PKCS#12，以及其叶证书是否列于描述文件，是不同条件。测试不会拿任一条件或账户/描述文件的显示名称替另一个条件背书。

## 真正运行什么

在装有 Xcode 26.3/iOS 26.2 模拟器的标准 Intel Mac 上，先按[独立前置门](../SimulatorProbeInputs/README.zh-CN.md)取出本 fork 两份锁文件指定的模拟器框架，再从同一干净候选运行：

```sh
python3 -B Tests/IdentityKeychainApple/run.py \
  --spm "$RUNNER_TEMP/feather-p8-probe-spm" --result "$RUNNER_TEMP/P8-keychain.json"
```

这一步不需要真机、系统登录凭据、开发者账号或任何个人资料。控制器从当前 Git 提交取出实际 `CertificateSecret`、`SecretMigration`、`PublicSigningInputs` 和签前判定的源码；依赖只来自同份 lockfile 的已解析 OpenSSL 3.6.5000 模拟器切片。仅构建一次性 simulator app，不修改 Feather、不创建开发者 profile、不向测试 app 塞入自选的 keychain access group 或放宽系统权限。测试应用的 bundle/service 与两个账号均为新随机值，只使用刚创建的、专属的 iPhone 17 模拟器。不枚举系统项目，不访问或重置 Mac 钥匙串。无论成败都尝试删掉那个新模拟器；清理失败会报错。构建、启动、两次前台进程、观测和清理各有硬时限。在既有 Intel job 的两个身份专门门只等单个模拟器切片，不再等 Files 所需的完整 SPM 解析；后面的原始完整解析和 Files/Activity 门仍独立运行。这一步保留自己的 JSON。

1. 第一进程通过产品的实际 Security.framework 调用区分“无条目”“明确存空串”“存一个非空串”。真实读取这组自造 PKCS#12、校验证书归属与文件代次后，通过产品的 add-only API 保存原本缺失的测试值；再次添加相同或不同值均须明确拒绝且不得替换。这个探针不把测试账号当成已验证的 Core Data 持久行，行的事务状态须由单独的数据库门证明。另单独由系统颁给本测试账号不透明引用，并读回同值；这只是控制，不假定产品以持久引用寻址——产品按 service 与账号精确寻址。
2. 终止此测试 app，启动第二个不同 PID；以同一模拟器中模拟受保护数据可用为前提，从真实 Keychain 再取两个值。用这两个值分别检查**已知生成口令**的两个独立合成 PKCS#12（其中一个有意无口令），经生产签前入口精确核叶证书 DER 摘要与资料成员资格。正确身份可进入初步确认，资料不列此叶或口令原本没存就不能确认。离线信任未知是提示，不能单独阻挡该匹配正例。
3. 实际删除非空测试项，要求项目和刚才由系统颁发的同一引用均不再可读；引用的对照只接受真正的 `errSecItemNotFound`。邻近空值账号必须未变，再仅删除该账号。测试不会尝试猜测密码，不会签名、安装用户 App，亦不改变系统的签发、授权或吊销检查。报告只含候选 SHA、稳定检查名、结果、可选 OSStatus；不含 PID、UUID、引用、证书、路径、口令或原始 profile。

**证据边界**：只有真实 iOS 模拟器两个进程都得到准确的系统/生产观测才报告 `passed`（退出 0）。系统禁止或不具备条件报告 `system-unavailable`（退出 77），其他问题 `failed`（退出非零）。物理设备锁屏、不同签名身份导致的设备 access group、第三方真实资料/苹果链/吊销、真实签安及 Feather 签前界面交互**不在本门**。本轮生成的 self-signed 证书/CMS 只是本地解析对照，不是伪造的 Apple 开发者签发凭据。

Linux 可跑 `bash Tests/IdentityKeychainApple/portable.sh`（生产解析及“未存≠空串”的内存状态控制，**不是钥匙串实测**），以及 `python3 -B -m unittest discover -s Tests/IdentityKeychainApple -p 'test_*.py'`（项目构造、来源、报告接受/拒绝与作用域）。这些过关不能替代模拟器证据。

Apple 参考：[Keychain item return results](https://developer.apple.com/documentation/security/item-return-result-keys)、[持久引用](https://developer.apple.com/documentation/security/ksecvaluepersistentref)、[Keychain 可访问性与数据保护](https://developer.apple.com/documentation/security/restricting-keychain-item-accessibility)。

P9 在同一台一次性 iOS 模拟器原有的两次进程中增加了另一层观察，不混同为真机或系统钥匙串自动授权。第一次进程将自己新生成的现代 PBMAC1、BER 两份相同身份放入正常私有材料库，并按正常导入路径验证；第二个不同 PID 用原 UUID 重开实物与模拟器当前测试项的准确口令，核原始文件/完整配置字节、同一真实叶、允许列表与不匹配负例，以及错口令和损坏 MAC 不可接纳。试验始终没有给用户应用签名、没有读取真实证书、没有安装用户包；文件选择来自已授权的合成沙盒，不是物理外接盘/文件提供商。若 Apple Security/模拟器拒绝，保留真实未通过，不以原 Linux/资料鉴别结果代替。
