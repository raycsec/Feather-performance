# Storage verification

The import hook operates on a **completed, unpublished** Payload (or its .app);
the signing hook operates on a completed, unpublished .app. Both keep the present
ordinary directory layout. No existing installation, external archive, certificate,
or published library version is a compaction destination.

* **Candidate and cost:** comparison is by relative filename against one known
  base or one recent same-named app in Signed/Unsigned, then by size, then by
  the actual full bytes of an isolated candidate snapshot. A filename, size or
  hash is never proof of equality. There is no whole-library content index.
  Files under 4 KiB, moved resources, unrelated paths, xattrs/resource forks,
  non-ordinary flags/modes, multiply-linked staged files and symlinks are
  conservative misses. If existing APFS clones belong to the same family they
  can be left alone (even if some blocks have diverged); this shortcut never
  substitutes a file.
* **Sharing:** only success of the native clone operation can publish a clone.
  Every published resource has its own inode; modifying or deleting either
  version does not modify its peer. Permissions, group/owner, archive mtime,
  and on Apple birth time, security metadata and protection class are checked
  or restored before atomic replacement. Directories retain their original
  archive mtimes. Logical names/bytes remain unchanged, not necessarily the
  file ID, ctime, free-space reading, or byte encoding of an entire ZIP.
* **Worker budget:** a process-wide budget admits one disk-compaction job at a
  time. Its caller and up to one helper compare independent files in batches of
  at most 24 names; data buffers stay at two 64 KiB buffers per lane. No random
  reads from external document providers. A stage-only census counts eligible
  regular files; throttled updates count completed checks (including misses),
  not guessed bytes or a fabricated end-of-job percentage. Cancellations are
  checked between files and inside large comparisons. Logs distinguish
  compared bytes, logical bytes cloned, and already-related files.
* **Failure:** unsupported filesystems, metadata mismatches and lack of clone
  space leave the staged file in place. No hardlink fallback. After a rename,
  an unrecoverable directory timestamp restoration failure aborts publication.
  Each scratch file lives outside Payload/the .app in its owner job. After a
  crash, discard that entire private job and retry from the untouched input;
  do not resume a half-finished stage. There is no canonical file, refcount
  database or separate compaction cache to periodically prune: the filesystem
  reclaims blocks on release of the last ordinary clone. Compressed archive
  containers themselves are not deduplicated by this module.

Run `python3 Tests/Storage/test_extent_store.py` and
`python3 Tests/Storage/test_store_startup.py`. The suite verifies source and
result manifests, changing binaries/ordinary resources/signature envelopes,
concurrent stages, a deterministic two-worker overlap, factual progress, lack
of shared writable inodes, deletion independence, links, resource attributes,
ENOSPC, cancellation and process death.

On APFS/macOS, the native test requires positive sharing, prints clone logical
bytes and (when supported) the filesystem's private-size change for the large
asset. An independent ad-hoc-signed macOS fixture must still pass
`codesign --verify --strict`. On non-cloning volumes the native test checks the
unchanged fallback; a separate test-only copy primitive exercises the positive
verification path but does **not** demonstrate physical savings. An OpenSSL
fixture verifies a real detached CMS manifest where available; it is not an
Apple app signature. The Swift integration test (when `swiftc` is available)
exercises all three live-hook path shapes against isolated fixture roots.
Neither these tests nor object sizes alone measure speed or free-space savings
on a real iPhone. Use matched physical-device trials for those conclusions.
