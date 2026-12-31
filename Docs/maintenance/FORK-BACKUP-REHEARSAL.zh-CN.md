# Feather 离网前：先备份、异地还原、列出不可恢复项

**当前只交付工具和合成演练。未备份正式仓库，未操作 fork 网络。** 这不是自动化脱离工具：不写 GitHub，不创建 release/tag，不推送、不删除、不改主线。没有「演练成功就自动执行」的步骤。不要在 CI、发行、仍需更新的审核或未确认资料范围时运行实际采集。

GitHub 的[离开 fork 网络说明](https://docs.github.com/en/pull-requests/how-tos/work-with-forks/detaching-a-fork)明确区分自助离网、手工重建与 Support 协助。自助离网是**永久**的，不能重新接回原网络；不要假定原 issue、PR、评论、Wiki、star、watcher、子 fork、托管配置会保留。常规自助入口还要求公开、小于 1 GB 且没有子 fork，以当时官方实际状态为准。Support 的处理可能与自助行为不同。这里不提供任何破坏性命令。

## 一、何时可以开始采集

同时满足以下条件，并由项目负责人**重新明确允许开始备份**；缺任何一项则停：

1. P9 **2.11.0** 的正式未签 IPA 确实处于公开 **prerelease**（非草稿）；取得它的完整 40 位源码 SHA、真正工作流 run ID 和**独立核验**的 IPA SHA-256。两个发布资产存在，标签指向该 Git commit；不是根据名字或 README 猜测。
2. 在 [Feather Actions](https://github.com/raycsec/Feather-performance/actions) 核实没有关键作业；采集器更严格：所有公开可见 runs/jobs 终态、P9 同 SHA 的 portable 和 ios 成功。应协调项目写入暂停直到最终复核；它无法阻止他人并发编辑。
3. 单一仓库、分支/标签/PR refs、公开源码历史及已有提交者元数据已获授权。**Git commit 内的公开作者字段不能匿名化同时保留相同对象 ID**。遗留私有密钥/真实证书、密码、私有身份或其他敏感内容只要风险不能排除，就不能用全量 Git 镜像；先停下来处理范围。不能靠“公开仓库”替代审查。
4. 在私有、容量足够、独立于线上 repo 的已授权备份盘上选**全新目录**。预留主 Git 镜像/完整 bundle/还原 clone、依赖历史、资产、LFS 及第二份还原用空间，建议按总大小的数倍规划并设置专用磁盘配额。不能在仅剩少量空间的工作盘上实验正式备份。Python ≥3.11、Git、支持安全文件标志的 POSIX 系统；**不需要 gh 登录、公私钥或 PAT**。

未来操作示例（只有上述条件具备时使用，示例参数不能原样通过）：

```sh
python3 -B Tools/RepositoryBackup/backup.py inventory \
  --approved-after-p9-and-quiescence --p9-run <P9_RUN> \
  --p9-sha <P9_FULL_COMMIT> --p9-ipa-sha256 <P9_IPA_SHA256> \
  --output <全新私有清单目录>
```

固定唯一网络 Git origin 是 `https://github.com/raycsec/Feather-performance.git`；不接受外部仓库参数。Git 使用只读传输、禁用凭据与 hooks；REST 只能匿名 GET 白名单内的公开 endpoints，不查询 Actions secrets/variables、账户资料、部署密钥、访问令牌、私有日志或真实身份。下载只允许自 GitHub 公开 API 跳转至有限 GitHub CDN；未知域、401、403、429 不会改用私有令牌。匿名配额可能不足；可以使用 `--public-rate-wait-seconds N` 在明确预算内等待官方 quota reset，默认不等。没有合法公开来源时可以输入经过独立校验并明确授权的本地公开副本，不得凭空重建。

## 二、复核清单，再生成真正的备份

`inventory` 只输出元数据和**默认未批准**的 `review-required.json`，另有 `advertised-refs.json`。用只读、可信的独立依据核对仓库数字 ID、P9 标识、全部公开 refs 的指纹，及每项拟保存的内容。不要把空清单机械地改成全部同意。命名或格式疑似私钥/证书者必须停；只有确认纯合成或公开、经授权的特定测试 blob 才可按对象 ID 放行。明显敏感正文拦截只是附加护栏，不能证明任意文件中没有秘密。

计划各字段（完整模板由 inventory 产生）：

- `text_approvals`：只对审查过的公开文本逐项填入摘要。键为 `release:<id>:body`、`issue:<id>:title|body`、`comment:<id>:body`、`pull:<id>:title|body`、`review:<id>:body`、`review_comment:<id>:body`、`milestone:<id>:title` 等。清单已给相应 SHA-256；未批准文本只记摘要与缺口，不落正文。不要备份泄露的资料，即便公开。
- `release_assets`：每个公开发布的**所有上传资产**逐项审查。按数字 ID 填 `{"name":"原文件名","bytes":123,"sha256":"64位","reviewed_public_unsigned":true}`。仅接受本项目已核验的 `*-unsigned.ipa` 和 `SHA256SUMS`；陌生类型不自动复制。所有文件保原字节、校验服务端摘要（如有）、逐个检查完整 ZIP/无 profile/无签名，核对原 checksum 文件。**不接受签名包、P12 或个人资料。** GitHub 自动生成的 Source code zip/tar 不属于 uploaded assets；源码以 Git 对象为准。
- `critical_evidence`：按 CI artifact ID 填 `{"name":"Feather-unsigned","bytes":123,"sha256":"整份外层ZIP摘要","run":33,"sha":"完整源码提交","reviewed_public":true}`。P9 列出的证据全部按关键处理；其中 Feather-unsigned 的内部 IPA 和 Apple 构建 manifest 须与公开 prerelease 的 SHA、字节数、版本、主/扩展和未签状态完全相符。只碰已审查的现成 ZIP，内层只许已审查公开报告 JSON、标准未签 IPA/校验单，不收日志、用户包或原始凭据。其他运行可以逐个记录明确评估为非关键的 metadata-only ID 及 `superseded-noncritical-output` / `expired-noncritical-report` 理由；这不会豁免 P9 或把过期文件标为已备份。
- 可选 `--cache <私有、已预审的缓存目录>` 中仅识别 `release-<资产数字ID>`、`artifact-<工件数字ID>.zip`、`lfs-<内容SHA256>`、`dependency-<规范依赖URL的SHA256>.git`。不扫描其他文件、不自动发现用户 home。过期的官方 artifact 有原始、可信摘要完全一致的**外层** ZIP 方能通过；只有 IPA 不等同于外层工件或所有测试。大小异常、缺项、读取受限、错误/缺失服务器摘要必须列出。
- `dependencies`：键使用小写 `https://github.com/owner/name`（去末尾 slash/.git），值有 `reviewed_pins` 及可选 `reviewed_public_fixture_blobs`。主仓全历史各树的 `.gitmodules`/gitlink、`Package.resolved` 均分析；仅从明确准备的**本地公开 Git 镜像**取获批 pin 的 commit 闭包，不主动从第三方下载。对依赖自身的固定版本继续枚举嵌套 pin；缺任何需保留的依赖/许可证或 LFS 对象会列缺口。公开 GPL/第三方 NOTICE 等文件作为原 Git 对象随 bundle 还原。工具不等于对任意 target SDK、包注册处、预编译外置资源、Xcode、外部工具链的完整离线重建：须独立复核这些项目。可先从失败/缺口报告的 `dependency-pins.json` 准备明确批准的缓存后在另一个新目录重做。
- `public_history_and_contributor_metadata_reviewed` 仅在完成前述人工核查后置真。主仓/依赖凭据形状路径默认拒绝；`reviewed_public_fixture_blobs` 只允许经独立审查为自造非敏感资料的具体 Git blob ID。LFS 存储按 `reviewed_lfs` 指定的真实对象 SHA-256 复核。Wiki 功能开启不等于有/没有内容；只有负责人已经独立验证 Wiki 为空时才可填 `public_wiki_verified_empty: true`。非空 Wiki 要独立获准并妥善备份，当前工具没有 Wiki 抓取能力。

```sh
python3 -B Tools/RepositoryBackup/backup.py capture \
  --approved-after-p9-and-quiescence --plan <私有复核过的计划.json> \
  --cache <已批准的本地公开副本目录> --output <新的备份目录>
```

保存内容：全部**服务端公开 advertised** refs（含服务端确有的 PR refs）、默认 HEAD、完整非浅 bundle、Git 标签及解引用 commit、依赖 pins 和 LFS；所有公开 release 元数据/说明/文件 ID 与资产摘要；公开 issue、评论、PR、reviews、标签/里程碑、可见分支保护/ruleset、可见 CI 运行/各 attempt 的 jobs/steps、工件清单/过期状态及上述可取关键工件。重新读元数据/refs/活动状态发生漂移即停。不读取账户列表、敏感 integration 设置、日志或邮件。API 无权看到保护规则/bypass actors 等时不得推断「没配置」。

## 三、独立还原，仍必须人工决策

将成功输出的 **MANIFEST.json SHA-256 单独记在备份介质之外**；无独立锚点时，文件和同目录校验单可能被一并更换。把备份复制到第二块独立介质后重新运行：

```sh
python3 -B Tools/RepositoryBackup/backup.py verify <第二份备份目录> \
  --expected-manifest <独立保存的64位值> --restore-to <全新的脱机还原目录>
```

每个 bundle 先在空对象库 `git bundle verify`，再从它新建 `git clone --mirror`，核对**完整** refs 与默认 HEAD，执行 `git fsck --full`。离线还原目录的 `source.git`、依赖 bare 仓、`lfs/`、`ci-evidence/` 及 `releases/<release-id>/assets/<原文件名>`、原 notes/metadata 均可对照。手动在临时克隆中再检逐版本 GPL/NOTICE 和可构建源、必要依赖/工具链。LFS 数据另存原始字节，须由操作人按原 SHA-256 放回对应 LFS 存储，不会自动向托管服务上传。没有任何远端恢复写入功能。

- `STOPPED` / 非零：数据不完整、来源改变、超出预算/权限、不可信或资料疑似私密等；保留的只是受限的部分结果，**不脱离**。不重复覆盖原目录。
- `BLOCKED_KNOWN_GAPS` / 退出 2：可保存的部分已实测还原，但存在未处理的关键依赖、过期工件、缺失正文/保护策略等；逐一汇报。不因 Git 可以 clone 就当成仓库整体可以恢复。
- `RESTORE_REHEARSED_MANUAL_DECISION_REQUIRED`：已检查所收集的字节及其离线还原，**仍没有离网许可、也不等于可以完整还原 GitHub 服务**。必须复核 `limitations.json`、两份隔离备份摘要、当前实际 P9 发布/最新 refs/CI，再由负责人单独决定；需要保住托管历史时，优先询问 GitHub Support 能保住哪些项目。不清楚就保持现状。

不能保证还原：原 GitHub 数字 ID、asset URL/下载数及声誉、作者身份/原发布时间、讨论与 review 线程上下文、PR merge refs/检查运行、star/watch/fork network、网页链接、Actions 运行/到期日志与缓存、访问策略/Apple 或 GitHub 权限、Webhooks、外部 Pages/部署等。**就算后续另经授权按原 tag+同一 commit 恢复了同名未签 IPA/SHA256SUMS，也会生成新的发布/资产 ID 和时间，不能称为原发布。** 对每个 release 按原 tag object、peeled commit、prerelease 状态、原 notes、文件名、字节数、GitHub digest 和 SHA256SUMS 逐项核对；只在另获授权时手动恢复，不能动错误目标或覆盖他人资产。

## 四、本地合成演练与边界

`python3 -B -m unittest discover -s Tests/RepositoryBackup -v`：无网络、无真实资料。创建新的本地仓/多分支/annotated tag/PR ref、两个版本、GPL样式测试文件、固定依赖与 LFS，及两层合成 unsigned IPA/CI ZIP；模拟公开 GitHub 多页 API。包括新活动、错 tag、过期/不可读、错 SHA、错 CI 内包、未知正文、可疑文件名、意外域和 tamper 等负例。未来真实执行仅依赖正式 GitHub 公开应答和经过人工核准的本地公开缓存；本次未执行真实镜像、官方全量采集、任何云端变更或离网。

参考：[GitHub 备份说明](https://docs.github.com/en/repositories/archiving-a-github-repository/backing-up-a-repository)、[Releases](https://docs.github.com/en/rest/releases/releases)、[Actions 工件](https://docs.github.com/en/rest/actions/artifacts)、[git bundle](https://git-scm.com/docs/git-bundle)。这些链接是说明来源，不是对项目当前备份完整性的证明。

本次固定代码及 22 项用例的[合成执行收据](../../Tests/RepositoryBackup/synthetic-validation.json)包含源码摘要及验证环境。非常规 refs 若不能剥离到已审 commit，当前工具会停下要求单独复核，不会丢弃该 ref 后声称成功。
