#ifndef FEATHER_EXTERNAL_RUN_H
#define FEATHER_EXTERNAL_RUN_H
#include "../../Utilities/ExternalAppTree/FeatherExternalAppTree.h"
#include <stdint.h>
// Structurally recognized signature candidate only; system must verify trust.
int fe_run_signature_candidate(const FEAppTree *, uint64_t index);
// Refuse encrypted, malformed or unsupported Mach-O images before re-signing.
// Non-Mach-O resources are untouched; all slices of a fat executable are examined.
// Also require a structural signature candidate on every recognized native image,
// including nested/undeclared code. This never validates platform trust.
int fe_run_check_signed_candidate(const FEAppTree *, fe_app_cancel_cb, void *);
int fe_run_check_unencrypted(const FEAppTree *, fe_app_cancel_cb, void *);
// Sum recognizable Mach-O file lengths for conservative private signing scratch.
int fe_run_signing_bytes(const FEAppTree *, fe_app_cancel_cb, void *, uint64_t *);
// Requires an already-created, isolated app-owned workspace; destination
// exclusively published as Package.ipa after final generation validation.
int fe_run_package(const FEAppTree *, const char *appName, const char *workspace,
                   uint64_t reserve, int compression, fe_app_cancel_cb,
                   fe_app_progress_cb, void *);
// For a newly signed private tree, read the private result bytes, but serialize
// original POSIX permissions for corresponding admitted files/directories.
int fe_run_package_staged(const FEAppTree *active, const FEAppTree *original, const char *appName,
                          const char *workspace, uint64_t reserve, int compression,
                          fe_app_cancel_cb, fe_app_progress_cb, void *);
#endif
