# Local packaging and Files acceptance

From the repository root:

- `python3 Tests/Distribution/test_packaging.py` tests publication ordering and refusal cases with stand-in tools. It does not validate Apple signatures.
- In a Mac checkout with pinned submodules, `make iphoneos` runs the verified adapter preparation, builds the Release iPhoneOS product with Xcode signing disabled, then locally ad-hoc signs nested code, the Live Activity, and the host in that order. It verifies integrity and packages without modifying the signed bundle. `make SIGNING=unsigned` skips manual signing; the linker may still have produced ad-hoc Mach-O signatures. Neither mode embeds a provisioning profile or promises device installation. Mac Catalyst is a separate `make maccatalyst` target.

## Device checks (not simulated by the portable tests)

1. Library → + → Sign from Files → choose an app you own from a read-only drive. Keep a device-side copy of the source digest outside Feather. Start another library import before the first finishes. A successful unsigned selection must open signing options for **that selection**. Cancel/failure/deletion must never sign or install some other item.
2. Repeat with a provisioned signed package. The app should explicitly offer installing with the existing signature or re-signing. A detected signature is not a trust or device compatibility result. Check the source size and digest after import, signing and installation; writing to the provider is never needed.
3. Choose Continue in Library while importing and visit another tab. The job should continue with global progress; it must not open an unsolicited signing/installation sheet later. Test optional “Install After Signing” with two sign jobs; only the actual signed result may open.
4. In Installation → Local HTTPS → Import localhost TLS identity, select your own trusted localhost chain and matching private key. A mismatch, denied provider access, oversized or unreadable PEM, or untrusted localhost leaf must not replace a known-good pair. Confirm the private copy is absent from Files, and that package signing identities and TLS identities cannot substitute for each other. Without a trusted localhost identity, explicitly select an authorized paired installation or stop.
5. Upgrade a library whose old signing options enabled now-unsupported modifications. The normal signer should keep supported naming, icon and post-sign preferences and offer only standard provisioning with the user's identity. Verify failure with missing/expired identities and normal OS checks.
