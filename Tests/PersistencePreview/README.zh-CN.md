# 隔离的持久层预验，不在 P4 成品中

两份前向源码补丁的确切原 SHA 和摘要见 manifest.json。它们在一次性空白 worktree 中应用到当前源码，而非正式设备产品或用户资料；只生成随机测试行和模拟材料，既不读也不写实际系统钥匙串。已有原生 UI 作业和产物运行后，复用该次免费 Intel Mac 作业的尾部时间做三组测试：原库不存在/被换/模型不匹配及原库重试；真实旧模型轻量迁移、只读失败/取消/共享引用、恢复；以及将两原型结合、用同一 UUID 的旧库迁移、提交删除意图后重开并幂等清理。每组失败均保留独立退出状态、整项失败，不吞错。原 P4 app、已上传 iPhoneOS 包、原 UI 客户端不受补丁修改。Apple 通过后仍需要独立审核和**实际集成产品**的设备构建/验包、真机受保护数据与受控签名资料验收；不能把预验报告叫作 P4 已修。

可在 Linux 做 `python3 -B Tests/PersistencePreview/run.py --portable-only --result /tmp/fresh-contract-report.json`；这只验证同库状态/实际 SQLite 配额与调用顺序，不是 Apple Core Data 的结果。在 macOS + Xcode 删除 `--portable-only`，使用一次性可写本地 checkout。

启动专项另含真实测试子进程提交唯一行后立即退出、不优雅卸载再重开同库的 Apple 压测；在 Mac 门真实执行前仍标为待验。
