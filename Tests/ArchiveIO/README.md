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
progress counters are checked at 64-bit width. Workers use 256 KiB output
buffers. Large all-zero regular-file blocks can become sparse holes with
their logical content/size unchanged. No arbitrary shell or external file
reference from the archive is executed.

For imports of at least 16 MiB with at least 4 MiB of independent member data
on *each* side, two independently opened ZIP handles decode disjoint members
on separate CPU threads. A single DEFLATE stream cannot be split this way.
The process shares two native codec slots across imports and exports. Jobs
can cancel while waiting. Small/single-heavy-member inputs stay serial; on
Apple platforms low-power mode, serious/critical thermals or a single active
CPU also select one lane at operation start. Each reader walks the central
directory in source order and chooses a deterministic byte-balanced lane,
rather than retaining a large pointer table. This trades a second metadata
pass for bounded RAM. Export is serial per ZIP (independent exports can run
together within the cap). System zlib, CRC, filesystem I/O and hardware-
assisted paths provided by the OS are used **as available**; no GPU codec or
measured iPhone hardware acceleration is claimed.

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
