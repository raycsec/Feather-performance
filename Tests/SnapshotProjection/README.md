# Bounded import projection

Run `python3 -B Tests/SnapshotProjection/test_projection.py` with Swift, a C
compiler and zlib (also libcrypto on Linux). Set `SWIFTC` to select a compiler.
For the real 4+ GiB sparse-file fixture set `FEATHER_LARGE_PROJECTION_TEST=1`.
All packages, structures and damaged test objects are locally generated.

The tests execute the production Swift projection and native snapshot/format
readers. They check atomic publication and cancellation, generation mismatch,
metadata/artwork limits, staged-tree absence, untouched object corruption
versus corruption in touched objects, and a damaged manifest. A direct
transaction fixture never creates an .app source; the fixed-window FAT64 probe
reports offsets and aggregate bytes. The optional sparse case captures an
actual executable whose Mach-O slice begins beyond 4 GiB, verifies the entire
snapshot, deletes its input tree, then locates the slice and constructs the UI
projection. No App Store, device installation, signing identity, or executable
code is involved.

A candidate marker is a structural UI hint only. Range reads verify the sealed
member recipe and touched objects, not unrelated data. Unknown structure defers
to ordinary import inspection; it is not a negative trust or signing verdict.
