# 单项后续验收：在系统“文件”中选择本地只读安装包

**下列为原先的单项设计，不能充当绿色测试报告。** 设备源 `0712d370f740d69ec30161568021c45919ff496d` 的未签 IPA 与[原生包体验证](build-evidence/0712d370-unsigned.json)独立成立。两次 Intel UI 的实际结论请见[原始结果摘要](build-evidence/0712d370-ui-outcomes.json)。后来仅运行一次[真实 Files 单项](https://github.com/raycsec/Feather-performance/actions/runs/52859331404)：两份输入均实际入库，小样本重启仍见；整门超时且无成功报告。具体结果见[证据记录](build-evidence/0712d370-ui-outcomes.json)。

## 为什么这条路有新信息

- 实际设备 IPA 中 `UIFileSharingEnabled=true`、`UISupportsDocumentBrowser=true`、`CFBundleDisplayName=Feather`；未设置 `LSSupportsOpeningDocumentsInPlace`。[Apple 的文件浏览器说明](https://developer.apple.com/documentation/uikit/uidocumentbrowserviewcontroller)规定，声明支持文档浏览器本身是本地文件提供器访问应用 Documents 的一种配置。这是可见性前提，不保证本次设备一定显示该目录。
- 上一轮诊断的原件在预安装绝对位置已不存在，而当前活动容器中的文件与预期大小、SHA-256 相同。系统文件选择器按**可见文件名**选择并返回本次选择的 URL，不消费旧 AUT 容器 UUID，也不需要主机与测试进程的握手。
- 冻结应用的普通路径是：Library → Import → Import from Files → 原生 `UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: false)` → `didPickDocumentsAt` → `ExternalDocumentRouter` → 本地导入 → 私有快照及真实入库收条。不会因单击文件而签名/安装。
- 另一项目[曾实际使用系统文件选择器按唯一文件名验收](https://github.com/raycsec/Tide-iOS/actions/runs/52809927973)。可借鉴的仅是系统 UI 的操作方法，并不能代替 Feather 在对应版本上的验证。
- 独立 Linux/Foundation 试验用测试发送方自己的 bundle resource + 只读文件副本，在旧 AUT 路径存在、丢失、更换为不同内容时仍读出同一合成文件（66,699 B，SHA `2ca78d8c2a5e5341e1178d20286b9ceb786c72aef8719a6a336a1db8577c2b1a`）和同一设备 IPA（15,105,940 B，SHA `570fdfcb1d43cdd1fb21022a042c156453697df36027226a094e344d217fbb01`）。它**没有**证明 LaunchServices 会把发送者 URL 的读取权传给另一应用。

## 最小操作与判定

1. 用一个已获授权、能实际运行 Feather 的设备，或一台干净的测试模拟器。保留输入原件；通过系统 Files 把一份已知 SHA 的只读测试副本保存到“我的 iPhone/Feather/Feather-QA”，使用唯一且可辨认的文件名。不传入宿主机绝对路径。设备真机需合法预配，未签 IPA 本身只作为文件输入。
2. 应用中进入 **Library → Import → Import from Files**；在系统选择器按唯一名称定位。未在“最近项目”时，进入“浏览 → 我的 iPhone → Feather → Feather-QA”；选中目标，若显示“打开”，再确认。不得注入 delegate、伪造行或更改系统安全权限。
3. 确认出现正确的包标识和名字；对于该确知未签的文件，能选择“签名”或“导出”，不能直接安装。等实际导入完成后关闭并重新打开 Feather；行应仍在。输出证据为：可见操作、实际作业结果、成功的匹配源 SHA/大小的入库收条（在可授权检查的测试容器），以及输入前后字节不变。不要签名、安装测试源或上传私人日志/容器。
4. 区分：目录不显示/文件不可选 → 前提未满足；系统选择后应用拒绝 → 记录本地化原因/阶段，未通过；行或收条未形成 → 未通过。即便此项成功，也仅说明 **系统文件选择器导入**通过，不能改写原先 `.open` 场景、全套截图、真实安装、锁屏后台、外置盘或灵动岛的结论。后几项需分别在适合的真实设备上验收。
