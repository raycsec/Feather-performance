# P9 PKCS#12 interoperability / P9 正常受保护身份的兼容性

**问题边界。** 旧版界面的“不支持此 PKCS#12 格式”可以由保护算法不可用产生，不能从这句话判定口令错误、设备没有解锁，或 BER 编码本身造成失败。这里不读取任何实际用户资料，不试用户口令，也不作设备授权判断。

| 临时自造身份及其受保护表示 | 配对的 3.3.3 读器与原生载入 | 有 PBMAC1 支持的标准读器与原生载入 |
|---|---|---|
| AES-256/PBES2、PBKDF2、SHA-256；普通 DER / BER 外层不定长 / BER 长形式长度 | 三项可读取，保持原始字节 | 三项可读取，保持原始字节 |
| 同一叶与私钥的 RFC 9579 PBMAC1，正常生成/省略外层旧默认字段/在 BER 中显式编码同一默认值 | 三项不能核实其 MAC，禁止准入 | 三项可核实原 MAC，观察到相同配对叶 |
| 负例：明确提供的错误口令、独立损坏 MAC、未携带本流程必需的 MacData、缺私钥、私钥没有匹配叶、仅虚构未知完整性方案、错误的描述文件成员 | 不许作为正常签名材料 | 同左；不能用能读外层结构代替认证 |

构造输入使用测试脚本自己的临时叶、CA 与私钥，实时生成、不留存；受保护数据始终由标准库生成。PBKDF2 真实工作参数是 100,000 轮；RFC 9579 §4 明确旧 MacData 的外层 iterations 在 PBMAC1 下不是有效 KDF 参数。后一组只测试规范所述的外层表示，绝不把改写或重算用户 MAC 作为导入方法。新数据进入生产逻辑后不作预规范化，标准库对**原输入**认证和提取配对叶。没有 MacData 的公开签名完整性模式不属于这个口令完整性入口；没有在此实现其他模式。授权配置中的开发者证书列表、证书和配置日期、签名目标与真实设备资格仍须分别满足。

**验证了哪些路径。** `run.sh` 调用生产格式识别、导入判定和生产私有材料库，重开私有 UUID 的原件/完整配置并逐字节比较，验证选中叶和使用相应既有原生签名资产的公开材料绑定。它不调用签名器生成包，不更改源文件，不把自签测试身份称为真实 Apple 开发者授权。6 组表示都在独立新进程核验。所有受控负例必须拒绝；不检查错误队列中的任意文本，也不导出密钥、口令、用户数据或身份路径。

**Provider 观察。** 同一版本的独立小进程若先尝试载入一个确实不存在的测试 provider，可以抑制 OpenSSL 的默认 fallback；即使口令确实正确，现代 DER 或 BER 都可能因此报告保护算法不可用。故意限定 provider 的进程也须持续拒绝，不得为它换一套无约束上下文。另一个更贴近应用的对照，先执行旧版真实签名资产解析，再读同一正常 PFX（仅把可选旧 provider 请求在夹具中模型化为“本机没有该模块”，未启用它）：旧版发出该请求，但因先前库操作已发生，对正常 DER/BER **仍可读**；没有证明这就是某真实手机的失败路径。P9 移除编入产品的多余全局 provider 载入，不改系统设置/属性、不另行开放算法。旧版 3.3.3 与较新的 3.5+ 对同一新标准 PBMAC1 的功能差异则可以独立复现，而非猜测某个用户的容器方案。

## Running it

Run from a private writable checkout with the normal, pinned submodules prepared by `bash Scripts/prepare-performance.sh`. The **fixture generator** must support RFC 9579; the reader under test is independently chosen. The runner generates only new synthetic material in its temporary directory; supply a fresh absolute **report** path outside the checkout, never a credential. Python 3.11+, Swift, C/C++, and the standard OpenSSL tooling are required.

* Linux host, current standard libcrypto: `bash Tests/PKCS12Interop/run.sh modern /tmp/p9-new.json`.
* For source-version comparison ONLY, `P9_LIBCRYPTO_ROOT=/path/to/official/openssl-3.3.3/build bash Tests/PKCS12Interop/run.sh baseline33 /tmp/p9-old.json`. The build root must contain matching headers and a compiled static libcrypto. The baseline is expected to refuse PBMAC1, not to skip authentication. No library needs to be installed globally.
* On the same existing Mac build runner, **after Xcode resolves its locked dependencies**, run `P9_EXPECT_BUNDLED_VERSION=3.6.5 bash Tests/PKCS12Interop/run.sh modern "$RUNNER_TEMP/P9-P12-mac.json" "$resolved_framework"`. Select the sole `spm/checkouts/*/Frameworks/OpenSSL.xcframework` path. In this mode the gate checks the exact locked Git revision and clean framework, the matching macOS slice, framework linkage for all three programs, the actual loaded runtime binary and version. Homebrew may generate independent test data but **cannot** substitute for the consumer library. Gate refusal/unavailability is not a pass; this is not an iOS installation run.
* The existing disposable **iOS simulator** two-process identity gate separately exercises PBMAC1 and BER inputs in the real simulator slice and private read/store paths. It never installs or signs a user's app, consults other Keychain services, or accesses an owner's files. Linux outcomes and macOS framework outcomes do not claim this positive until its own report passes.

References: [PKCS #12 syntax, RFC 7292 §4](https://www.rfc-editor.org/rfc/rfc7292.html#section-4); [PBMAC1 in PFX, RFC 9579 §4](https://www.rfc-editor.org/rfc/rfc9579.html#section-4); [OpenSSL 3.4 release notes](https://openssl-library.org/news/openssl-3.4-notes/index.html); [OpenSSL default provider loading](https://docs.openssl.org/3.3/man7/OSSL_PROVIDER-default/); [OpenSSL PKCS12_parse](https://docs.openssl.org/3.5/man3/PKCS12_parse/).

**已执行 / Recorded evidence.** Linux 上[旧读器同输入与加载顺序](evidence/p8-baseline.json)、[P9 同一版本 3.3.3](evidence/linux-source-3.3.3.json)、[升级目标 3.6.5](evidence/linux-source-3.6.5.json)及[直接的同字节跨版本差分](evidence/same-input-version-differential.json)分列。这些本地 JSON 不包含任何用户文件、口令、用户标识或私钥；只确认程序行为。两份官方 Linux 源码分别从上游归档与校验值核验，编译成独立静态 libcrypto，未安装到全局，也没有旧 provider；不把它们当作 Apple 打包二进制。专门的 Mac/iOS 结果以该 SHA 实际运行的独立证据为准。现测试执行真实应用入库的完整准入调用（含 profile 记录解码）、实际私有材料写入/重开与原生预签绑定；没有伪造 Core Data 的持有人记录或发起签名/安装。

## P10：区分不能核验 MAC 与核验通过后仍无法读取 / Failure stages

**What changed:** The importer still calls the same unmodified PKCS#12 admission path with
the selected credential. On unsupported-protection errors only, it can report an observed
integrity-stage refusal or an independently verified original MAC followed by an unreadable
container. A missing input differs from either result. Normal inputs incur no extra MAC
verification. New diagnostics neither enable a provider nor change policies or sign, migrate,
convert or substitute content.

**什么是证据。** “完整性核验通过”只在指定口令、原容器和正常策略下实际验证 MAC 成功后显示；
不是设备或签名授权。第二次核验是可选诊断，仅限不超过 1 MiB 的原容器、短于或等于
1 KiB 的口令、已知的 MAC 参数且实际 KDF 次数不超过 250,000；无结论则不显示“完整性通过”。
规范名称来自有限白名单；只有核验通过后才读可见的外层内容声明，至多列出 64 个容器内
的已知算法的去重标签，不额外解密内部内容。某算法出现在声明列表里，**不等于**已经证实
它就是失败项；无 MAC、未知算法、参数受限、错误口令等结果都不作为签名材料。错误提示不会
打印个人证书信息、任意 OID、路径、口令或原始库错误。

**复现。** 冻结基线 P9 及 3.6.5 同版无 legacy provider 的库，用 OpenSSL 自己的公开、
无签名权限证书样本实测：`v3-certs-RC2.p12` 的 MAC 成功但内容因当前库策略不可读；
`v3-certs-TDES.p12` 可读但没有配对私钥，仍不是可签身份。两者错误口令都没有
“完整性通过”或内部算法标签。不复制这两个文件；在自有 OpenSSL 3.6.5 源码树上可用
`P10_OPENSSL_TEST_SOURCE=/path/to/openssl-3.6.5` 运行上文既有门。脚本严格核验上游文件
名、大小与公开 SHA-256。必跑的新生成对照另外覆盖：真实原 MAC 已过但声明了不可用方案
（含可读取的另一个同时声明算法）、读取器不能核验未知 MAC、显式更严格政策下的失败、
超预算的未知阶段、正常 DER/BER/PBMAC1 以及导入—保存—复核。无任何追加 CI 或物理手机、
系统钥匙串或真实签名测试。Sources: [OpenSSL public test recipe](https://github.com/openssl/openssl/blob/openssl-3.6.5/test/recipes/80-test_pkcs12.t);
[OpenSSL 3.6.5 integrity implementation](https://github.com/openssl/openssl/blob/openssl-3.6.5/crypto/pkcs12/p12_mutl.c).
