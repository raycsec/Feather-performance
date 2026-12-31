# Local OTA without a materialized IPA (experimental, opt-in)

In **Library → App folder in Files → Use once**, select the experimental
streaming switch *before* installing with the existing signature or signing with
your chosen identity. It is initially off and is not offered for the paired
method. The signed app bytes must be yours or authorized. No library entry,
permanent bookmark, new signing identity, trust root or paired API is created.

- **Already signed:** the Files scope, coordinated read and pinned source survive
  sheet dismissal, handoff and legitimate HTTP retries. Keep the source attached.
- **Sign once:** the usual review and selected key/profile still apply. Signing
  must succeed on an isolated private tree. With supported same-volume APFS
  clones, unchanged extents can be shared and the completed private tree is
  served directly, not written back. Original modes are recorded in the virtual
  ZIP, not the temporary write permissions. A full private staging copy, when
  cloning is unavailable, requires explicit permission and space; this does
  not implement arbitrary live overlays spanning unrelated volumes.
- **Fallback:** turn the experimental switch off and start a new operation to
  create the regular temporary (compressed) IPA. The app never silently converts
  a failed virtual attempt into a large disk copy. A paired install always needs
  its existing file. The system still needs free space to receive, verify, stage
  and install. No promise of zero total disk use or unchanged network size.

## What is sealed

The active completed tree must pass portable metadata/path and declared
bundle/executable checks. The virtual-install factory also rejects encrypted,
unsigned or structurally incomplete native images, including undeclared members;
structural checks are **not** trust or cryptographic signature validation.
The platform remains the installation authority. Unsupported layouts fail
closed, which can also reject legitimate apps outside this conservative profile.

`VirtualStore` reads all admitted file bytes once during preparation (including
holes), calculating each member CRC-32 and SHA-256 per 256 KiB block. Known
header positions, member lengths, Unix modes and block digests form an in-memory
index capped at 32 MiB including its one verification block. The separately
bounded safe tree, allocator, per-response buffers and system I/O are additional.
An oversized index, missing access, or insufficient memory fails preparation.

The reader synthesizes STORE local headers, central directory, and ZIP64 fields
where required. It opens members from pinned directory descriptors, rejects
links/identity drift, and checks a complete block against the sealed digest
before returning any requested slice. Two readers share a serialized verifier.
Source I/O or validation failure ends the virtual generation, refuses future
ranges, and discards the failed buffer. Full hierarchy generation checks precede
streaming and the final body write of each response. This can make repeated tiny
ranges over directories with many entries expensive. No hashes or index survive
a transfer. STORE can increase network read volume compared to a deflated IPA.

`OTAPayload` uses the existing backpressured loopback TLS server and counted
response; a range may span header/file/directory/ZIP64 boundaries. HEAD uses the GET
headers without consuming coverage (see the pinned Vapor [router](https://github.com/vapor/vapor/blob/236025b6a213f372f81b732ff792f95789c089d4/Sources/Vapor/Responder/DefaultResponder.swift)
and [response encoder](https://github.com/vapor/vapor/blob/236025b6a213f372f81b732ff792f95789c089d4/Sources/Vapor/HTTP/Server/HTTPServerResponseEncoder.swift)).
Client disconnect alone is retryable; changed sources are not. Cancellation,
timeout or source failure stops admission, cancels tree work and releases the
private workspace after in-flight readers are finished. HTTP coverage **does
not certify installation**.

## Acceptance boundary

See [independent portable measurements](../Tests/VirtualOTA/README.md) and
[transport regression tests](../Tests/OTATransport/README.md). Host loopback
tests do not exercise iOS or the production TLS router. Before recommending any
default change, build the actual Apple target and verify on a supported device:
a small authorized signed app and freshly reviewed signed result, pre-existing
trusted TLS identity, HEAD, full/partial and repeated ranges, system prompt,
cancel/reject, Files provider withdrawal, low space, memory pressure, background,
and workspace/lease cleanup. Include a ZIP64-sized authorized example if
available, comparing installed bytes/capability outcomes with the materialized
baseline. Do not publish a user's certificate, app, secret URL or identity.

[Fully allocated 5 GiB + 123 B test](../Tests/VirtualOTA/linux-dense5-full.json): native pre-seal 5.88 s, streaming full ZIP HTTP body 9.06 s, independent full ZIP member range readback 16.64 s. No whole IPA on disk. This is a Linux loopback test, not a device or native TLS acceptance result.
