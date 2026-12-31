# Native, bounded IPA I/O

The app calls `FeatherArchiveIO.extractIPA` / `writeIPA` in a cancellable
background task. Apple file-provider access and security scope enclose the
whole read, not just the URL selection. The source is opened read-only.
A downloaded or picked IPA is not copied to scratch to start import.
Only one `Payload/<name>.app` tree is materialized. Export walks the chosen
bundle and streams directly into a private partial IPA; it does not first
copy the app tree. A complete artifact is published without overwriting an
existing file. Partial output is unlinked on error or cancellation. An import
failure is discarded by the owning job's private-staging cleanup.

The C reader and writer use the existing locked MiniZip/zlib implementation
and its ZIP64 interfaces. No custom deflate, key handling or third-party
binary is introduced. Central-directory sizes/offsets, byte budgets and
progress counters are checked at 64-bit width. Workers use 64 or 256 KiB output
buffers. Large all-zero regular-file blocks can become sparse holes with
their logical content/size unchanged. No arbitrary shell or external file
reference from the archive is executed.

The normal simple-IPA import streams to the transactional snapshot sink; it
does not run this staging extractor. On a supported staging/fallback import,
the pinned-fd reader preflights once, retaining at most 2,048 ZIP64 offsets
(32 KiB, no names). Each lane claims disjoint central-directory ranges in
source order using its own MiniZip handle, descriptor and buffered pread
cursor. No lane rereads the whole central directory just to skip its peers’
members. A DEFLATE member is still decoded by **one** lane. Checkpoint memory,
additional buffer/FD or thread allocation failure can reduce the width before
assigning that work; no retry or serial downgrade hides CRC or parser failure.

At admission, width depends on [process headroom, available cores, low power,
thermal state and warnings](../../Docs/Memory.md); it is not chosen by device
name. At least 16 MiB of logical payload and 4 MiB outside the single largest
member per additional lane are needed. Fewer than six substantial members
(>=256 KiB), or fewer than one quarter substantial, caps width at four.
Less than 64 MiB spare *after* reserving estimated payload and the app limit
forces serial operation. Space is rechecked before the first write and during
transfer. Fresh inputs may still encounter ENOSPC. No single-member inflation
is divided into arbitrary byte ranges.

Staging extraction, ordinary process-local ZIP writing, and the app’s snapshot
IPA writer acquire the same FIFO codec budget; callers can cancel while
waiting. Never more than six codec slots; smaller active limits take precedence.
An extracting lane can yield its slot after its current range for a queueing
peer. Staging re-samples OS pressure during transfer; any reduction is sticky
for that operation. Extra lanes finish the range they already own before
retiring. A leased snapshot encoder also rechecks the OS ceiling and waiting
peers at replay callbacks, including inside a large raw-DEFLATE member. It
drains completed fragments, joins/releases surplus helpers and their buffers,
then returns slots. Both paths are cooperative, not instant OS preemption;
see the [export handoff and limits](../SnapshotIPA/README.md#live-encoder-yield). Standalone C benchmark callers supplying
a snapshot width directly are responsible for admission. Job/signer/CAS gates
remain separate; six slots is not a global thread-count or CPU utilization bound.

### Phase 2 width evidence

[Calibration runs](phase2-width-calibration.json) at explicit 1/2/4/6 lanes on
Linux x86_64/ext4, nine schedulable CPUs, warm overlapping filesystem caches;
48 freshly launched native processes, four rotated rounds of each fixture and
width. Source and all output files were SHA-256 checked outside the timer.
Times are medians in seconds; **not A19 Pro, Apple-device, or cold-storage
results**. Six lanes lost to four on the small and mixed metadata-heavy inputs,
while more than two helped on some balanced inputs. This motivated the
substantial-member gate; it is not a promise that adding workers always helps.

| Calibration shape | 1 lane | 2 lanes | 4 lanes | 6 lanes |
| --- | ---: | ---: | ---: | ---: |
| 3,073 files, ~48 MiB | .186 | .127 | .070 | .089 |
| 9 files, ~96 MiB | .088 | .045 | .053 | .043 |
| 385 files, ~106 MiB | .126 | .075 | .051 | .054 |

[Final-policy runs](phase2-effective-widths.json) report requested **and
admitted** widths, per-run wall, CPU, process-image peak RSS, worker bytes,
throughput and allocated output blocks. E.g. asking for six on the small/mixed
layouts now admits four, not six. Space is the physically allocated final
staging tree (including directories); it is not device write traffic or a
claim about signing/export footprint. The input is never copied by this
extractor. To reproduce on a writable filesystem with the locked MiniZip:

```sh
MINIZIP_DIR=/path/to/Zip/Zip/minizip FEATHER_EXTRACTOR_OUT=/tmp/feather-reader Tests/ArchiveIO/run.sh
python3 Tests/ArchiveIO/bench_workers.py /tmp/feather-reader /path/to/scratch > widths.json
```

Default ArchiveIO tests also exercise FIFO order, queued cancellation and
slot recovery, partial thread-start failures, live pressure reduction, four-
lane CRC/cancel failures and simulated disk pressure after admission and
during writes. Extraction may leave a partial **private** job workspace on
failure; only its owner cleans it up. It never publishes the staging tree.

### Boundaries

- Paths and entry metadata are preflighted. Nested writes use directory FDs
  with no-follow semantics, exclusive file creation and a new private root.
  Split, encrypted or unsupported formats are rejected rather than guessed.
  Only stored/deflated files, directories and safe downward-relative symlinks
  are supported. Backtracking links are refused, including otherwise
  legitimate unusual layouts. Executable modes and file/link bytes are
  retained; this is **not** certificate trust or a successful installation.
- Preflight requires free space for the *logical* payload, metadata estimate
  and reserve (64 MiB in the app). A sparse synthetic file does not bypass
  resource policy. Actual writes and periodic free-space checks can still
  detect storage pressure. Limits: 1,000,000 records; depth 128; name path
  <4096 bytes; writer's in-memory central metadata capped conservatively.
- Output must be in a writable app-owned directory, outside the input app,
  on a filesystem supporting same-volume hard links. The source need not
  be writable. A file provider can materialize data on its own schedule;
  access revocation, device removal, OS suspension, APFS cloning, and real
  signing/installation still need on-device acceptance.
- Non-payload members of the input container are intentionally not copied
  into a new archive. Export preserves app content but does not promise
  byte-identical outer ZIP (headers, compression, ordering and timestamps
  may differ). Do not infer signature validity from matching file bytes.

### Reproduction

```sh
# Portable native tests; also runs actual Swift async read/write/cancel when
# swiftc is on PATH. CI's macOS build checks the Apple-only coordinator.
Tests/ArchiveIO/run.sh
# No external packages/credentials needed if the pinned dependency is present:
MINIZIP_DIR=/path/to/Zip/Zip/minizip Tests/ArchiveIO/run.sh
# Full 4 GiB+ roundtrip, 32 GiB archive offset, 30 GiB declared payload
# budget test, >65535 real records and alternating 1-vs-2 member comparisons:
TMPDIR=/path/with/5GiB-free FEATHER_LARGE_TEST=1 FEATHER_BENCHMARK=1 \
  FEATHER_BENCH_MEMBERS=384 Tests/ArchiveIO/run.sh
# Explicit-only 30 GiB logical full transfer; refuses to run unless actual
# free storage >=35 GiB. NOT a default CI job:
FEATHER_LARGE_TEST=1 FEATHER_FULL_30G=1 Tests/ArchiveIO/run.sh
```

Tests verify the exact locked dependency source checksums and compile the
*production* C bits. Ordinary fixtures check roundtrip data and executable
bits, safe symlinks, read-only sources, no-clobber publication, CRC failure,
cancellation, ambiguous app roots, path constraints, low space and progress
monotonicity. The default suite runs four same-process callers with one
controlled cancellation. Large mode uses authored synthetic inputs only.
The mixed benchmark alternates 1/2/2/1 twice, includes process start in wall
time but not fixture generation or hash validation, with warm overlapping OS
caches on a shared host. Provider, NAND, thermal, compression ratio and file
distribution materially affect results. See `cloud-evidence.json` for raw
measurements; do not extrapolate them as true iPhone or game-package throughput.

The archive library reports bytes of the current measured phase. Scanning
uses 0/0 (unknown denominator). Successful exit requires CRC/size checks,
all workers stopped, and the final operation/commit to have completed.
