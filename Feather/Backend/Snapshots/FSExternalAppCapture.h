#ifndef FS_EXTERNAL_APP_CAPTURE_H
#define FS_EXTERNAL_APP_CAPTURE_H
#include "FeatherSnapshot.h"
#include "../../Utilities/ExternalAppTree/FeatherExternalAppTree.h"
#ifdef __cplusplus
extern "C" {
#endif
/* The caller owns the validated tree and coordinated security scope for
 * this entire operation. CAS capture reads one member at a time; no source
 * archive, copied tree, or external modifications. Each member and the full
 * generation are checked before atomic CAS commit. */
int fs_snapshot_capture_external(const char *store,const char *uuid,const FEAppTree *tree,int policy,
    fe_app_cancel_cb cancelled,fe_app_progress_cb progress,void *context,FSSnapshotStats *stats);
#ifdef __cplusplus
}
#endif
#endif
