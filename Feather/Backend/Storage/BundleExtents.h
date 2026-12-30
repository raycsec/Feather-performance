#pragma once
#include <stdint.h>

typedef struct {
    uint64_t files_cloned;
    uint64_t logical_bytes_cloned; /* Not a measurement of free space. */
    uint64_t same_clone_family;
    uint64_t compared_bytes; /* Logical offsets actually read from both descriptors. */
} FeatherExtentStats;

/*
 * One exclusive, unpublished operation workspace; one read-only library
 * candidate. Paths below each trusted sandbox root must be relative. No
 * symlink component below those roots is followed. Optional optimizations
 * are misses, not errors. A nonzero errno means DO NOT publish the stage.
 */
int feather_compact_bundle(const char *temporary_root, const char *work_name,
                          const char *app_relative, const char *documents_root,
                          const char *candidate_relative, const char *scratch_name,
                          int (*cancelled)(void *), void (*progress)(void *, int64_t, int64_t),
                          void *context, FeatherExtentStats *stats);
