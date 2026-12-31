#pragma once
#include <stddef.h>
#include <stdint.h>
// Callers own the returned directory FD or malloc'd data; -1 / NULL on miss.
int fpc_directory(const char *absolute_root, const char *relative, int create);
uint8_t *fpc_read(int directory, const char *leaf, size_t maximum, size_t *length);
int fpc_usage(int directory, const char *leaf, uint64_t *logical, uint64_t *allocated);
// Direct regular single-link slots only; never recurse into user directories.
int fpc_totals(int directory, uint64_t *files, uint64_t *logical, uint64_t *allocated);
void fpc_digest(const uint8_t *data, size_t size, char hex[65]);
// Move from trusted private staging to Files iff destination does not exist.
int fpc_move_exclusive(int from, const char *source, int to, const char *dest);
// Caller has durably journaled 'name' in its private pending set. Capture one
// managed slot before verification, never recursively delete. Retry is safe.
int fpc_reclaim(int pool, int quarantine, int recovered, const char *name,
                const char *expected_hex, const char *recovery_name);
// Returns positive allocation only after actually unlinking a verified inode.
int fpc_reclaim_measured(int pool, int quarantine, int recovered, const char *name,
                         const char *expected_hex, const char *recovery_name, uint64_t *removed);
// Conservative candidate filter only: anonymous raw repo URLs with identical
// owner/repository. A successful HTTP/image check is separately REQUIRED.
int fpc_public_icon_pair(const char *source, const char *icon);
int fpc_same_directory(int first, int live);
