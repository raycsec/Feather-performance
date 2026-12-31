# Virtual STORE ZIP64: independent host regression

Run from any directory with Linux Python 3, a C compiler, zlib and OpenSSL
development headers:

    python3 Tests/VirtualOTA/test_virtual.py
    VZIP_GIB=20 python3 Tests/VirtualOTA/test_virtual.py

The test compiles the production VirtualStore.c and hardened tree reader.
A deliberately separate test-only standard-library HTTP server exposes those C
bytes to a real standard HTTP client. It verifies HEAD/Content-Length, bounded
and suffix ranges, exact offsets across local headers and content, central
directory and ZIP64 footer, whole small archive CRC/SHA-256, file permissions,
empty directories, and remote zipfile parsing. It tests source mutation (with
mtime restoration), inode replacement, selected directory detachment (a logical
withdrawal simulation, not an actual device unmount), link escape, cancellation
during preparation and repeated cancellation during delivery. A private staged
tree tests original output mode rather than writable scratch permissions.

The 4 GiB and optional 20 GiB fixtures are sparse but logical contents are read
and hashed completely by the C implementation. Python independently computes the
full logical member CRC, parses ZIP64 directory and reads its tail via 64-bit
HTTP ranges. The fixture allocates only a small sparse extent on disk; the test
does not create a multi-gigabyte archive or transfer all those bytes via HTTP.
Python max_rss_kib_process includes its own interpreter, test buffers and C
index; the separate C index_bytes measures its own bounded index and verification
buffer, excluding the independently bounded safe tree. Both figures are
host measurements, not iOS memory limits.

This exercises ordinary read-only packaging, not executable signature trust. The
resource bytes are synthetic and are not an installable app. It does not test
Swift, Vapor, TLS, NSFileCoordinator, APFS COW, background lifecycle, iOS ZIP64
acceptance or installer trust/confirmation. It does not claim iOS installation
requires no space or that STORE minimizes network bytes. A STORE archive may be
much larger than its compressed counterpart, and the one-time preparation must
read every payload byte. Do not treat a successful HTTP response as an install
result.

## Measured Linux runs (synthetic fixtures)

| Input | Advertised STORE ZIP | C index + block | Extra archive disk | Full preparation |
|---|---:|---:|---:|---:|
| 800003-byte random resource plus tiny files | 800978 B | 262896 B | 0 B | 0.003 s |
| 4 GiB + 123 B sparse | 4294967787 B | 786784 B | 0 B | 4.84 s |
| 20 GiB + 123 B sparse | 21474836971 B | 2883936 B | 0 B | 27.90 s |

The sparse source allocated 4096 B in each large test. The small fully
materialized STORE archive allocated 802816 B; writing that existing byte stream
to the host filesystem and syncing took 0.0004–0.0024 s. That is a comparison
of physical output allocation, not a full compression benchmark or proof of
device-level timing. The 20 GiB case would need 21474836971 B logical archive
space if materialized as a normal non-sparse STORE file. No such file was made.
The two measured Python+C process peak RSS values were 31388 and 33260 KiB.
The small archive SHA-256 was
f3b09d6485d00b9fc6fec65b717a208f98b4aaae5c6d4d11885208ab22fbb506.

A test-only linker wrapper independently verifies the per-block SHA rejection
path. It flips a returned byte from pread/pread64 only after creating a
valid index, and confirms that the wrapper ran, the original inode and times
are unchanged, no corrupted bytes are delivered, and subsequent reads remain
failed. The wrapper is compiled solely in this test command, not in Feather.

## Dense, full-body and full-range ZIP64 readback

[Machine-readable result](linux-dense5-full.json), source `a1a39c9`. Unlike the sparse cases, this original high-entropy 5 GiB + 123 B member physically allocated 5,368,717,312 B and was read end-to-end twice through loopback. A complete 5,368,709,880 B virtual ZIP was received by a streaming HTTP client (9.06 s); Python's independent standard ZIP reader then reread the complete member over 1,281 range-reader chunks (16.64 s), verifying source SHA-256 and CRC. Preparing/sealing the production native index took 5.88 s; the index plus its verification buffer used 917,936 B, not the entire process RSS (36,272 KiB). No local complete ZIP/IPA was written. These single observations are not an A/B performance comparison or a claim about physical iOS signing or installation.

Reproduce on a disposable, sufficiently large volume: `python3 -B Tests/VirtualOTA/dense_stream.py --work-parent /path/to/disposable/work --gib 5 --allow-dense --out /path/to/report.json`. Explicit dense 20/30 GiB variants need additional space; the script enforces an 8 GiB reserve. Neither was run on this 20 GiB computer.

### Deep-directory byte-range regression

The immutable tree is still checked member-by-member before/finally during
virtual OTA serving. A retained stack of at most 64 directory FDs now avoids
reopening the full ancestor chain for every sibling during each validation.
Every visited leaf is opened from an already verified directory with its
original flags and checked against its exact captured stat; each retained
directory is checked at entry, then checked against its pinned parent/name at
exit. Grant selection/uniqueness and source checks remain in effect. All
temporary FDs close on failure/cancel. If FD headroom is inadequate, the
original constant-FD full traversal is retried, not a subset or unchecked
success. The socket/OS policy and full block hashes are unchanged.

Reproduce on Linux with Git history using
`python3 -B Tests/VirtualOTA/verify_range_cost.py --base 6973c1e --out /tmp/range.json`
(choose a new output path). The bounded no-history regression `--regress-only`
also runs in `Tests/ExternalAppTree/run.sh`. It tests interrupted and successful
generation validation under descriptor scarcity and moving a normal directory
while referenced; no real app contents used.

Eight interleaved pairs on the same warm synthetic bundle (512 files below a
10-level parent chain plus a 4 MiB member, 4,815,762-byte STORE archive):
eight 32-byte **HTTP ranges** went from 74.21 to 10.64 ms (108 to 752 requests/s);
a **full HTTP GET** went from 25.07 to 16.63 ms (183.2 to 276.1 MiB/s).
Median process CPU for the eight ranges was 64.81 to 11.77 ms, full GET CPU
27.59 to 20.75 ms. Whole test worker RSS median 29,816 to 29,632 KiB (not a
memory optimization claim); the FD/high-fan-out tradeoff is described above.
Raw [paired results](deep-range-linux.json) use the production C archive and
real loopback HTTP with a Python adapter. All pairs returned identical SHA and
passed independent ZIP CRC. These numbers do not predict encrypted transport,
on-device storage, shallow resources, real iOS signing or installation; tiny
ranges in a deep, high-fanout tree are intentionally the targeted case.
