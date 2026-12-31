# P6 真实 Apple 模拟器的三个独立结果

同一源码 8f8f928，[正式 Intel job](https://github.com/raycsec/Feather-performance/actions/runs/52966695397/job/164010950294)，官方工件 18334064841。独立测试用 Release 模拟器程序，不是对用户数据或实体手机的测试。

- [ActivityKit 普通任务](activity.json)：真实系统活动对象对应合成 JobCenter 的 25/200、两任务换主、无总量和中断末态；不是这个自造计数来自网络。
- [两个进程恢复](relaunch.json)：使用真实 localhost 小传输与 Apple 后台 URLSession，同一代次和同一活动对象恢复，实际字节推进与取消均通过；不等于用户从切换器强退应用。
- [系统执行授权](continued.json)：确实读取 6 MiB，模拟器当次仅报告 UIKit 有限模式，没有获得 BGContinuedProcessingTask 授予，不算该模式已验证。三项分别记入[汇总](summary.json)；因此严格步骤返回77。不是前两项失败，不是实物锁屏/灵动岛样式或无限后台证明。
