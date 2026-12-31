# Verified unsigned prereleases / 已核验的未签名测试预发布

Download from [Feather prereleases](https://github.com/raycsec/Feather-performance/releases). Look for **Pre-release** and `feather-unsigned-<12 hex>`. Do not rely on GitHub's “Latest” pointer. Select the IPA and `SHA256SUMS` from the same release, save them in one folder, and run `shasum -a 256 -c SHA256SUMS`. The links in the release notes identify the commit and exact CI run. It is an unsigned iPhoneOS build, not an App Store or tap-to-install package.

在[本库 Releases](https://github.com/raycsec/Feather-performance/releases) 中选择标注 **Pre-release** 的测试版，不要以“Latest”作为入口。下载同一条目下的 IPA 和 `SHA256SUMS` 到同一目录，执行上面的命令核验。预发布说明的 CI 链接可用于核对完整提交和测试条件；这不是可直接安装的已签名包。

## Maintainer contract / 发布规则

- Only a marked `[ci-ready]` **push** to this public fork's `work/performance-background` branch is eligible. The same run's `portable` and `ios` jobs must both succeed. The publisher never rebuilds, resigns, reruns workflows, or reads private signing material. A routine documentation sync, manual dispatch, pull request or other repository/branch cannot publish.
- Only this short, standard Ubuntu job gets `contents: write` plus `actions: read`; other jobs retain their read permissions. The exact checkout and the artifact from this same run are required. The IPA is independently checked for archive integrity, correct host and extension, absent profiles/signatures, expected size and digest, and agreement with the local Apple verification report. Only the IPA and its checksum list are uploaded.
- Each unique tag points at the full build SHA. In a **draft** release, both uploaded asset sizes and GitHub SHA-256 digests must match before making it a **prerelease**, never Latest. An identical already-published tag/content pair is a no-op. Conflicting tags/releases, incomplete drafts, unavailable attestations, missing permissions or an API failure stop the publisher; inspect the failure instead of moving a tag, deleting history, replacing another asset or granting a broad personal token.
- Simulator/UI jobs and physical-device use have separate evidence. An unsigned prerelease by itself is **not** a passing verdict for real iOS Keychain access, on-device signing, installation, background time, or Dynamic Island presentation.
- Local dry validation: `python3 -B Tests/Distribution/test_prerelease.py` uses synthetic artifacts and an in-memory API and never publishes. Production uses GitHub's [release](https://docs.github.com/en/rest/releases/releases), [release asset](https://docs.github.com/en/rest/releases/assets) and [Git references](https://docs.github.com/en/rest/git/refs) APIs.

仅公开仓库、指定开发分支的正式构建推送在同次 Linux 和 iPhoneOS 门都通过后才发布。只同步文档和手动触发不会误发布。每条预发布的唯一标签指向完整源码提交；服务端摘要和字节数核对后才将草稿公开，始终不设为 Latest。遇冲突或草稿不完整时停止，不强推、改主线、挪标签或覆盖资产。模拟器与物理设备的结论另查，不能由预发布存在倒推出通过。
