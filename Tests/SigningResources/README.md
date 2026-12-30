# Ordinary signing: bounded resource reads

This is a test of resource I/O and compatibility, **not an end-to-end signing or installation test**. No identity, key, profile, executable modifications, signature validation changes, or third-party apps are involved.

From a checkout with both pinned submodules initialized:
```sh
bash Scripts/prepare-performance.sh
python3 Tests/SigningResources/test_prepare.py
bash Tests/SigningResources/run.sh                      # small fixtures, original vs new manifest and reader
bash Tests/SigningResources/run.sh --large              # also fully reads one 4 GiB + 12,345 B resource
bash Tests/SigningResources/run.sh --sizes 20000000000 30000000000  # opt-in 20/30 decimal GB
```

Linux requires a C++17 compiler, OpenSSL development headers and Python 3.9+. The harness builds library source directly from the confirmed patch and uses `git archive` of the pinned revision for the original implementation. Only the relevant code is linked. Test-only compiler access control lets the fixture exercise the real private `GenerateCodeResources` without calling a signing function. On Darwin set `OPENSSL_PREFIX` to an appropriate local OpenSSL prefix.

- **Output compatibility:** compare the entire emitted plist, byte-for-byte, to the pinned original on a synthetic app with nested resources, localization rules, an empty resource, and skipped entries. Compare raw/base64 outputs to Python's hashlib and to system SHA utilities when available.
- **Progress:** root enumeration excludes the main executable and existing envelope. It totals just the regular resource file sizes for this pass; the numerator is bytes successfully fed to both standard library digest contexts. Check monotonic counts, constant denominator, final equality and intermediate updates on an actual >4 GiB root pass. Nested passes and Mach-O signing do **not** have an invented total. A final indeterminate stage includes remaining signing work. No paths or identity details enter progress. A bounded Swift stream drains before the next job stage.
- **Errors:** genuine empty data succeeds. Missing, unreadable, directory, FIFO, midstream truncation, cancellation and (on Linux) an actual read EIO fail rather than recording the empty digest. Check failure through the root and nested manifest creation paths. Non-root fixtures also exercise an unreadable child directory. Cancellation is polled between resource reads, not inside unrelated native signing calls.
- **Scale:** sparse fixtures have nonzero bytes at the beginning, middle and end. The production reader and reference consume all logical bytes; sparse files save *scratch capacity*, not digest input. Linux sets a 256 MiB address-space limit on the new large reader subprocess (also the >4 GiB manifest test). `read_seconds` measures the reader call, excluding reference hashing. Peak RSS is the process high-water mark, not just the buffer. Output rates describe the fixture and machine, not device storage, full signing, installation or thermal performance.
- **Bounds:** the resource input buffer is 64 KiB regardless of file size, with two EVP contexts. The sorted filename set and resulting plist still scale with file count. The main executable, metadata, operating-system file cache, nested native code, writable copy and later storage operations are outside this bound. SHA‑1 is retained only for the existing CodeResources format; no algorithms or certificate policy are changed.

## 实测边界

[Linux 全部样本与环境](linux-fixture-results.json)。在共享 Linux 工作机的 tmpfs 上，20,000,000,000 字节、30,000,000,000 字节稀疏资源分别实际完成读取与两种摘要核对，生产读取器用时 **43.25 s / 59.74 s**，两个进程的峰值 RSS 都是 **12,348 KiB**。对含 4 GiB 以上资源的主包清单，最终版记录了 **41 次中间更新，最终 4,295,307,890 字节**。这些数字不是 20/30 GB 整包签完、写入闪存、安装或真机内存的证据。

相同 64 MiB 非稀疏文件三组比较中，原读取进程峰值约 68 MiB，新读取进程约 17–18 MiB。耗时有快有慢，且编译及其他测试并行，不能从这些样本断言普遍加速。真机复测应使用合法自有 app、匹配证书与描述文件；记录资源阶段、整个签名流程、工作目录可用空间、前后台切换及系统取消的结果，不能以资源读完冒充整包签名成功。
