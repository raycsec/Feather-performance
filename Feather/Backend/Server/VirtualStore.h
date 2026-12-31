#ifndef FEATHER_VIRTUAL_STORE_H
#define FEATHER_VIRTUAL_STORE_H
#include <stddef.h>
#include "../../Utilities/ExternalAppTree/FeatherExternalAppTree.h"

typedef struct FEVirtualZip FEVirtualZip;
// The caller owns a scoped, coordinated read lease on the tree THROUGH close.
// This is a byte source, not a signer, trust verifier or installation decision.
int fe_vzip_create(const FEAppTree *, fe_app_cancel_cb, fe_app_progress_cb,
                   void *context, FEVirtualZip **out);
int fe_vzip_create_staged(const FEAppTree *, const FEAppTree *, fe_app_cancel_cb, fe_app_progress_cb, void *, FEVirtualZip **);
uint64_t fe_vzip_size(const FEVirtualZip *);
uint64_t fe_vzip_index_bytes(const FEVirtualZip *); // allocated index + one verification block
// Read exactly count bytes or return errno. Never consume out on error.
// Valid ranges may cross any member or metadata boundary. Max count: 1 MiB.
int fe_vzip_read(FEVirtualZip *, uint64_t offset, void *out, size_t count);
int fe_vzip_validate(FEVirtualZip *); // full generation check at response completion
void fe_vzip_cancel(FEVirtualZip *); // idempotent; safe with concurrent reads
void fe_vzip_close(FEVirtualZip *);  // only after the last caller returns
#endif
