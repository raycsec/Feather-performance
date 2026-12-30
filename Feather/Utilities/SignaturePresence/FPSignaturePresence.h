#ifndef FP_SIGNATURE_PRESENCE_H
#define FP_SIGNATURE_PRESENCE_H
/* Read-only structural inspection; never a trust or integrity decision. */
int fp_embedded_signature_present(const char *executable);
#endif
