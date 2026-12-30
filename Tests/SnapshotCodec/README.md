# Private snapshot *object* codec (not IPA compression)

The filename, refs, manifest ranges and version identity still use SHA-256 of the original uncompressed bytes. The codec is only considered on the first insertion of an absent object: a subsequent signing/import/export never rewrites an old raw object or re-encodes an existing compressed one. Policy changes do not migrate the library; all readers always decode.

**Envelope**: 8 ASCII bytes `FSOBCODE`, version byte `1`, codec byte `1` (zlib stream, fast level 1 writer), two reserved zero bytes, raw length and compressed-body length as little-endian uint32, 32-byte raw SHA-256, then the body. The entire disk object and the decoded contents are both bounded to 1 MiB. Decode must reach the zlib end marker with exactly the declared input consumed and exactly the declared output produced, and the actual raw digest must equal the requested filename digest. A malformed/unknown envelope is not raw unless the SHA of its **entire on-disk bytes** equals that filename (existing raw resources have no reserved prefix). No partial or unchecked output escapes. No writes to already committed objects. Old readers without the new decoder cannot read newly encoded objects; this is forward migration, not support for downgrading the app binary.

**Write policies**: 0 is raw; 1 balanced ordinarily requires obvious repetition in two of three 1 KiB windows *and* at least 65% measured reduction; 2 storage-first permits the broader concentration/exact-repeat screen. The balanced policy may widen its screen under low disk; an explicit raw policy does not. Both gates skip <8 KiB inputs and require at least 4 KiB of real representation savings including the header. The wider gate additionally requires at least 12.5% savings. Incompressible full trials cannot grow the stored object. Critical power/thermal policy or insufficient encoding scratch can instead write raw. Existing encoded data remains readable. Decode allocation failure is an error, never fake raw data. The encoding scratch request is bounded to at most 896 KiB, plus zlib working memory; decoding scratch is at most one 1 MiB block plus zlib state, not a whole bundle.

**Measurements**: historical `newPayloadBytes` remains the original raw sizes of newly introduced identities. `newStoredBytes` is exact new representation bytes, including headers, not APFS allocation. Current pool allocated bytes use `st_blocks * 512` once per canonical object and **never** sum version ref hardlinks. No metric promises equivalent space reclaimed by deleting a version.

**Portable acceptance**:

- `bash Tests/SnapshotCodec/run.sh` compiles the production codec and tests raw and encoded reads; deterministic noise, CRC-valid PNG, text and generated signature-like literals; 80 bounded random mutations; explicit disable, scratch allocator fault, oversize declarations, size mismatches, truncation, trailing streams, wrong digests and legacy magic collisions.
- `python3 Tests/Snapshots/test_snapshots.py` exercises the integrated CAS extent writer/reader, reference counts, unchanged inode on reuse, signed/modified trees and corruption rejection.
- `TMPDIR=/path/on/benchmark-volume PYTHONDONTWRITEBYTECODE=1 python3 Tests/SnapshotCodec/bench.py --files 12 --repeats 5` runs fresh real CAS stores, measures elapsed times with a native clock, native-process peak RSS and actual allocated blocks, captures an additional version under the opposite policy and requires zero new writes, then restores and hashes every file. It reports rotation-balanced trials and medians (max for RSS). Each fixture's files are independent, up to 1 MiB. The signing fixture changes the final 180,000 bytes of each binary with generated repeated records; it does not claim to model encrypted signatures. The PNG fixture uses valid deflated noisy truecolor images. The benchmark only writes inside its unique temporary directory. Use `--files 2 --repeats 1` for a quick CI integration smoke.

## Recorded native comparison

[Per-mode machine-readable results](linux-results.jsonl): Linux x86_64, ext4 on a virtual block device (`/dev/vdb`), 4 KiB blocks, GCC 14.2.0, system zlib 1.4. **Not tmpfs, not iOS or APFS.** 12 files per fixture, 5 fresh stores per mode, mode order rotated. Figures below are measured object-pool allocation after all versions (bytes) and median initial capture / latest restore time (milliseconds); native max RSS is in the JSON. Timings depend on shared host and OS cache, not a speed guarantee.

|Fixture|Mode|Allocated bytes|Cold capture (ms)|Restore (ms)|
|---|---|---:|---:|---:|
|text|Raw|12,582,912|135.5|51.7|
|text|Balanced|12,582,912|140.5|52.5|
|text|Storage-first|2,457,600|186.0|87.8|
|png|Raw|9,486,336|127.6|28.3|
|png|Balanced|9,486,336|140.3|30.5|
|png|Storage-first|9,486,336|149.7|31.7|
|random|Raw|12,582,912|104.2|33.5|
|random|Balanced|12,582,912|112.8|35.3|
|random|Storage-first|12,582,912|96.0|31.4|
|signing|Raw|14,745,600|81.6|25.7|
|signing|Balanced|14,745,600|137.0|45.0|
|signing|Storage-first|12,828,672|126.7|53.5|
|obvious|Raw|12,582,912|105.4|64.9|
|obvious|Balanced|98,304|88.9|33.5|
|obvious|Storage-first|98,304|138.6|44.7|

The storage-first mode traded CPU and restore time for smaller text and repetitive signing literals. Balanced intentionally skipped ordinary text and the less obvious signing literals while still encoding the highly repetitive fixture. Neither mode encoded noise or pre-compressed PNGs; hot recapture added zero object bytes in every mode. Use speed-first or balanced where latency matters; storage-first is a space choice, not a universal acceleration. RSS includes the whole native snapshot process and can vary between platforms. On-device thermal behavior and actual physical APFS savings require a device run.
