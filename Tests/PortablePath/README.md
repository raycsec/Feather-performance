# Portable names, immutable path bytes

Input/archived spelling is the original UTF-8 byte sequence. Never use a
comparison key to open, merge, rewrite, sign or display a file. Per component,
compute [Unicode §3.13, D145](https://www.unicode.org/versions/Unicode15.0.0/ch03.pdf)
canonical caseless keys NFD(full default casefold(NFD(s))). It covers names
such as Chinese/Japanese resources, decomposed accents, Hangul and expanding
case mappings. The key is independent of the host locale. Reject siblings with
equal keys; APFS is not universally case-sensitive and a destination may use
a different policy than the source. Absence of a portable conflict is not a
guarantee that every provider accepts the file. Check all no-clobber writes.
Directory scan sorts cached keys; the direct archive index preserves raw path
bytes separately, sorting keys component-wise for DFS. Staged Unicode ZIP
extraction independently proves explicit and implicit directory spellings before
writing (bounded metadata; refuse when the proof cannot fit). ZIP bit 11 is
required on non-ASCII names; do not guess CP437, transcode names or rely on an
optional Unicode extra. Native and virtual writers encode UTF-8 with bit 11.

## Limits

Only a single, printable, well-formed UTF-8 component up to 255 bytes, pinned
to assigned UCD 15.0.0 scalars. Reject controls, private-use/format/unassigned
characters, default ignorables, path separators and their compatibility forms,
colons, final dots/spaces and traversal. Compare only canonical caseless, not all
visually similar script characters. Maximum precomputed key storage is bounded;
directory count, path length, generation, mode, link, CRC and space guards
remain enforced. API-specific Apple identifiers are still ASCII where required.
Source profile/Unicode feature changes require updating the collision policy
and its conformance tests together; never rewrite stored names on upgrade.

## Reproducibility

`Tests/PortablePath/generate.py` (CPython 3.12, Unicode 15.0.0) reproduces the
header using `unicodedata` and full `str.casefold`, without taking
dependencies on private Apple frameworks, runtime dynamic loading, or host
locale/ICU version. Algorithmic Hangul decomposition avoids large tables.
Generated arrays are hidden coalescible constants shared across linked native
units. Unicode license: `ThirdPartyNotices/UnicodeData.txt`. Only regenerate
from the agreed database version. Key transforms use fixed per-component
scratch only on the non-ASCII path and do not allocate during sort comparison.

Run `python3 -B Tests/PortablePath/test_keys.py`. Additional product tests:
ExternalAppTree (including original names/alias pairs); external native
snapshot commit/restore; staged/streaming IPA paths, actual crash and
checkpoint resume for a UTF-8 member; ordinary/virtual ZIP payload bytes,
standard-reader CRC and UTF-8 flags. Fixtures are generated and synthetic.
These tests do not assert equivalent behavior of all Apple file providers,
actual iOS signed installation or any device performance uplift.
