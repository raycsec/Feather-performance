# README 与仓库清理：范围和复核

**比较基线：** `8ed119376e8a56cc1fbc16f24562a04848af3eaf`。只审查该开发分支当时 Git 追踪的 776 个条目（含子模块指针）；没有扫描、提交或删除个人目录、签名材料、仓库其他分支、历史对象、云服务工件。下面的大小是旧文件的字节数，不是 IPA 变小的幅度，也不是 Git 历史或磁盘的实际释放量。

| 处理 | 路径 / 旧大小 | 为什么 |
|---|---|---|
| 迁移项目首页 | `.github/README.md`（4,843 B）→ 根目录 [English](../../README.md) / [简体中文](../../README.zh-CN.md) | 旧页下载按钮指向上游，且列有本分支不提供的旧可选功能。GitHub 会优先展示 `.github` 内 README，留下它会让根首页失效。新首页明确区分本 fork 和上游，并保留 Samara、项目依赖与许可证致谢。 |
| 移除旧展示截图 | `.github/demo-dark.png`（1,208,421 B）、`.github/demo-light.png`（1,210,884 B） | 两个对象内容不同，并非哈希重复；仅旧宣传页引用这组上游界面图，不是当前用户界面验收、App 资源、App Store 清单或构建输入。原页面和图片仍可从基线提交查看；保留并使用 `.github/landing.png` 项目标识。 |
| 移除过时的手动粘贴模板 | `Tests/P2UI/job.part`（2,072 B）、`Tests/P3UI/steps.part`（1,552 B） | 原用途是把步骤追加到还没有验收门的工作流；现在已经生效，步骤、守卫和超时已继续演化。只更新两份测试说明，改指向[实际工作流](../../.github/workflows/feather-performance.yml)。测试程序、真实入口、断言、超时及已出证据未改。 |

移除的四个纯旧展示/模板文件原合计 **2,422,929 B**。没有重写提交历史，也没有声称因此加快设备运行、下载或构建。若要查看旧快照，例如 `git show 8ed1193:.github/README.md`。

## 特意保留的内容

- 按 Git blob 身份检查全部追踪文件，只有两组字节相同：`AltSourceKit` / `NimbleKit` 各自的 `LICENSE`，以及各自的 `.gitignore`。两套独立包分别需要许可证和目录作用域规则，不能仅凭哈希相同删除。
- 原始性能样本、失败/成功的 CI 报告、隔离原型、旧数据库模型与对照试验均可能用于迁移或再验证。特别是 `Tests/ActivityApple/NativeProgress.part` 是运行时读取的测试输入，不是同类废弃模板。
- 没有修改 App/扩展源码或图标、Xcode 工程、工作流、上游 issue/贡献说明、子模块指针、签名依赖、许可证或第三方声明；此项清理也不证明其他所有追踪文件都有使用者。无法排除外部引用的内容不据猜测删除。

## 可复现的检查

```sh
python3 -B Tests/Docs/check_readme.py
python3 -B Tests/P2UI/test_gate.py
python3 -B Tests/P3UI/test_gate.py
python3 -B Tests/NoPromotions/verify.py
make -n SIGNING=unsigned iphoneos
```

实际通过：中英文互链、相对链接、制品名与本地构建路由；P2 4 项 / P3 5 项离线夹具回归；无推广扫描。另用已有 P4 官方产物在本机真实执行首页的 SHA-256 校验和 `verify_ipa.py --unsigned`：SHA 与报告匹配，三个 arm64 镜像无嵌入签名命令、主与扩展标识一致。本工位没有启动云工作流或在 Linux 上声称完成 Xcode 编译；模拟器目录流程、真机安装和锁屏结果与文档清理无关。
