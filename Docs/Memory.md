# Optional memory capabilities

Feather reads ZIP64 archives as streams. A 30 GB logical input is not a 30 GB
memory allocation. Disk space for extracted content is still necessary. Neither
the default app, Catalyst build, widget nor public CI artifact requests either
optional capability. Do not attach these claims to other apps.

**Device-only opt-in, for your own development team.** Configure an explicit
host App ID in Xcode / Apple Developer. Request Increased Memory Limit and
Extended Virtual Addressing for the host; if Apple does not authorize either,
use the default build. Obtain and install matching Apple Development profiles
for your host and its separate `<bundle-id>.activity` widget. The widget must
not request the memory capabilities. Use a common permitted device and signing
identity. Keep the profiles, identities and pairing files on your signing Mac.

After the pinned dependencies and normal project preparation, check first:

```sh
python3 Scripts/build-with-memory-capabilities.py --check-only \
  --team "$MY_TEAM" --bundle-id "$MY_HOST_ID" \
  --host-profile "$MY_HOST_PROFILE" --widget-profile "$MY_WIDGET_PROFILE"
```

To build, remove `--check-only` and add
`--derived-data "$HOME/Library/Developer/Xcode/DerivedData/FeatherMemoryDev"`.
The tool generates a temporary host entitlement request **only after** checking
both profile fields, dates, explicit IDs, team, common device and development
identity. It delegates signing to Xcode, validates that the products embedded
the supplied profiles and inspects the signed claims. It never installs a
profile, exports a key or uploads the result. Profile field inspection alone is
not a trust or install decision: Apple's tools and the device remain
authoritative. If signing fails, correct the provisioning, not the signatures.

**Runtime.** Each heavy-job admission and each new archive operation samples
public per-process available memory. It does not infer memory from a plist.
Unknown or less than 512 MiB of headroom, fewer than two active cores, Low Power
Mode, non-nominal thermal state or a memory warning within the previous 120 s:
one lane, 64 KiB stream buffer. Otherwise, keep 256 KiB archive stream buffers.
Ordinary single-stream hashing, direct capture and explicit serial encoding are
not split. For staging extraction / adaptive snapshot encoding the codec ceiling
is 2; with at least 6 active cores and 1 GiB process headroom it is 4; with at
least 8 cores and 2 GiB it is 6. These are conservative policy thresholds, **not**
hardware model detection or guaranteed grants. A process-wide FIFO lease,
archive shape and storage checks can reduce actual staging lanes; see the
[calibration, tests and limitations](../Tests/ArchiveIO/README.md#phase-2-width-evidence).
These are buffer/parallelism ceilings, not total RSS targets. No single DEFLATE
stream is split; no full-file memory mapping or assumption of VA-as-RAM.

`bash Tests/Memory/run.sh` checks synthetic headroom, valid *field shapes* and
fail-closed branches without using real profiles or signing anything.
`Tests/ArchiveIO/run.sh` exercises the actual production reader/writer. Real-device
validation is separate: compare equally sized inputs and storage headroom,
observe peak memory, elapsed time, pressure and output integrity with/without
legitimate grants. Extra physical memory and background runtime are not guaranteed.

Apple: [Increased Memory Limit](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.kernel.increased-memory-limit)
(iOS 15+), [Extended Virtual Addressing](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.kernel.extended-virtual-addressing)
(iOS 14+), [process memory headroom](https://developer.apple.com/documentation/os/os_proc_available_memory)
(iOS 13+) and [provisioning profiles](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles).
Host deployment floor remains iOS 16.0.
