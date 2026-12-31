# Direct snapshot IPA export

Run `Tests/SnapshotIPA/run.sh` (C compiler, Python 3, zlib, OpenSSL development headers on Linux; CommonCrypto on Apple systems). If Swift is available, the script also compiles and runs the real Swift bridge and C writer. Set `MINIZIP_DIR` to an existing pinned Zip 2.1.2 `Zip/minizip` checkout to run offline. All member data, signatures and snapshots used by this suite are synthetic.

The writer receives entries under a shared snapshot lease. It never restores a bundle directory. It opens a single 0600 provisional file in the private destination directory, writes to that exact descriptor, and publishes it without replacement only after all file/object/manifest checks, ZIP finalization, file synchronization, disk-watermark and cancellation checks pass. The directory must not be inside the store. The caller owns the published IPA lease. An abrupt process termination can leave a provisional file in that job's private workspace; startup cleanup is the workspace owner's responsibility. CAS replay, MiniZip's capped central directory, zlib and the kernel have their own bounded working buffers; this is not zero-copy.

The default test deletes the source tree before export. It validates the two versions' shared physical object references, distinct file contents, SHA, ZIP CRC, executable modes, timestamps, empty files/directories and a relative symlink. While a read is deliberately paused it checks the destination contains only one provisional file and that GC waits for the lease. It verifies no publication after object or manifest seal corruption, an unsupported entry, disk watermark rejection or cancellation. No external file is executed. The conservative IPA profile rejects special permission bits, ambiguous paths and upward symlinks rather than rewriting them; Unix permissions and file data are encoded, not device-specific ACLs or file protection settings.

Compression values `0/1/-1/9` retain store/fast/default/best semantics. Adaptive `-2` looks only at a short prefix from the first already-verified chunk. Recognized compressed formats are stored, others use fast deflate. A real PNG disguised as JSON and actual text disguised as PNG must produce the expected ZIP methods and identical decoded bytes. No extension-based inference, whole-file pre-read, or blanket speed claim.

Set `FEATHER_LARGE_SNAPSHOT_TEST=1` to capture a sparse synthetic file of **4,295,032,833 bytes** and export it after removing the source. The independent ZIP reader must report a ZIP64 member and consume all decoded bytes, checking both CRC and full SHA against the known stream. Repeated zero blocks keep disk use small but do not model throughput or savings on real apps. This suite does not establish Apple codesigning or installation success.

## Live encoder yield

The app uses `FARWriteSnapshotIPAWithLease` under its already-admitted codec
lease. When replay is progressing, member/chunk callbacks recheck admission at
approximately 250 ms **or** 4 MiB intervals. A waiting peer asks a wide writer
to retain only one slot; thermal/memory ceilings can also shrink in steps.
Slots are not returned until ordered in-flight fragments have reached the same
private ZIP and the surplus workers have joined and freed their per-lane
buffers. Any unsubmitted partial block, byte order, continuation dictionary,
CRC and logical size are retained. One worker can finish a large current raw
member; later members use the serial path. Width never grows again for that
lease. Cancellation/emit failure aborts instead of restarting the member.

This does not preempt blocked filesystem calls or grant extra time while iOS
suspends the process. Admission remains subject to the **aggregate** safety
ceiling (a pressure ceiling of one can legitimately keep a peer waiting).
Returned slots and freed allocations do not prove an immediate RSS drop.
The explicit-width standalone `WithWorkers` API still has no such governor.

The small `yield.py` fixture exercises the real leased writer with the native
FIFO and a single multi-MiB member. Test-only counters observe the real
pthread joins and slot-buffer frees before a peer gets five released slots;
a second run reduces 6→3→1 using an injected pressure signal. Both independently
inflate the ZIP, check CRC, SHA-256, permissions and timestamp. Cancellation
during drain must leave no IPA/partial file and all six slots reusable.
The raw-fragment tests also force reductions at unaligned chunk boundaries.

## Transient shared delivery

A producer key includes the published version UUID, expected manifest generation,
actual ZIP level, signing-row category and writer revision. A 32-byte seal lookup
only identifies a flight; the *full* canonical snapshot replay must reproduce
that generation before the ZIP is published. No shared state is created for
Files sources or mutable legacy .app trees. Sessions reserve before I/O admission
so a constrained queue can keep its specific awaited result; the pool does not
retain idle results. Dropping the last waiting lease signals cancellation; the
writer cleans up after it returns from its current bounded I/O/FS call (not a
promise of an OS cancellation deadline). Success goes away at last release.

An exclusive Files export moves its owned inode. Overlapping readers require a
distinct user inode: APFS clone if available, otherwise 64 KiB streaming copy,
checking ~64 MiB free reserve every MiB. The fallback temporarily costs one
additional IPA length; a clone may consume blocks later as the **user's** copy
changes. The only persistent target is the app's own Documents/Archives, with
exclusive atomic publication: never an arbitrary Files/provider cleanup path.
No archive-compression or endpoint timing is predicted from a file extension.

The shared smoke stage of `run.sh` uses 12 reservations, cancellation of
two independently, real CAS→MiniZip I/O, a queued reader, separate UUID,
generation, compression and signing-category controls, export/cancellation/
collision and a final-lease move. The exported inode is edited while the
original must remain byte-identical; Python independently reads/checksums the
sole export. Case-specific timing includes a deliberate 100 ms synchronization
barrier and is not a device benchmark. Darwin clone, memory pressure and iOS
transport behavior require Apple hardware.
