# Independent P3 directory review
Run against the checked-in production tree implementation, without an Apple SDK:

    cd Tests/P3DirectoryReview
    PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v

The tests use only disposable synthetic application shells created inside a
new temporary directory. They never use a real application, code signing
identity, provisioning profile, account or device. They do not perform app
installation. The generated Mach-O header is deliberately incomplete and is
not executable. The valid filesystem layout is independent of that invalid
executable. A genuine signer/installer must refuse it.

Coverage:
- nested app, extension and multiple nested frameworks; duplicate and empty
  resources; read-only source; unchanged source mode/content/link count/inode;
- independent clone/fallback staging through production C ABI, byte count and
  progress monotonicity, writable isolated destination and no source changes;
- source mutation, selection replacement and cancellation after the first
  measured staging write/clone; no partial destination retained;
- logical 20/30 GiB sparse lengths, physical allocation below 1 MiB and marker
  beyond the 32-bit boundary. The sparse sentinel check is **not** whole-file
  verification, a 20/30 GiB full read, measured throughput, or Apple clone proof.

For device picker testing, use a fresh directory to generate a fixture:

    python3 fixture.py /tmp/new-qa-fixtures --sparse-gib 20

The destination must not exist. Make a separate disposable 30 GiB fixture if
required, and transfer only under the tester's explicit supervision (a transfer
may expand sparse holes). Use a tester-controlled Files provider; perform native
single-package and folder selection, denial and access revocation tests, then
inspect the same generation against the original metadata and marker samples.
Do not send this synthetic header to the installation interface. A separate
lawfully owned, tester-created executable signed with the tester's own
appropriate identity is required for end-to-end signature/install acceptance.
No device or APFS results are implied by these Linux tests.

Optional production one-use ZIP producer tests require an existing checked-out
Minizip source matching the checked-in dependency digests:

    MINIZIP_DIR=/path/to/pinned/minizip PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v
    FEATHER_P3_FULL_SPARSE=1 MINIZIP_DIR=/path/to/pinned/minizip PYTHONDONTWRITEBYTECODE=1 python3 -m unittest -v test_direct_package.DirectPackage.test_sparse_zip64_full_stream_20_and_30

The opt-in test actually streams both 20 and 30 GiB synthetic sparse logical
contents and decompresses through the final marker/CRC; it creates temporary
ZIP64 output, not expanded data. It prints elapsed producer time and logical /
allocated output lengths. These are compressible zero-hole fixtures and must
not be extrapolated to a real 20/30 GiB application or APFS clone cost.
