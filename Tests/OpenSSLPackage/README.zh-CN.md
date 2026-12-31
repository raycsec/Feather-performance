# P9：同一供应商的 PKCS#12 标准库升级

从原有 krzyzanowskim/OpenSSL 的 [3.3.3001](https://github.com/krzyzanowskim/OpenSSL/tree/623c84da314e85363236507ca38a4bde65df21c3) 升级至 [3.6.5000 / 0a6149b](https://github.com/krzyzanowskim/OpenSSL/tree/0a6149bff4fb00921ce0ec1811f726b166638095)，二进制内 OpenSSL 为 3.6.5。同一库的新版本支持[标准 PBMAC1 PKCS#12](https://docs.openssl.org/3.6/man3/PKCS12_set_pbmac1_pbkdf2/)。这不是对某一私人文件报错原因的诊断；使用者不必披露证书、钥匙串或口令。

- 两份产品锁、SigningReviewKit 的 exact 依赖以及当前 Released Files/签前两进程测试/签前 UI 测试和独立模拟器输入均选定同一提交。现有 Zsign 的 “from 3.3.3001” 允许同一主版本的新包；无第二份动态 OpenSSL。其他独立依赖（如 SwiftNIO SSL 自有命名空间的实现）未更换，不把它们称作同一套 SDK。
- 不修改系统信任、TLS 策略、MAC 验证、KDF、provider、FIPS 或口令处理。依赖升级不会使真实权限不匹配、私钥缺失、MAC 不符或原始损坏资料变为可接受。独立功能门须以全新自造身份和同一明确口令验证原件及负例；无实际 Apple 测试结果前，不能由版本号推断用户导入已成功。
- [Linux 原始记录](linux-compatibility.json)：已发布 P8 的 97 项直接导入符号全部由新 arm64 框架正常导出，包括 PKCS12_parse 与 X509_check_private_key。设备、Intel 和 arm64 模拟器都满足产品下限（应用 iOS 16.0、小组件 16.1）；arm64 模拟器 slice 自身 minimum 是 14.0、Intel 为 12.0，不笼统声称下限相同。[模拟器源重放](../SimulatorProbeInputs/linux-pinned-input-3.6.5000.json) 逐文件检查 Git、平台和原字节。在这里不执行 Mach-O。
- 脱离供应商签名与 Xcode 拷贝后的包不能直接比较整个文件 SHA。本门使用全部非零填充区段的内容和布局，再独立核 ABI 加载关系。旧对照：3.3.3 真实供应商 arm64 与已发布 P8 制品中的框架全区段指纹相同，且不同于 3.6.5。本门在正式签名为空的产品包中只接受精确的 3.6.5 指纹、单一动态框架、正确 iPhoneOS 安装名、真实解析/身份匹配符号及离线许可；**不将 Linux 静态证据标为 P9 设备编译、真实签安或真机运行**。
- 已依据原提交冻结的历史模拟器门继续使用当时锁定的 3.3.3001，保留以往原始证据；当前 P2/P3 门明确传入新的、双锁核过的 pin，而非沿用旧常量。

复核：可在现有项目 CI 的 Xcode 正常解析完成并产出新未签包后运行（结果路径必须是未占用的私有临时文件）：

```sh
python3 -B Tests/OpenSSLPackage/test_package.py
python3 -B Tests/OpenSSLPackage/package.py --spm "$RUNNER_TEMP/spm" \
  --ipa "$RUNNER_TEMP/unsigned-output/Feather-unsigned.ipa" --result "$RUNNER_TEMP/P9-OpenSSL-package.json"
```

此证据与直接加载同一依赖的 **macOS** 合成身份读入/保存/重开，以及实际 iOS 模拟器钥匙串测试分别报告。任何一项没有启动、被拒、或失败都不能互相抵充；不需要或接触任何用户材料。
