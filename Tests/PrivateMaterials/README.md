## Private credential migration

Run `bash Tests/PrivateMaterials/run.sh` with Swift 6.1+ on Linux or macOS. It creates
temporary synthetic data only. Darwin also reopens a synthetic SQLite Core Data store;
the tests never add an identity to anyone's Keychain.

- New certificate/profile files, the pairing record, and manually configured OTA material
  live under Application Support/FeatherPrivate, not in Files. iOS uses complete file
  protection; identity operations can be unavailable while the device is locked. PKCS#12
  passwords are nonsynchronizable, device-only, when-unlocked Keychain items.
- Existing UUIDs, Core Data relationships, and selected identities are not rewritten. A
  migration publishes a complete group, rereads and compares exact bytes, syncs the
  namespace, then retires only a verified original. On conflict or lock failure, keep
  the originals; do not delete them to silence the warning. Unlock/reopen and review
  manually before choosing files again. Files picked from other locations aren't consumed.
- Legacy standalone TLS files are quarantined, **not trusted**. Even a migrated manual
  identity must pass normal system trust, hostname, and key checks in the OTA installer.
  The pairing import uses the pinned platform reader to check the selection before replacing
  a working file; connecting still requires normal device authorization.
- This does **not** purge historical device/computer backups, overwrite physical flash
  sectors, or revoke previously exported credentials.

On an authorized test device verify Files visibility, protection after locking/unlocking,
manual selection/cancellation, normal pairing and signing, and lack of certificate/password
data in logs or Live Activities. Use disposable test identities, never upload credentials
to CI. These system-level results are distinct from portable regression tests.
