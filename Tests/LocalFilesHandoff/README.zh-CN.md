## P13 本机 Files 验收边界

在固定 iPhone 17 / iOS 26.2 模拟器上，用独立辅助 App 的只读样本测试系统 Files 选中、点「打开」、每项反馈、单选复用及冷启动后的收据和数据库。模拟器不是实机、不是 iCloud、不是设备签名/安装测试。

第一次原生运行通过生产 Release 模拟器和 XCTest 编译，随后在首次安装独立辅助 App 的 simctl 客户端超时；该日志没有查询注册表，也没有真实 UIKit 回调记录，不能确认当时系统安装事务的结局或据此判断 Feather 已修复。

新诊断只改测试。bootstatus 后检查 simctl listapps 的实际注册表；仅使用新建的特定设备。若安装命令超时，先查询注册状态，不把超时当作已经失败或已经成功。仅当设备可响应且两次报告未注册时，至多重启该专用模拟器一次；重启后再查，只有确定仍未注册才容许第二次安装尝试。一次准入总预算 450 秒；明确安装错误、身份不匹配或注册表不可查都会失败。从系统返回的同一设备安装目录核对辅助 App 包标识、共享声明及可执行字节，通过系统启动后必须由该 App 写出本次唯一启动标记，才会开始外部文件验收。

结构化 JSON 逐阶段记录耗时、退出码或超时、注册状态和筛选后的错误域/数值；不上传设备应用清单、原始路径或截图。源码、编译、夹具入场均不能代替真正的 Files 前后持久化用例。

### 原生 Apple Silicon 对照

Intel 第二轮在任何安装请求之前，三次应用注册表查询均超时；辅助 App 未安装，XCTest 未启动。它不能说明 Feather 的导入回调成功或失败。

本次仅替换测试环境和调度顺序。[GitHub 标准公开仓运行器表](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)中的 `macos-26` 是标准 Apple Silicon 机型，并非 larger runner；[对应镜像清单](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-arm64-Readme.md)列有 Xcode 26.3 和 iOS 26.2。脚本须在实际机器核对架构、Xcode 构建号、SDK、已安装且可用的 runtime 与设备类型，不自动切换版本、架构或下载 runtime。

先在同一全新 iPhone 17 模拟器安装独立 Files 来源，并核验其身份、共享声明、可执行文件与本次真实的启动标记；未通过就不编译产品。验证后暂停这台模拟器，以两个并发编译任务构建原始 Release 和独立 XCTest，减少 7 GB 宿主上模拟器与编译器竞争内存。再启动同一 UUID，不安装第二份辅助 App，重核注册、可执行文件和原数据容器，要求它用新随机数覆盖上一次启动标记。通过这两次身份核对才安装受测 App、执行原来的 Files 选取和重启后存储校验。仅发布受限结构化测试回执，不发布 IPA 或设备数据。这是模拟器门，不是 iPhone/iCloud 实机验证。
