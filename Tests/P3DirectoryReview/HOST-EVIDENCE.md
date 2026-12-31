# Host evidence — P3 independent direct temporary IPA review

Environment: Linux host, production external tree and native one-use ZIP
producer compiled against the pre-existing pinned Minizip 2.1.2 source; source
files and inputs generated locally by this test. No network, real app contents,
certificate/profile/key, Apple SDK, simulator, or device.

## Actual 64-bit sparse stream + decompression

A hardened producer variant (workspace ownership and portable metadata
validation present, before the later staged-mode serialization addition) was
compiled and exercised with:

    FEATHER_P3_FULL_SPARSE=1 MINIZIP_DIR=<existing pinned dependency> \
      PYTHONDONTWRITEBYTECODE=1 python3 -u -m unittest -v \
      test_direct_package.DirectPackage.test_sparse_zip64_full_stream_20_and_30

Both measured runs create only the temporary IPA, stream all logical input
bytes in bounded chunks, read the ZIP64 central directory, verify declared
uncompressed member size above 32 bits, then decompress to EOF and validate
CRC/final sentinel. Source before/after inventory matches inode, mode, link
count, size, full hashes of small members, and first/last sentinel samples
of large members (not a full independent hash of the sparse member).

| Fixture | Logical input bytes | Temporary IPA length (B) | IPA allocated (B) | Source tree allocation (B) | Producer time | Logical throughput |
|---|---:|---:|---:|---:|---:|---:|
| 20 GiB + 17 B sparse resource + small app | 21,475,035,977 | 93,715,665 | 93,716,480 | 241,664 | 46.547 s | 440.0 MiB/s |
| 30 GiB + 17 B sparse resource + small app | 32,212,454,217 | 140,570,093 | 140,570,624 | 241,664 | 59.288 s | 518.2 MiB/s |

Both sizes passed; overall test elapsed 183.040 s, including decompression
and CRC readback. These are file allocation counts via st_blocks x 512 after
publication (not physical device-wide peak allocation). Source tree excludes
the root directory itself. The producer uses one exclusive partial file and
publishes that same inode; no extracted tree, no CAS objects, no second durable
archive on the direct existing-signature route. Packaging test directly invokes
the output primitive after synthetic layout admission, not a device installer.

Earlier production-primitive iteration also passed both sizes (20 GiB:
55.142 s / 371.4 MiB/s; 30 GiB: 69.446 s / 442.4 MiB/s, 204.735 s total).
These are deliberately sparse zero holes and extremely compressible content.
No speed or capacity projection to a user's large application is warranted.

## Small final regression

After the later mode-preservation change, rebuilt tests against current
native code: 13 passed; one opt-in large test skipped in the small-only
invocation. Coverage includes exact CRC and full content matching for the
small tree, cancellation/no partial publication, selected source mutation,
root replacement, explicit reserve rejection, synthetic encrypted nested
header and encrypted second fat slice rejection, prospective changed private
stage bytes with original POSIX permissions restored to the ZIP, and writable
isolated staging without changing source inode/content/mode/link count.

Unverified: device Files/package selection UX, security-scoped bookmark
revocation/expiry, actual iOS APFS clone behavior and peak allocation under
signature edits, real lawful signing/review with a tester's own identity, OTA
transport or paired install on a physical device, iOS acceptance. A structural
signature hint, fixture packaging, and even transport delivery are not a trust
or installation verdict.
